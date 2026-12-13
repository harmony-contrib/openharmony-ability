//! Native-tree presentation, target-indexed event routing, and callback snapshots.

use std::{
    collections::BTreeMap,
    sync::{Arc, Mutex},
};

use napi_derive_ohos::napi;
use napi_ohos::{Error, Result};
use openharmony_ability::{impl_bridge_napi_type, OpenHarmonyApp};

use crate::{contracts::WebviewCreateRequest, WebviewBridgePlugin};

pub(crate) struct Registration<E> {
    callback: Arc<dyn Fn(E) + Send + Sync>,
}

pub(crate) struct NativeEvents<E> {
    entries: Mutex<BTreeMap<u32, Arc<Registration<E>>>>,
}

impl<E> Default for NativeEvents<E> {
    fn default() -> Self {
        Self {
            entries: Mutex::new(BTreeMap::new()),
        }
    }
}

impl<E> NativeEvents<E> {
    pub(crate) fn register(
        &self,
        target_id: u32,
        callback: impl Fn(E) + Send + Sync + 'static,
    ) -> Arc<Registration<E>> {
        let entry = Arc::new(Registration {
            callback: Arc::new(callback),
        });
        let previous = self
            .entries
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .insert(target_id, entry.clone());
        drop(previous);
        entry
    }

    pub(crate) fn remove(&self, target_id: u32, expected: &Arc<Registration<E>>) {
        let removed = {
            let mut entries = self
                .entries
                .lock()
                .unwrap_or_else(|error| error.into_inner());
            if entries
                .get(&target_id)
                .is_some_and(|entry| Arc::ptr_eq(entry, expected))
            {
                entries.remove(&target_id)
            } else {
                None
            }
        };
        drop(removed);
    }

    pub(crate) fn dispatch(&self, target_id: u32, event: E) {
        let entry = self
            .entries
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .get(&target_id)
            .cloned();
        if let Some(entry) = entry {
            (entry.callback)(event);
        }
    }

    pub(crate) fn clear(&self) {
        let drained = std::mem::take(
            &mut *self
                .entries
                .lock()
                .unwrap_or_else(|error| error.into_inner()),
        );
        drop(drained);
    }
}

/// Configuration of a WebView embedded in a native attachment target.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct NativeWebviewSettings {
    /// Module-local controller ID.
    pub id: String,
    /// Whether the page can scroll.
    pub scroll_enabled: bool,
    /// Script evaluated at the end of each page load.
    pub injected_javascript: Option<String>,
    /// Base URL used for relative resources in inline HTML.
    pub html_base_url: Option<String>,
    /// Opt in to forwarding unhandled keys and Tab focus-boundary events via
    /// [`NativeWebviewKeyEvents`].
    pub forward_key_events: Option<bool>,
}
impl_bridge_napi_type!(NativeWebviewSettings, "ohos.webview.NativeSettings");

/// Creates a WebView under an Ability-owned native attachment target.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewNativeCreateRequest {
    pub target_id: u32,
    pub webview: WebviewCreateRequest,
    pub settings: NativeWebviewSettings,
}
impl_bridge_napi_type!(
    WebviewNativeCreateRequest,
    "ohos.webview.NativeCreateRequest"
);

/// Native-embedding WebView state captured synchronously by ArkTS.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct NativeWebviewEvent {
    /// Module-local controller ID.
    pub id: String,
    /// Native attachment target paired with this controller.
    pub target_id: u32,
    /// start, finish, title, error, focus or blur.
    pub phase: String,
    /// Current document URL.
    pub url: String,
    /// Current document title.
    pub title: String,
    /// Whether navigation is in progress.
    pub loading: bool,
    /// Whether history has a previous entry.
    pub can_go_back: bool,
    /// Whether history has a following entry.
    pub can_go_forward: bool,
    /// Platform error description.
    pub message: Option<String>,
    /// Platform error code.
    pub code: Option<i32>,
}
impl_bridge_napi_type!(NativeWebviewEvent, "ohos.webview.NativeEvent");

/// Keyboard boundary / unhandled-key notification from an embedded WebView.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct NativeWebviewKeyEvent {
    pub id: String,
    /// Process-unique controller generation used to reject events from a replaced WebView.
    pub native_tag: String,
    pub target_id: u32,
    /// `"tab-out"` or `"key"`.
    pub kind: String,
    pub key: String,
    pub code: String,
    pub key_code: i32,
    pub shift: bool,
    pub ctrl: bool,
    pub alt: bool,
    pub meta: bool,
    pub repeat: bool,
}
impl_bridge_napi_type!(NativeWebviewKeyEvent, "ohos.webview.NativeKeyEvent");

/// Owns a callback declaration for one native attachment target.
/// A new declaration replaces the previous one; an old guard cannot remove it.
pub struct NativeWebviewEvents {
    target_id: u32,
    routes: Arc<NativeEvents<NativeWebviewEvent>>,
    registration: Arc<Registration<NativeWebviewEvent>>,
}

