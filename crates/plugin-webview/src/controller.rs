//! Module-local business WebView ID -> process-unique ArkWeb tag mapping, together
//! with the cookie-store mode recorded when each controller attaches.

use std::{
    collections::BTreeMap,
    sync::{LazyLock, RwLock},
};

use napi_ohos::{Error, Result};

struct AttachedController {
    native_tag: String,
    incognito: bool,
}

#[derive(Default)]
struct ControllerState {
    controllers: BTreeMap<String, AttachedController>,
}

impl ControllerState {
    fn attach(&mut self, webview_id: &str, native_tag: &str, incognito: bool) {
        self.controllers.insert(
            webview_id.to_owned(),
            AttachedController {
                native_tag: native_tag.to_owned(),
                incognito,
            },
        );
    }

    fn remove(&mut self, webview_id: &str, native_tag: &str) -> bool {
        if self
            .controllers
            .get(webview_id)
            .map(|controller| controller.native_tag.as_str())
            != Some(native_tag)
        {
            return false;
        }
        self.controllers.remove(webview_id);
        true
    }

    fn native_tag(&self, webview_id: &str) -> Option<String> {
        self.controllers
            .get(webview_id)
            .map(|controller| controller.native_tag.clone())
    }

    fn incognito(&self, webview_id: &str) -> Option<bool> {
        self.controllers
            .get(webview_id)
            .map(|controller| controller.incognito)
    }

    fn is_current(&self, webview_id: &str, native_tag: &str) -> bool {
        self.controllers
            .get(webview_id)
            .map(|controller| controller.native_tag.as_str())
            == Some(native_tag)
    }

    fn clear(&mut self) {
        self.controllers.clear();
    }
}

static CONTROLLERS: LazyLock<RwLock<ControllerState>> =
    LazyLock::new(|| RwLock::new(ControllerState::default()));

pub(crate) fn on_attached(webview_id: &str, native_tag: &str, incognito: bool) -> Result<()> {
    CONTROLLERS
        .write()
        .map_err(|_| Error::from_reason("Failed to update WebView controller tag registry"))?
        .attach(webview_id, native_tag, incognito);
    Ok(())
}

pub(crate) fn on_removed(webview_id: &str, native_tag: &str) -> Result<()> {
    CONTROLLERS
        .write()
        .map_err(|_| Error::from_reason("Failed to update WebView controller tag registry"))?
        .remove(webview_id, native_tag);
    Ok(())
}

pub fn native_tag_for(webview_id: &str) -> Result<String> {
    CONTROLLERS
        .read()
        .map_err(|_| Error::from_reason("Failed to read WebView controller tag registry"))?
        .native_tag(webview_id)
        .ok_or_else(|| {
            Error::from_reason(format!(
                "WebView '{webview_id}' has no attached ArkWeb controller"
            ))
        })
}

/// Resolves the cookie store mode of the live controller behind `webview_id`.
///
/// Errors when the id has no attached controller (never created, already removed, or
/// retiring), exactly like the former ArkTS `controllerEntry` lookup: a stale handle must
/// never silently fall back to the persistent jar, where "clear this profile's cookies"
/// would turn into "log the user out of every site".
pub(crate) fn incognito_for(webview_id: &str) -> Result<bool> {
    CONTROLLERS
        .read()
        .map_err(|_| Error::from_reason("Failed to read WebView controller tag registry"))?
        .incognito(webview_id)
        .ok_or_else(|| {
            Error::from_reason(format!(
                "WebView '{webview_id}' has no attached ArkWeb controller"
            ))
        })
}

pub(crate) fn is_current(webview_id: &str, native_tag: &str) -> Result<bool> {
    Ok(CONTROLLERS
        .read()
        .map_err(|_| Error::from_reason("Failed to read WebView controller tag registry"))?
        .is_current(webview_id, native_tag))
}

pub(crate) fn clear_attached() -> Result<()> {
    CONTROLLERS
        .write()
        .map_err(|_| Error::from_reason("Failed to clear WebView controller tag registry"))?
        .clear();
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::ControllerState;

    #[test]
    fn stale_controller_removal_cannot_clear_a_replacement_tag() {
        let mut state = ControllerState::default();
        state.attach("detail", "native-a", false);
        state.attach("detail", "native-b", true);
        assert!(!state.is_current("detail", "native-a"));
        assert!(state.is_current("detail", "native-b"));
        assert!(!state.remove("detail", "native-a"));
        assert_eq!(state.native_tag("detail").as_deref(), Some("native-b"));
        // The replacement carries its own cookie store mode.
        assert_eq!(state.incognito("detail"), Some(true));
        assert!(state.remove("detail", "native-b"));
        assert!(state.native_tag("detail").is_none());
        assert!(state.incognito("detail").is_none());

        state.attach("detail", "native-c", false);
        assert_eq!(state.incognito("detail"), Some(false));
        state.clear();
        assert!(state.native_tag("detail").is_none());
    }

    #[test]
    fn incognito_lookup_requires_an_attached_controller() {
        // No controller attached: fail instead of defaulting to the persistent jar
        // (the former ArkTS behavior threw from `controllerEntry`).
        let error = super::incognito_for("controller-incognito-missing").unwrap_err();
        assert!(error.reason.contains("no attached ArkWeb controller"));

        super::on_attached("controller-incognito-test", "native-incognito", true).unwrap();
        assert!(super::incognito_for("controller-incognito-test").unwrap());
        super::on_removed("controller-incognito-test", "native-incognito").unwrap();
        assert!(super::incognito_for("controller-incognito-test").is_err());
    }
}
