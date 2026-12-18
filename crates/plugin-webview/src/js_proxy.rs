//! Web-page JavaScript -> Rust proxy support scoped to one [`WebviewSessionState`].

use std::{
    collections::BTreeMap,
    sync::{Arc, Mutex, Weak},
};

use napi_ohos::{Error, Result};
use ohos_web_binding::WebProxyBuilder as ArkWebProxyBuilder;
use openharmony_ability::OpenHarmonyApp;

use crate::{client::WebviewClient, session::WebviewSessionState};

type ProxyCallback = Arc<Mutex<Box<dyn FnMut(String, Vec<String>) + Send + 'static>>>;

#[derive(Clone)]
struct ProxyMethod {
    name: String,
    callback: ProxyCallback,
}

#[derive(Clone)]
struct ProxyDeclaration {
    webview_id: String,
    object_name: String,
    methods: Vec<ProxyMethod>,
}

#[derive(Default)]
pub(crate) struct ProxyState {
    /// Business WebView ID -> process-unique ArkWeb controller tag.
    attached_webviews: BTreeMap<String, String>,
    declarations: BTreeMap<String, Vec<ProxyDeclaration>>,
}

/// Builder for a persistent JavaScript object exposed to a WebView page.
///
/// The registered object is available as `window.<object_name>` and each declared method receives
/// the module-local business WebView ID plus stringified page arguments.
pub struct WebviewJavascriptProxyBuilder {
    webview_id: String,
    object_name: String,
    methods: Vec<ProxyMethod>,
}

impl WebviewJavascriptProxyBuilder {
    pub fn new(webview_id: impl Into<String>, object_name: impl Into<String>) -> Self {
        Self {
            webview_id: webview_id.into(),
            object_name: object_name.into(),
            methods: Vec::new(),
        }
    }

    /// Adds a `window.<object_name>.<method_name>(...args)` callback.
    pub fn add_method<F>(mut self, method_name: impl Into<String>, callback: F) -> Self
    where
        F: FnMut(String, Vec<String>) + Send + 'static,
    {
        self.methods.push(ProxyMethod {
            name: method_name.into(),
            callback: Arc::new(Mutex::new(Box::new(callback))),
        });
        self
    }

    /// Queues the declaration on the session owned by `client`, or installs it immediately
    /// and reloads the page when the controller is already attached.
    pub fn build(self, client: &WebviewClient) -> Result<()> {
        client.ensure_active()?;
        self.build_in_session(&client.session_arc())
    }

    /// Queues the declaration on the `WebviewBridgePlugin` registered on `app`.
    pub fn build_for_app(self, app: &OpenHarmonyApp) -> Result<()> {
        let session = WebviewSessionState::from_app(app)?;
        self.build_in_session(&session)
    }

    pub(crate) fn build_in_session(self, session: &Arc<WebviewSessionState>) -> Result<()> {
        let declaration = self.into_declaration()?;
        let declaration_to_install = {
            let mut state = session
                .proxies
                .lock()
                .map_err(|_| Error::from_reason("Failed to lock WebView JavaScript proxy state"))?;
            session.ensure_active()?;
            let native_tag = state
                .attached_webviews
                .get(&declaration.webview_id)
                .cloned();
            state
                .declarations
                .entry(declaration.webview_id.clone())
                .or_default()
                .push(declaration.clone());
            native_tag.map(|native_tag| (declaration, native_tag))
        };
        if let Some((declaration, native_tag)) = declaration_to_install {
            install(session, declaration, &native_tag, true)?;
        }
        Ok(())
    }

    fn into_declaration(self) -> Result<ProxyDeclaration> {
        if self.webview_id.trim().is_empty() {
            return Err(Error::from_reason(
                "WebView JavaScript proxy id must not be empty",
            ));
        }
        if self.object_name.trim().is_empty() {
            return Err(Error::from_reason(
                "WebView JavaScript proxy object name must not be empty",
            ));
        }
        if self.methods.is_empty()
            || self
                .methods
                .iter()
                .any(|method| method.name.trim().is_empty())
        {
            return Err(Error::from_reason(
                "WebView JavaScript proxy must declare one or more non-empty method names",
            ));
        }
        Ok(ProxyDeclaration {
            webview_id: self.webview_id,
            object_name: self.object_name,
            methods: self.methods,
        })
    }
}