impl NativeWebviewEvents {
    /// Registers before creating the matching native controller.
    /// Filters incoming events to those matching `event.id == id`.
    pub fn new(
        app: &OpenHarmonyApp,
        id: String,
        target_id: u32,
        callback: impl Fn(NativeWebviewEvent) + Send + Sync + 'static,
    ) -> Result<Self> {
        if id.trim().is_empty() || target_id == 0 {
            return Err(Error::from_reason(
                "native WebView events require an ID and attachment target",
            ));
        }
        let plugin = app
            .registered_plugin::<WebviewBridgePlugin>()?
            .ok_or_else(|| Error::from_reason("WebView plugin is not registered"))?;
        let routes = plugin.session().native_events();
        let registration = routes.register(target_id, move |event: NativeWebviewEvent| {
            if event.id == id {
                callback(event);
            }
        });
        Ok(Self {
            target_id,
            routes,
            registration,
        })
    }
}

impl Drop for NativeWebviewEvents {
    fn drop(&mut self) {
        self.routes.remove(self.target_id, &self.registration);
    }
}

/// Owns keyboard boundary / unhandled-key subscriptions for one native attachment target.
pub struct NativeWebviewKeyEvents {
    target_id: u32,
    routes: Arc<NativeEvents<NativeWebviewKeyEvent>>,
    registration: Arc<Registration<NativeWebviewKeyEvent>>,
}

impl NativeWebviewKeyEvents {
    pub fn new(
        app: &OpenHarmonyApp,
        id: String,
        target_id: u32,
        callback: impl Fn(NativeWebviewKeyEvent) + Send + Sync + 'static,
    ) -> Result<Self> {
        if id.trim().is_empty() || target_id == 0 {
            return Err(Error::from_reason(
                "native WebView key events require an ID and attachment target",
            ));
        }
        let plugin = app
            .registered_plugin::<WebviewBridgePlugin>()?
            .ok_or_else(|| Error::from_reason("WebView plugin is not registered"))?;
        let routes = plugin.session().native_key_events();
        let registration = routes.register(target_id, move |event: NativeWebviewKeyEvent| {
            if event.id == id {
                callback(event);
            }
        });
        Ok(Self {
            target_id,
            routes,
            registration,
        })
    }
}

impl Drop for NativeWebviewKeyEvents {
    fn drop(&mut self) {
        self.routes.remove(self.target_id, &self.registration);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn routes_are_target_indexed_and_plugin_local() {
        let a = NativeEvents::default();
        let b = NativeEvents::default();
        let received = Arc::new(Mutex::new(Vec::new()));
        let _registration = a.register(7, {
            let received = received.clone();
            move |event: u32| received.lock().unwrap().push(event)
        });
        b.dispatch(7, 1);
        a.dispatch(8, 2);
        a.dispatch(7, 3);
        assert_eq!(*received.lock().unwrap(), [3]);
    }

    #[test]
    fn stale_guard_cannot_remove_replacement() {
        let routes = NativeEvents::default();
        let received = Arc::new(Mutex::new(Vec::new()));
        let old = routes.register(7, |_| panic!("replaced callback"));
        let new = routes.register(7, {
            let received = received.clone();
            move |event: u32| received.lock().unwrap().push(event)
        });
        routes.remove(7, &old);
        routes.dispatch(7, 1);
        routes.remove(7, &new);
        routes.dispatch(7, 2);
        assert_eq!(*received.lock().unwrap(), [1]);
    }

    #[test]
    fn callback_runs_without_holding_registry_lock() {
        let routes = Arc::new(NativeEvents::default());
        let _registration = routes.register(7, {
            let routes = Arc::downgrade(&routes);
            move |(): ()| {
                routes.upgrade().unwrap().register(8, |_| {});
            }
        });
        routes.dispatch(7, ());
    }

    #[test]
    fn native_webview_events_filters_by_controller_id() {
        let app = OpenHarmonyApp::new();
        app.register_plugin(WebviewBridgePlugin::new()).unwrap();
        let seen = Arc::new(Mutex::new(Vec::<String>::new()));
        let _guard = NativeWebviewEvents::new(&app, "web-a".into(), 9, {
            let seen = Arc::clone(&seen);
            move |event| seen.lock().unwrap().push(event.phase)
        })
        .unwrap();

        let routes = app
            .registered_plugin::<WebviewBridgePlugin>()
            .unwrap()
            .unwrap()
            .session()
            .native_events();
        let make = |id: &str, phase: &str| NativeWebviewEvent {
            id: id.into(),
            target_id: 9,
            phase: phase.into(),
            url: String::new(),
            title: String::new(),
            loading: false,
            can_go_back: false,
            can_go_forward: false,
            message: None,
            code: None,
        };
        routes.dispatch(9, make("web-b", "ignored"));
        routes.dispatch(9, make("web-a", "finish"));
        assert_eq!(*seen.lock().unwrap(), vec!["finish"]);
    }
}
