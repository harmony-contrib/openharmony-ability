// Copyright 2019-2024 Tauri Programme within The Commons Conservancy
// SPDX-License-Identifier: Apache-2.0
// SPDX-License-Identifier: MIT

//! AppGallery update bridge plugin facade (`ohos.updater`).
//!
//! Actions:
//! - `check`                — pure query via `updateManager.checkAppUpdate` (no dialog)
//! - `download-and-install` — shows the system AppGallery update dialog

use napi_derive_ohos::napi;
use napi_ohos::{Error, Result};

use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement,
    BridgeNapiType, BridgePlugin, BridgeRuntime, OpenHarmonyApp,
};

// ── Plugin identity ────────────────────────────────────────────────────────

pub struct UpdaterBridgePlugin;

impl BridgePlugin for UpdaterBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.updater";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::Ability];
}

// ── Request / Response contracts ────────────────────────────────────────────

/// Empty request marker for the `check` action.
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct UpdaterCheckRequest {}

impl_bridge_napi_type!(UpdaterCheckRequest, "ohos.updater.CheckRequest");

/// Result of probing AppGallery for a newer release.
#[napi(object)]
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct UpdaterCheckResponse {
    pub available: bool,
    pub version: Option<String>,
    pub version_code: Option<u32>,
}

impl_bridge_napi_type!(UpdaterCheckResponse, "ohos.updater.UpdateStatusResponse");

/// Empty request marker for the `download-and-install` action.
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct UpdaterDownloadAndInstallRequest {}

impl_bridge_napi_type!(
    UpdaterDownloadAndInstallRequest,
    "ohos.updater.DownloadAndInstallRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct UpdaterDownloadAndInstallResponse {
    pub accepted: bool,
}

impl_bridge_napi_type!(
    UpdaterDownloadAndInstallResponse,
    "ohos.updater.DownloadAndInstallResponse"
);

// ── UpdaterClient facade ───────────────────────────────────────────────────

/// Worker-safe handle for checking and installing AppGallery updates.
#[derive(Clone)]
pub struct UpdaterClient {
    bridge: BridgeRuntime,
}

impl UpdaterClient {
    /// Creates a new handle bound to `app`'s active bridge runtime.
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self {
            bridge: app.bridge()?,
        })
    }

    pub fn from_bridge(bridge: BridgeRuntime) -> Self {
        Self { bridge }
    }

    /// Checks for app updates via AppGallery. Pure query — no dialog is shown.
    pub async fn check(&self) -> Result<UpdaterCheckResponse> {
        self.call_with_options::<UpdaterCheckRequest, UpdaterCheckResponse>(
            "check",
            UpdaterCheckRequest {},
            BridgeCallOptions::default(),
        )
        .await
    }

    /// Shows the AppGallery update dialog, which drives the download + install flow.
    /// Uses [`BridgeCallOptions::for_user_interaction`] so user interaction never
    /// hits a short wall-clock timeout while still cancelling on session teardown.
    pub async fn download_and_install(&self) -> Result<()> {
        let response = self
            .call_with_options::<UpdaterDownloadAndInstallRequest, UpdaterDownloadAndInstallResponse>(
                "download-and-install",
                UpdaterDownloadAndInstallRequest {},
                BridgeCallOptions::for_user_interaction(),
            )
            .await?;
        if response.accepted {
            Ok(())
        } else {
            Err(Error::from_reason(
                "updater download-and-install rejected by plugin",
            ))
        }
    }

    async fn call_with_options<Request, Response>(
        &self,
        action: &str,
        request: Request,
        options: BridgeCallOptions,
    ) -> Result<Response>
    where
        Request: BridgeNapiType,
        Response: BridgeNapiType,
    {
        self.bridge
            .call_async::<UpdaterBridgePlugin, Request, Response>(action, request, options)
            .await
    }
}

pub trait UpdaterExt {
    /// AppGallery updater handle. Requires an active `NativeAbility` session.
    fn updater(&self) -> Result<UpdaterClient>;
}

impl UpdaterExt for OpenHarmonyApp {
    fn updater(&self) -> Result<UpdaterClient> {
        UpdaterClient::new(self)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn updater_client_is_send_sync() {
        fn assert_send_sync<T: Send + Sync>() {}
        assert_send_sync::<UpdaterClient>();
        assert_send_sync::<UpdaterCheckResponse>();
    }

    #[test]
    fn updater_check_response_defaults_and_optional_fields() {
        let none = UpdaterCheckResponse::default();
        assert!(!none.available);
        assert_eq!(none.version, None);
        assert_eq!(none.version_code, None);

        let avail = UpdaterCheckResponse {
            available: true,
            version: Some("2.0.0".into()),
            version_code: Some(20000),
        };
        assert!(avail.available);
        assert_eq!(avail.version.as_deref(), Some("2.0.0"));
        assert_eq!(avail.version_code, Some(20000));
    }

    #[test]
    fn updater_plugin_targets_ability_context() {
        assert_eq!(UpdaterBridgePlugin::ID, "ohos.updater");
        assert_eq!(
            UpdaterBridgePlugin::REQUIRED_CONTEXTS,
            &[BridgeContextRequirement::Ability]
        );
    }

    #[test]
    fn updater_types_have_stable_named_napi_contracts() {
        assert_eq!(
            <UpdaterCheckRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.updater.CheckRequest"
        );
        assert_eq!(
            <UpdaterCheckResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.updater.UpdateStatusResponse"
        );
        assert_eq!(
            <UpdaterDownloadAndInstallRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.updater.DownloadAndInstallRequest"
        );
        assert_eq!(
            <UpdaterDownloadAndInstallResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.updater.DownloadAndInstallResponse"
        );
    }
}
