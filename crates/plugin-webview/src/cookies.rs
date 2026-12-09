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
//! - Per-WebView cookie calls go through [`incognito_for_live`], which resolves the live ArkWeb
//!   controller first. A stale handle (removed WebView, controller that never attached) is an
//!   error, exactly like the former ArkTS `controllerEntry` lookup: it must never silently fall
//!   back to the persistent jar, where "clear this profile's cookies" would turn into "log the
//!   user out of every site".

use std::{
    collections::HashMap,
    sync::{LazyLock, RwLock},
};

use napi_ohos::{Error, Result};
use ohos_web_binding::CookieManager;

use crate::controller;

/// `native tag -> incognito` recorded when the controller attaches, so
/// [`crate::WebviewHandle`] cookie methods read the mode without asking ArkTS back.
///
/// The key is the process-unique ArkWeb native tag (`ohos.webview.<sessionId>.<n>`), not the
/// module-local WebView id, so the store choice follows the exact controller instance: a delayed
/// removal of a controller that a same-id replacement already superseded drops only that
/// controller's own entry and cannot erase the mode recorded for the replacement. The id -> tag
/// registry this crate resolves through is a static inside the loaded native library: it is
/// process-wide within that library and keyed by the business WebView id. Per-Ability isolation
/// comes from the platform rule that a native module never serves two Abilities at once (each
/// Ability loads its own module, and sharing one is rejected when the second session claims it),
/// not from the registry itself; only such a shared-module configuration would need
/// process-wide unique ids.
/// Entries are dropped when the controller is removed (the `controller-removed` /
/// `native-controller-removed` events) and as a safety net when the Ability tears down.
static INCOGNITO_BY_TAG: LazyLock<RwLock<HashMap<String, bool>>> =
    LazyLock::new(|| RwLock::new(HashMap::new()));

fn incognito_map() -> Result<std::sync::RwLockWriteGuard<'static, HashMap<String, bool>>> {
    INCOGNITO_BY_TAG
        .write()
        .map_err(|_| Error::from_reason("Failed to update WebView cookie store registry"))
}

/// Records the cookie store mode of the controller that just attached under `native_tag`.
pub(crate) fn remember_incognito(native_tag: &str, incognito: bool) {
    match incognito_map() {
        Ok(mut map) => {
            map.insert(native_tag.to_string(), incognito);
        }
        Err(error) => log::warn!(
            "[webview] failed to record the cookie store of controller '{native_tag}': {error}"
        ),
    }
}

/// Drops the recorded mode of a controller that is being removed.
pub(crate) fn forget_incognito(native_tag: &str) {
    match incognito_map() {
        Ok(mut map) => {
            map.remove(native_tag);
        }
        Err(error) => log::warn!(
            "[webview] failed to drop the cookie store of controller '{native_tag}': {error}"
        ),
    }
}

/// Drops every recorded mode. The controller registry is cleared process-wide on Ability
/// teardown, so the cookie registry is cleared with it.
pub(crate) fn clear_all() {
    match incognito_map() {
        Ok(mut map) => map.clear(),
        Err(error) => log::warn!("[webview] failed to clear the cookie store registry: {error}"),
    }
}

fn incognito_for(native_tag: &str) -> Result<bool> {
    let map = INCOGNITO_BY_TAG
        .read()
        .map_err(|_| Error::from_reason("Failed to read WebView cookie store registry"))?;
    map.get(native_tag).copied().ok_or_else(|| {
        Error::from_reason(format!(
            "ArkWeb controller '{native_tag}' has no recorded cookie store; \
             create the WebView through this process first"
        ))
    })
}

/// Resolves the cookie store of the live controller behind `webview_id`.
///
/// Errors when the id has no attached controller (never created, already removed, or retiring)
/// or when the controller's store mode was never recorded.
pub(crate) fn incognito_for_live(webview_id: &str) -> Result<bool> {
    incognito_for(&controller::native_tag_for(webview_id)?)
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
    fn incognito_registry_is_keyed_by_native_tag() {
        // Unique tag per test: the registry is process-global and tests run in parallel.
        remember_incognito("cookies-registry-tag-test", true);
        assert!(incognito_for("cookies-registry-tag-test").unwrap());
        remember_incognito("cookies-registry-tag-test", false);
        assert!(!incognito_for("cookies-registry-tag-test").unwrap());
        forget_incognito("cookies-registry-tag-test");
        assert!(incognito_for("cookies-registry-tag-test").is_err());
    }

    #[test]
    fn live_lookup_requires_an_attached_controller() {
        // No controller attached for this id: fail instead of defaulting to the
        // persistent jar (the former ArkTS behavior threw from `controllerEntry`).
        let error = incognito_for_live("cookies-live-lookup-missing").unwrap_err();
        assert!(error.reason.contains("no attached ArkWeb controller"));

        controller::on_attached("cookies-live-lookup-test", "native-live-lookup-tag").unwrap();
        // Attached but never recorded: also an error, not a silent `false`.
        assert!(incognito_for_live("cookies-live-lookup-test").is_err());
        remember_incognito("native-live-lookup-tag", true);
        assert!(incognito_for_live("cookies-live-lookup-test").unwrap());
        controller::on_removed("cookies-live-lookup-test", "native-live-lookup-tag").unwrap();
        forget_incognito("native-live-lookup-tag");
        assert!(incognito_for_live("cookies-live-lookup-test").is_err());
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
