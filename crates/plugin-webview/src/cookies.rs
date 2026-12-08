//! Native cookie access through `ohos-web-binding`'s `CookieManager`.
//!
//! ArkWeb exposes its cookie store through a C API at the API-12 baseline, so the plugin runs the
//! synchronous cookie operations natively instead of round-tripping through ArkTS
//! `WebCookieManager`. Only the API-23+ structured `WebCookieManager.fetchAllCookies`
//! ([`crate::WebviewHandle::cookies_details`]) and `WebviewController.getUrl()` stay in ArkTS
//! because the NDK has no equivalent.
//!
//! Two constraints shape this module:
//!
//! - `OH_ArkWeb_GetNativeAPI(ARKWEB_NATIVE_COOKIE_MANAGER)` and every synchronous cookie call must
//!   run on the UI thread. Callers marshal the helpers below through
//!   [`openharmony_ability::MainThreadScheduler`], so no cookie operation runs on a Rust worker.
//! - A native cookie call can initialize the ArkWeb engine. Callers that have no WebView of their
//!   own yet (the process-default store) first let the host run its `before-engine-init` flow
//!   through the bridge, so custom schemes declared by embedding runtimes are installed first.

use std::{
    collections::HashMap,
    sync::{LazyLock, RwLock},
};

use napi_ohos::{Error, Result};
use ohos_web_binding::CookieManager;

/// `id -> incognito` recorded at create time, so [`crate::WebviewHandle`] cookie methods read the
/// mode without asking ArkTS back.
static INCOGNITO_BY_WEBVIEW: LazyLock<RwLock<HashMap<String, bool>>> =
    LazyLock::new(|| RwLock::new(HashMap::new()));

/// Records the incognito mode of a WebView that the ArkTS side accepted.
pub(crate) fn remember_incognito(webview_id: &str, incognito: bool) {
    let mut map = match INCOGNITO_BY_WEBVIEW.write() {
        Ok(map) => map,
        Err(poisoned) => poisoned.into_inner(),
    };
    map.insert(webview_id.to_string(), incognito);
}

/// Drops the recorded mode once the WebView cannot be created or has been removed.
pub(crate) fn forget_incognito(webview_id: &str) {
    let mut map = match INCOGNITO_BY_WEBVIEW.write() {
        Ok(map) => map,
        Err(poisoned) => poisoned.into_inner(),
    };
    map.remove(webview_id);
}

/// Returns the recorded incognito mode; a re-opened handle for an unknown id reads the persistent
/// store, matching ArkWeb's `incognito = false` default.
pub(crate) fn incognito_for(webview_id: &str) -> bool {
    let map = match INCOGNITO_BY_WEBVIEW.read() {
        Ok(map) => map,
        Err(poisoned) => poisoned.into_inner(),
    };
    map.get(webview_id).copied().unwrap_or(false)
}

/// Validates a cookie URL: non-empty after trimming and free of control characters.
///
/// The native API takes a NUL-terminated URL, so an embedded NUL would silently truncate it in
/// `CString::new`; rejecting control characters up front keeps the error attributable to the
/// caller instead of surfacing as a C-API failure.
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

/// Synchronously fetches cookies for `url` from the selected cookie jar.
///
/// Must run on the UI thread; see the module docs.
pub(crate) fn fetch_cookies_native(
    url: &str,
    incognito: bool,
    include_http_only: bool,
) -> Result<String> {
    cookie_manager()?
        .fetch_cookie_sync(url, incognito, include_http_only)
        .map_err(|error| Error::from_reason(format!("fetchCookieSync failed: {error}")))
}

/// Synchronously writes a cookie for `url` into the selected cookie jar.
///
/// `include_http_only` mirrors ArkTS `configCookieSync(url, value, incognito, includeHttpOnly)`,
/// which the plugin has always called with `true` on API 14+.
pub(crate) fn config_cookie_native(url: &str, value: &str, incognito: bool) -> Result<()> {
    cookie_manager()?
        .config_cookie_sync(url, value, incognito, true)
        .map_err(|error| Error::from_reason(format!("configCookieSync failed: {error}")))
}

/// Synchronously clears every cookie in the selected cookie jar.
pub(crate) fn clear_all_cookies_native(incognito: bool) -> Result<()> {
    cookie_manager()?
        .clear_all_cookies_sync(incognito)
        .map_err(|error| Error::from_reason(format!("clearAllCookiesSync failed: {error}")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn incognito_registry_records_and_forgets_modes() {
        remember_incognito("cookies-registry-test", true);
        assert!(incognito_for("cookies-registry-test"));
        forget_incognito("cookies-registry-test");
        assert!(!incognito_for("cookies-registry-test"));
        assert!(!incognito_for("cookies-registry-unknown"));
    }

    #[test]
    fn validate_cookie_url_rejects_blank_and_control_characters() {
        assert!(validate_cookie_url("").is_err());
        assert!(validate_cookie_url("   ").is_err());
        assert!(validate_cookie_url("https://example.com/\0").is_err());
        assert!(validate_cookie_url("https://example.com/\n").is_err());
        assert!(validate_cookie_url("https://example.com/").is_ok());
    }
}