/// Flushes queued page-to-Rust proxies once ArkTS has attached the native controller.
pub(crate) fn on_controller_attached(
    session: &Arc<WebviewSessionState>,
    webview_id: &str,
    native_tag: &str,
) -> Result<()> {
    let declarations = {
        let mut state = session
            .proxies
            .lock()
            .map_err(|_| Error::from_reason("Failed to lock WebView JavaScript proxy state"))?;
        session.ensure_active()?;
        let previous_tag = state
            .attached_webviews
            .insert(webview_id.to_owned(), native_tag.to_owned());
        if previous_tag.as_deref() == Some(native_tag) {
            return Ok(());
        }
        state
            .declarations
            .get(webview_id)
            .cloned()
            .unwrap_or_default()
    };

    for declaration in declarations {
        install(session, declaration, native_tag, false)?;
    }
    Ok(())
}

/// Marks a controller detached within `session`. Declarations remain queued for a future
/// controller in the same session until `AbilityDestroyed` or explicit rollback.
pub(crate) fn on_controller_removed(
    session: &WebviewSessionState,
    webview_id: &str,
    native_tag: &str,
) -> Result<()> {
    let mut state = session
        .proxies
        .lock()
        .map_err(|_| Error::from_reason("Failed to lock WebView JavaScript proxy state"))?;
    if state.attached_webviews.get(webview_id).map(String::as_str) != Some(native_tag) {
        return Ok(());
    }
    state.attached_webviews.remove(webview_id);
    Ok(())
}

/// Clears controller-generation state at component detachment (`UiContextDestroyed`).
pub(crate) fn clear_attached(session: &WebviewSessionState) -> Result<()> {
    session
        .proxies
        .lock()
        .map_err(|_| Error::from_reason("Failed to clear WebView JavaScript proxy state"))?
        .attached_webviews
        .clear();
    Ok(())
}

/// Clears all proxy state when the Ability session ends (`AbilityDestroyed`).
pub(crate) fn clear_all(session: &WebviewSessionState) -> Result<()> {
    let mut state = session
        .proxies
        .lock()
        .map_err(|_| Error::from_reason("Failed to clear WebView JavaScript proxy state"))?;
    state.attached_webviews.clear();
    state.declarations.clear();
    Ok(())
}

/// Drops queued proxy declarations for `webview_id` within `session`.
pub(crate) fn remove_declarations(
    session: &WebviewSessionState,
    webview_id: &str,
) -> Result<usize> {
    let mut state = session
        .proxies
        .lock()
        .map_err(|_| Error::from_reason("Failed to lock WebView JavaScript proxy state"))?;
    session.ensure_active()?;
    let dropped = state
        .declarations
        .remove(webview_id)
        .map(|decls| decls.len())
        .unwrap_or(0);
    Ok(dropped)
}

fn invoke_proxy_method(
    weak_session: &Weak<WebviewSessionState>,
    webview_id: &str,
    native_tag: &str,
    object_name: &str,
    method_name: &str,
    arguments: Vec<String>,
) -> bool {
    let Some(session) = weak_session.upgrade() else {
        return false;
    };
    if session.is_retired() {
        return false;
    }
    let callback = {
        let Ok(state) = session.proxies.lock() else {
            return false;
        };
        if state.attached_webviews.get(webview_id).map(String::as_str) != Some(native_tag) {
            return false;
        }
        state.declarations.get(webview_id).and_then(|declarations| {
            declarations
                .iter()
                .rev()
                .filter(|decl| decl.object_name == object_name)
                .find_map(|decl| {
                    decl.methods
                        .iter()
                        .rev()
                        .find(|method| method.name == method_name)
                        .map(|method| Arc::clone(&method.callback))
                })
        })
    };
    if let Some(callback) = callback {
        if let Ok(mut callback) = callback.lock() {
            callback(webview_id.to_owned(), arguments);
            return true;
        }
    }
    false
}

fn make_proxy_method_invoker(
    session: &Arc<WebviewSessionState>,
    webview_id: String,
    native_tag: String,
    object_name: String,
    method_name: String,
) -> impl Fn(String, Vec<String>) + Send + 'static {
    // Capture only Weak<WebviewSessionState> + identifiers so ohos-web-binding's leaked
    // proxy closure never retains strong user callback captures after session cleanup.
    let weak_session = Arc::downgrade(session);
    move |_native_tag, arguments| {
        invoke_proxy_method(
            &weak_session,
            &webview_id,
            &native_tag,
            &object_name,
            &method_name,
            arguments,
        );
    }
}

