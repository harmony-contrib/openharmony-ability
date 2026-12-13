// Copyright 2019-2024 Tauri Programme within The Commons Conservancy
// SPDX-License-Identifier: Apache-2.0
// SPDX-License-Identifier: MIT

//! Huawei Account one-tap login for OpenHarmony via Account Kit (`ohos.account`).
//!
//! Actions:
//! - `login`        — interactive one-tap login (`forceLogin = true`)
//! - `silent-login` — silent login, no UI (`forceLogin = false`)
//! - `logout`       — revokes the application's Huawei account authorization

use napi_derive_ohos::napi;
use napi_ohos::{Error, Result};

use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement,
    BridgeNapiType, BridgePlugin, BridgeRuntime, OpenHarmonyApp,
};

// ── Plugin identity ────────────────────────────────────────────────────────

pub struct AccountBridgePlugin;

impl BridgePlugin for AccountBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.account";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::Ability];
}

// ── Request / Response contracts ────────────────────────────────────────────

/// Empty request marker for the `login` / `silent-login` actions.
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct AccountLoginRequest {}

impl_bridge_napi_type!(AccountLoginRequest, "ohos.account.LoginRequest");

/// Credential fields returned by Account Kit's `LoginWithHuaweiIDCredential`.
#[napi(object)]
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct AccountLoginResponse {
    pub open_id: String,
    pub union_id: String,
    pub authorization_code: String,
    pub id_token: Option<String>,
}

impl_bridge_napi_type!(AccountLoginResponse, "ohos.account.CredentialResponse");

/// Empty request marker for the `logout` action.
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct AccountLogoutRequest {}

impl_bridge_napi_type!(AccountLogoutRequest, "ohos.account.LogoutRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct AccountLogoutResponse {
    pub accepted: bool,
}

impl_bridge_napi_type!(AccountLogoutResponse, "ohos.account.LogoutResponse");

// ── AccountClient facade ───────────────────────────────────────────────────

/// Worker-safe handle for Huawei Account one-tap login operations.
#[derive(Clone)]
pub struct AccountClient {
    bridge: BridgeRuntime,
}

impl AccountClient {
    /// Creates a new handle bound to `app`'s active bridge runtime.
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self {
            bridge: app.bridge()?,
        })
    }

    pub fn from_bridge(bridge: BridgeRuntime) -> Self {
        Self { bridge }
    }

    /// Interactive login — forces the Huawei account login UI (`forceLogin = true`).
    /// Uses [`BridgeCallOptions::for_user_interaction`] so credential/SMS entry
    /// never races a short wall-clock timeout while still cancelling on session teardown.
    pub async fn login(&self) -> Result<AccountLoginResponse> {
        self.call_with_options::<AccountLoginRequest, AccountLoginResponse>(
            "login",
            AccountLoginRequest {},
            BridgeCallOptions::for_user_interaction(),
        )
        .await
    }

    /// Silent login — no UI (`forceLogin = false`). Succeeds only when the device is
    /// already logged in and the app is already authorized.
    pub async fn silent_login(&self) -> Result<AccountLoginResponse> {
        self.call::<AccountLoginRequest, AccountLoginResponse>(
            "silent-login",
            AccountLoginRequest {},
        )
        .await
    }

    /// Logout — cancels the app's Huawei account authorization on this device.
    pub async fn logout(&self) -> Result<()> {
        let response = self
            .call::<AccountLogoutRequest, AccountLogoutResponse>("logout", AccountLogoutRequest {})
            .await?;
        if response.accepted {
            Ok(())
        } else {
            Err(Error::from_reason("account logout rejected by plugin"))
        }
    }

    async fn call<Request, Response>(&self, action: &str, request: Request) -> Result<Response>
    where
        Request: BridgeNapiType,
        Response: BridgeNapiType,
    {
        self.call_with_options(action, request, BridgeCallOptions::default())
            .await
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
            .call_async::<AccountBridgePlugin, Request, Response>(action, request, options)
            .await
    }
}

pub trait AccountExt {
    /// Huawei Account one-tap login handle. Requires an active `NativeAbility` session.
    fn account(&self) -> Result<AccountClient>;
}

impl AccountExt for OpenHarmonyApp {
    fn account(&self) -> Result<AccountClient> {
        AccountClient::new(self)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn account_client_is_send_sync() {
        fn assert_send_sync<T: Send + Sync>() {}
        assert_send_sync::<AccountClient>();
        assert_send_sync::<AccountLoginResponse>();
    }

    #[test]
    fn account_login_response_fields() {
        let resp = AccountLoginResponse {
            open_id: "OPENID_ABC".into(),
            union_id: "UNIONID_XYZ".into(),
            authorization_code: "AUTHCODE123".into(),
            id_token: Some("eyJ...".into()),
        };
        assert_eq!(resp.open_id, "OPENID_ABC");
        assert_eq!(resp.union_id, "UNIONID_XYZ");
        assert_eq!(resp.authorization_code, "AUTHCODE123");
        assert_eq!(resp.id_token.as_deref(), Some("eyJ..."));

        let empty = AccountLoginResponse::default();
        assert_eq!(empty.open_id, "");
        assert_eq!(empty.id_token, None);
    }

    #[test]
    fn account_plugin_targets_ability_context() {
        assert_eq!(AccountBridgePlugin::ID, "ohos.account");
        assert_eq!(
            AccountBridgePlugin::REQUIRED_CONTEXTS,
            &[BridgeContextRequirement::Ability]
        );
    }

    #[test]
    fn account_types_have_stable_named_napi_contracts() {
        assert_eq!(
            <AccountLoginRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.account.LoginRequest"
        );
        assert_eq!(
            <AccountLoginResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.account.CredentialResponse"
        );
        assert_eq!(
            <AccountLogoutRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.account.LogoutRequest"
        );
        assert_eq!(
            <AccountLogoutResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.account.LogoutResponse"
        );
    }
}
