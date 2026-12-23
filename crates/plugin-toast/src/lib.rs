//! Typed Rust facade for transient toast messages through the paired `ohos.toast` HAR.
//!
//! This crate deliberately depends on the bridge core; the core does not depend on this crate.

use napi_derive_ohos::napi;
use napi_ohos::{Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement, BridgePlugin,
    BridgeRuntime, OpenHarmonyApp,
};

const MIN_DURATION_MS: u32 = 1500;
const MAX_DURATION_MS: u32 = 10_000;

pub struct ToastBridgePlugin;

impl BridgePlugin for ToastBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.toast";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::UiContext];
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct ShowToastRequest {
    pub message: String,
    pub duration_ms: Option<u32>,
}

impl_bridge_napi_type!(ShowToastRequest, "ohos.toast.ShowToastRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct ToastAcknowledgement {
    pub accepted: bool,
}

impl_bridge_napi_type!(ToastAcknowledgement, "ohos.toast.Acknowledgement");

impl ToastAcknowledgement {
    fn ensure(self) -> Result<()> {
        if self.accepted {
            Ok(())
        } else {
            Err(Error::from_reason(
                "Toast plugin did not accept the show request",
            ))
        }
    }
}

fn validate_message(message: &str) -> Result<()> {
    if message.trim().is_empty() {
        return Err(Error::from_reason("Toast message must not be empty"));
    }
    Ok(())
}

fn validate_duration(duration_ms: Option<u32>) -> Result<()> {
    if let Some(duration_ms) = duration_ms {
        if !(MIN_DURATION_MS..=MAX_DURATION_MS).contains(&duration_ms) {
            return Err(Error::from_reason(format!(
                "Toast duration must be between {MIN_DURATION_MS} and {MAX_DURATION_MS} milliseconds"
            )));
        }
    }
    Ok(())
}

/// Worker-safe client for showing a transient toast in the calling component's window.
#[derive(Clone)]
pub struct ToastClient {
    bridge: BridgeRuntime,
}

impl ToastClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self {
            bridge: app.bridge()?,
        })
    }

    /// Shows a plain-string toast with the platform default duration.
    pub async fn show(&self, message: &str) -> Result<()> {
        self.show_with_optional_duration(message, None).await
    }

    /// Shows a plain-string toast for an explicit duration in milliseconds.
    pub async fn show_with_duration(&self, message: &str, duration_ms: u32) -> Result<()> {
        self.show_with_optional_duration(message, Some(duration_ms))
            .await
    }

    async fn show_with_optional_duration(
        &self,
        message: &str,
        duration_ms: Option<u32>,
    ) -> Result<()> {
        validate_message(message)?;
        validate_duration(duration_ms)?;
        let response = self
            .bridge
            .call_async::<ToastBridgePlugin, ShowToastRequest, ToastAcknowledgement>(
                "show",
                ShowToastRequest {
                    message: message.to_owned(),
                    duration_ms,
                },
                BridgeCallOptions::default(),
            )
            .await?;
        response.ensure()
    }
}

/// Extension trait supplied by the toast plugin, never by `openharmony-ability` core.
pub trait ToastExt {
    fn toast(&self) -> Result<ToastClient>;
}

impl ToastExt for OpenHarmonyApp {
    fn toast(&self) -> Result<ToastClient> {
        ToastClient::new(self)
    }
}

#[cfg(test)]
mod tests {
    use super::{
        validate_duration, validate_message, ShowToastRequest, ToastAcknowledgement,
        ToastBridgePlugin, ToastClient,
    };
    use openharmony_ability::{BridgeContextRequirement, BridgeNapiType, BridgePlugin};

    fn assert_send_sync_clone<T: Send + Sync + Clone>() {}

    #[test]
    fn toast_client_is_worker_safe() {
        assert_send_sync_clone::<ToastClient>();
        assert_eq!(ToastBridgePlugin::ID, "ohos.toast");
        assert_eq!(
            ToastBridgePlugin::REQUIRED_CONTEXTS,
            &[BridgeContextRequirement::UiContext]
        );
    }

    #[test]
    fn toast_uses_stable_named_napi_contracts() {
        assert_eq!(
            <ShowToastRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.toast.ShowToastRequest"
        );
        assert_eq!(
            <ToastAcknowledgement as BridgeNapiType>::TYPE_NAME,
            "ohos.toast.Acknowledgement"
        );
    }

    #[test]
    fn toast_rejects_empty_messages() {
        assert!(validate_message("").is_err());
        assert!(validate_message("   ").is_err());
        assert!(validate_message("Settings saved").is_ok());
    }

    #[test]
    fn toast_duration_is_optional_and_bounded() {
        assert!(validate_duration(None).is_ok());
        assert!(validate_duration(Some(1500)).is_ok());
        assert!(validate_duration(Some(10_000)).is_ok());
        assert!(validate_duration(Some(1499)).is_err());
        assert!(validate_duration(Some(10_001)).is_err());
    }

    #[test]
    fn toast_acknowledgement_must_be_accepted() {
        assert!(ToastAcknowledgement { accepted: true }.ensure().is_ok());
        assert!(ToastAcknowledgement { accepted: false }.ensure().is_err());
    }
}