fn install(
    session: &Arc<WebviewSessionState>,
    declaration: ProxyDeclaration,
    native_tag: &str,
    refresh_after_install: bool,
) -> Result<()> {
    let webview_id = declaration.webview_id;
    let object_name = declaration.object_name;
    let mut builder = ArkWebProxyBuilder::new(native_tag.to_owned(), object_name.clone());
    for method in declaration.methods {
        let invoker = make_proxy_method_invoker(
            session,
            webview_id.clone(),
            native_tag.to_owned(),
            object_name.clone(),
            method.name.clone(),
        );
        builder = builder.add_method(method.name, invoker);
    }

    let proxy = builder.build().map_err(|error| {
        Error::from_reason(format!(
            "Failed to register WebView JavaScript proxy: {error}"
        ))
    })?;
    if refresh_after_install {
        proxy.refresh().map_err(|error| {
            Error::from_reason(format!(
                "Failed to refresh WebView after JavaScript proxy registration: {error}"
            ))
        })?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn proxy_builder_rejects_invalid_declarations_before_touching_arkweb() {
        let session = Arc::new(WebviewSessionState::default());
        assert!(WebviewJavascriptProxyBuilder::new("", "native")
            .add_method("echo", |_tag, _arguments| {})
            .build_in_session(&session)
            .is_err());
        assert!(WebviewJavascriptProxyBuilder::new("web", "")
            .add_method("echo", |_tag, _arguments| {})
            .build_in_session(&session)
            .is_err());
        assert!(WebviewJavascriptProxyBuilder::new("web", "native")
            .build_in_session(&session)
            .is_err());
    }

    #[test]
    fn proxy_declarations_are_isolated_per_session_and_cleared_on_session_end() {
        let session_a = Arc::new(WebviewSessionState::default());
        let session_b = Arc::new(WebviewSessionState::default());

        WebviewJavascriptProxyBuilder::new("web", "native")
            .add_method("echo", |_tag, _arguments| {})
            .build_in_session(&session_a)
            .unwrap();

        assert_eq!(remove_declarations(&session_b, "web").unwrap(), 0);
        assert_eq!(remove_declarations(&session_a, "web").unwrap(), 1);
        assert_eq!(remove_declarations(&session_a, "web").unwrap(), 0);
    }

    #[test]
    fn proxy_invoker_holds_no_strong_callback_reference_and_enforces_active_tag() {
        let session = Arc::new(WebviewSessionState::default());
        let captured = Arc::new(Mutex::new(Vec::<(String, Vec<String>)>::new()));
        let captured_weak = Arc::downgrade(&captured);
        let sentinel = Arc::new(());
        let sentinel_weak = Arc::downgrade(&sentinel);

        WebviewJavascriptProxyBuilder::new("web", "native")
            .add_method("echo", move |id, args| {
                let _keep = &sentinel;
                captured.lock().unwrap().push((id, args));
            })
            .build_in_session(&session)
            .unwrap();

        {
            let mut state = session.proxies.lock().unwrap();
            state
                .attached_webviews
                .insert("web".to_owned(), "tag-1".to_owned());
        }

        let invoker = make_proxy_method_invoker(
            &session,
            "web".to_owned(),
            "tag-1".to_owned(),
            "native".to_owned(),
            "echo".to_owned(),
        );
        invoker("tag-1".to_owned(), vec!["hello".to_owned()]);
        assert_eq!(
            *captured_weak.upgrade().unwrap().lock().unwrap(),
            vec![("web".to_owned(), vec!["hello".to_owned()])]
        );

        // Replacing the attached tag suppresses stale invocations.
        {
            let mut state = session.proxies.lock().unwrap();
            state
                .attached_webviews
                .insert("web".to_owned(), "tag-2".to_owned());
        }
        invoker("tag-1".to_owned(), vec!["stale".to_owned()]);
        assert_eq!(captured_weak.upgrade().unwrap().lock().unwrap().len(), 1);

        // Clearing the session drops user callback captures even while `invoker` is still alive.
        session.clear_all().unwrap();
        assert!(sentinel_weak.upgrade().is_none());
        assert!(captured_weak.upgrade().is_none());

        invoker("tag-1".to_owned(), vec!["after-clear".to_owned()]);
    }
}
