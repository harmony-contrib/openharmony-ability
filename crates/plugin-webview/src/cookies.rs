//! Native cookie access through `ohos-web-binding`'s `CookieManager`.
//!
//! ArkWeb exposes its cookie store through a C API at the API-12 baseline, so the plugin runs the
//! synchronous cookie operations natively instead of round-tripping through ArkTS
//! `WebCookieManager`. Only the API-23+ structured `WebCookieManager.fetchAllCookies`
//! ([`crate::WebviewHandle::cookies_details`]) and `WebviewController.getUrl()` stay in ArkTS
//! because the NDK has no equivalent.
//!
//! Three constraints shape this module:
//!
//! - `OH_ArkWeb_GetNativeAPI(ARKWEB_NATIVE_COOKIE_MANAGER)` and every synchronous cookie call must
//!   run on the UI thread. Callers marshal the helpers below through
//!   [`openharmony_ability::MainThreadScheduler`], so no cookie operation runs on a Rust worker.
//! - A native cookie call can initialize the ArkWeb engine. Callers that have no WebView of their
//!   own yet (the process-default store) first let the host run its `before-engine-init` flow
//!   through the bridge, so custom schemes declared by embedding runtimes are installed first.
//! - Per-WebView cookie calls read the cookie-store mode recorded in
//!   [`crate::controller`] when the controller attaches. A stale handle (removed WebView,
//!   controller that never attached) is an error, exactly like the former ArkTS
//!   `controllerEntry` lookup: it must never silently fall back to the persistent jar, where
//!   "clear this profile's cookies" would turn into "log the user out of every site".

use napi_ohos::{Error, Result};
use ohos_web_binding::CookieManager;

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
/// The former ArkTS `WebCookieManager.configCookieSync` call passed `includeHttpOnly: true` only
/// on API 14+, where that overload exists; below API 14 it called the 3-argument form, which
/// cannot overwrite an HTTP-only cookie. The native C API has no such version boundary, so the
/// flag is computed here to keep the same per-API behavior.
pub(crate) fn config_cookie_native(url: &str, value: &str, incognito: bool) -> Result<()> {
    let include_http_only = openharmony_ability::version::sdk_api_version() >= 14;
    cookie_manager()?
        .config_cookie_sync(url, value, incognito, include_http_only)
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
    fn validate_cookie_url_rejects_blank_and_control_characters() {
        assert!(validate_cookie_url("").is_err());
        assert!(validate_cookie_url("   ").is_err());
        assert!(validate_cookie_url("https://example.com/\0").is_err());
        assert!(validate_cookie_url("https://example.com/\n").is_err());
        assert!(validate_cookie_url("https://example.com/").is_ok());
    }
}
