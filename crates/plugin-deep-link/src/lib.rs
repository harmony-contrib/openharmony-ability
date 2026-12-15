//! Asynchronous deep link bridge plugin facade (`ohos.deep-link`).
//!
//! Provides `get-initial-uri` and `get-latest-uri` actions through the bridge plugin model.
//! The ArkTS side reads session-scoped URIs via `BridgePluginContext.getInitialWantUri()`
//! and `BridgePluginContext.getLatestWantUri()` (zero `AppStorage` globals).

use napi_derive_ohos::napi;
use napi_ohos::{Error, Result};
pub use openharmony_ability::WantParameterEntry;
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement,
    BridgeNapiType, BridgePlugin, BridgeRuntime, OpenHarmonyApp,
};

// ── Bridge plugin declaration ─────────────────────────────────────────────────

pub struct DeepLinkBridgePlugin;

impl BridgePlugin for DeepLinkBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.deep-link";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::Ability];
}

// ── Request / Response types ──────────────────────────────────────────────────

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct DeepLinkGetUriRequest {}

impl_bridge_napi_type!(DeepLinkGetUriRequest, "ohos.deep-link.GetUriRequest");

#[napi(object)]
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct DeepLinkUriResponse {
    pub uri: Option<String>,
}

impl_bridge_napi_type!(DeepLinkUriResponse, "ohos.deep-link.GetUriResponse");

// ── Client facade ─────────────────────────────────────────────────────────────

/// Worker-safe facade for deep-link URI queries.
#[derive(Clone)]
pub struct DeepLinkClient {
    bridge: BridgeRuntime,
    session_generation: u64,
    app: OpenHarmonyApp,
}

impl DeepLinkClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        let bridge = app.bridge()?;
        let session_generation = bridge.session_generation();
        Ok(Self {
            bridge,
            session_generation,
            app: app.clone(),
        })
    }

    fn with_current_session<T>(&self, operation: impl FnOnce(&OpenHarmonyApp) -> T) -> Result<T> {
        if self.bridge.is_closed() {
            return Err(Error::from_reason(
                "DeepLink bridge session has been closed",
            ));
        }
        self.app.with_active_bridge_session(|active| {
            if active.session_generation() != self.session_generation {
                return Err(Error::from_reason(
                    "DeepLink client belongs to a previous Ability session",
                ));
            }
            Ok(operation(&self.app))
        })
    }

    async fn call<Request, Response>(&self, action: &str, request: Request) -> Result<Response>
    where
        Request: BridgeNapiType,
        Response: BridgeNapiType,
    {
        self.bridge
            .call_async::<DeepLinkBridgePlugin, Request, Response>(
                action,
                request,
                BridgeCallOptions::default(),
            )
            .await
    }

    /// Returns the cold-start `want.uri` captured on this Ability session's `onCreate`.
    pub async fn get_initial_uri(&self) -> Result<Option<String>> {
        let response = self
            .call::<DeepLinkGetUriRequest, DeepLinkUriResponse>(
                "get-initial-uri",
                DeepLinkGetUriRequest {},
            )
            .await?;
        Ok(normalize_uri(response.uri))
    }

    /// Returns the latest `want.uri` captured on `onCreate` / `onNewWant` for this session.
    pub async fn get_latest_uri(&self) -> Result<Option<String>> {
        let response = self
            .call::<DeepLinkGetUriRequest, DeepLinkUriResponse>(
                "get-latest-uri",
                DeepLinkGetUriRequest {},
            )
            .await?;
        Ok(normalize_uri(response.uri))
    }

    /// Returns the cold-start `want.uri` from the app's active session state, then clears it.
    pub fn take_initial_uri(&self) -> Result<Option<String>> {
        self.with_current_session(|app| normalize_uri(Some(app.take_initial_want_uri())))
    }

    /// Returns the latest typed `want.parameters` entries from the active session, then clears them.
    pub fn take_want_parameters(&self) -> Result<Vec<WantParameterEntry>> {
        self.with_current_session(|app| app.take_want_parameters())
    }
}

/// Treats empty strings as `None` so consumers receive `Ok(None)` for normal launches.
fn normalize_uri(uri: Option<String>) -> Option<String> {
    uri.filter(|value| !value.is_empty())
}

pub trait DeepLinkExt {
    fn deep_link(&self) -> Result<DeepLinkClient>;
}

impl DeepLinkExt for OpenHarmonyApp {
    fn deep_link(&self) -> Result<DeepLinkClient> {
        DeepLinkClient::new(self)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn deep_link_plugin_targets_ability_context() {
        assert_eq!(DeepLinkBridgePlugin::ID, "ohos.deep-link");
        assert_eq!(
            DeepLinkBridgePlugin::REQUIRED_CONTEXTS,
            &[BridgeContextRequirement::Ability]
        );
    }

    #[test]
    fn deep_link_types_have_stable_named_napi_contracts() {
        assert_eq!(
            <DeepLinkGetUriRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.deep-link.GetUriRequest"
        );
        assert_eq!(
            <DeepLinkUriResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.deep-link.GetUriResponse"
        );
    }

    #[test]
    fn normalize_uri_treats_empty_as_none() {
        assert_eq!(normalize_uri(None), None);
        assert_eq!(normalize_uri(Some(String::new())), None);
        assert_eq!(
            normalize_uri(Some("myapp://page".to_owned())),
            Some("myapp://page".to_owned())
        );
    }

    #[test]
    fn client_requires_active_session_and_reexports_want_parameter_entry() {
        let app = OpenHarmonyApp::new();
        app.store_initial_want_uri("myapp://cold");
        app.store_want_parameters(vec![WantParameterEntry {
            key: "itemId".into(),
            string_value: Some("42".into()),
            ..Default::default()
        }]);
        assert!(DeepLinkClient::new(&app).is_err());
        assert_eq!(app.take_initial_want_uri(), "myapp://cold");
        let params = app.take_want_parameters();
        assert_eq!(params.len(), 1);
        assert_eq!(params[0].key, "itemId");
        assert_eq!(params[0].string_value.as_deref(), Some("42"));
    }
}
