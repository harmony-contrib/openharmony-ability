//! Native ArkWeb `CookieManager` access and process-default store client.

use napi_ohos::{Error, Result};
use ohos_web_binding::CookieManager;
use openharmony_ability::{BridgeCallOptions, BridgeRuntime, OpenHarmonyApp};

use crate::{
    contracts::{
        WebviewAcknowledgement, WebviewCookie, WebviewCookiesResponse, WebviewDefaultStoreRequest,
    },
    WebviewBridgePlugin,
};

/// Validates a cookie URL: non-empty after trimming and free of control characters.
pub(crate) fn validate_cookie_url(url: &str) -> Result<()> {
    if url.trim().is_empty() {
        return Err(Error::from_reason("cookie url must be a non-empty string"));
    }
    if url.chars().any(char::is_control) {
        return Err(Error::from_reason(
            "cookie url must not contain control characters",
        ));
    }
    Ok(())
}

fn cookie_manager() -> Result<CookieManager> {
    CookieManager::try_new().ok_or_else(|| {
        Error::from_reason(
            "ArkWeb CookieManager API is unavailable (requires API level 12+ and \
             UI-thread initialization)",
        )
    })
}

/// Synchronously fetches cookies for `url` from the selected cookie jar on the UI thread.
pub(crate) fn fetch_cookies_native(
    url: &str,
    incognito: bool,
    include_http_only: bool,
) -> Result<String> {
    cookie_manager()?
        .fetch_cookie_sync(url, incognito, include_http_only)
        .map_err(|error| Error::from_reason(format!("fetchCookieSync failed: {error}")))
}

/// Synchronously writes a cookie for `url` into the selected cookie jar on the UI thread.
pub(crate) fn config_cookie_native(url: &str, value: &str, incognito: bool) -> Result<()> {
    let include_http_only = openharmony_ability::version::sdk_api_version() >= 14;
    cookie_manager()?
        .config_cookie_sync(url, value, incognito, include_http_only)
        .map_err(|error| Error::from_reason(format!("configCookieSync failed: {error}")))
}

/// Synchronously clears every cookie in the selected cookie jar on the UI thread.
pub(crate) fn clear_all_cookies_native(incognito: bool) -> Result<()> {
    cookie_manager()?
        .clear_all_cookies_sync(incognito)
        .map_err(|error| Error::from_reason(format!("clearAllCookiesSync failed: {error}")))
}

/// Fetches cookies for `url` synchronously through the native ArkWeb `CookieManager`
/// (`WebCookieManager.fetchCookieSync`). Must run on the UI thread after engine initialization.
pub fn fetch_cookies_sync(url: &str, incognito: bool, include_http_only: bool) -> Result<String> {
    validate_cookie_url(url)?;
    fetch_cookies_native(url, incognito, include_http_only)
}

/// Client for the process-default (or incognito) ArkWeb cookie & storage store.
#[derive(Clone)]
pub struct WebviewDefaultStoreClient {
    bridge: BridgeRuntime,
    incognito: bool,
}

impl WebviewDefaultStoreClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self {
            bridge: app.bridge()?,
            incognito: false,
        })
    }

    /// Targets ArkWeb's incognito cookie and web-storage store when `true`.
    pub fn incognito(mut self, incognito: bool) -> Self {
        self.incognito = incognito;
        self
    }

    pub fn is_incognito(&self) -> bool {
        self.incognito
    }

    fn store_request(&self) -> WebviewDefaultStoreRequest {
        WebviewDefaultStoreRequest {
            incognito: self.incognito.then_some(true),
        }
    }

    async fn ensure_web_engine_initialized(&self) -> Result<()> {
        self.bridge
            .call_async::<WebviewBridgePlugin, WebviewDefaultStoreRequest, WebviewAcknowledgement>(
                "ensure-web-engine",
                self.store_request(),
                BridgeCallOptions::default(),
            )
            .await?
            .ensure()
    }

    pub async fn cookies(&self) -> Result<Vec<WebviewCookie>> {
        let response = self
            .bridge
            .call_async::<WebviewBridgePlugin, WebviewDefaultStoreRequest, WebviewCookiesResponse>(
                "default-cookies",
                self.store_request(),
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.cookies)
    }

    pub async fn clear_cookies(&self) -> Result<bool> {
        self.ensure_web_engine_initialized().await?;
        let incognito = self.incognito;
        self.bridge
            .main_thread()
            .run(move || clear_all_cookies_native(incognito))
            .await??;
        Ok(true)
    }

    pub async fn clear_resource_cache(&self) -> Result<bool> {
        if self.incognito {
            return Err(Error::from_reason(
                "Incognito resource cache deletion is not supported separately by ArkWeb",
            ));
        }
        let response = self
            .bridge
            .call_async::<WebviewBridgePlugin, WebviewDefaultStoreRequest, WebviewAcknowledgement>(
                "default-clear-resource-cache",
                self.store_request(),
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.accepted)
    }

    pub async fn clear_web_storage(&self) -> Result<bool> {
        let response = self
            .bridge
            .call_async::<WebviewBridgePlugin, WebviewDefaultStoreRequest, WebviewAcknowledgement>(
                "default-clear-web-storage",
                self.store_request(),
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.accepted)
    }

    pub async fn clear_http_auth(&self) -> Result<bool> {
        if self.incognito {
            return Err(Error::from_reason(
                "Incognito HTTP auth deletion is not supported separately by ArkWeb",
            ));
        }
        let response = self
            .bridge
            .call_async::<WebviewBridgePlugin, WebviewDefaultStoreRequest, WebviewAcknowledgement>(
                "default-clear-http-auth",
                self.store_request(),
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.accepted)
    }

    pub async fn set_cookie(&self, url: String, value: String) -> Result<bool> {
        validate_cookie_url(&url)?;
        if value.chars().any(char::is_control) {
            return Err(Error::from_reason(
                "cookie value must not contain control characters",
            ));
        }
        self.ensure_web_engine_initialized().await?;
        let incognito = self.incognito;
        self.bridge
            .main_thread()
            .run(move || config_cookie_native(&url, &value, incognito))
            .await??;
        Ok(true)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validate_cookie_url_rejects_blank_and_control_characters() {
        assert!(validate_cookie_url("").is_err());
        assert!(validate_cookie_url("   ").is_err());
        assert!(validate_cookie_url("https://example.com/\0").is_err());
        assert!(validate_cookie_url("https://example.com/\n").is_err());
        assert!(validate_cookie_url("https://example.com/").is_ok());
    }
}
