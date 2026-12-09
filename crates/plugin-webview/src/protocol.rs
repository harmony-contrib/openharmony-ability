//! Native custom-protocol support owned by the WebView capability crate.
//!
//! Scheme declarations are collected during the `#[ability]` initializer. `WebviewBridgePlugin`
//! flushes them immediately before ArkTS initializes the Web engine, which keeps the core bridge
//! unaware of WebView-specific global state.

use std::{
    borrow::Cow,
    collections::{BTreeMap, BTreeSet},
    sync::{Arc, LazyLock, Mutex},
};

use http::{HeaderName, HeaderValue, Request, Response};
use napi_ohos::{Error, Result};
use ohos_web_binding::{ArkWebResponse, CustomProtocol, CustomProtocolHandler, Web};

use crate::{callbacks, WebviewHttpsInterceptRequest, WebviewHttpsInterceptResponse};

/// Synthetic scheme handler that serves `https://<protocol>.localhost/...` interception.
///
/// ArkWeb accepts a scheme handler for the standard `https` scheme; the handler declines
/// (`intercept = false`) every request whose host is not `<protocol>.localhost` for a
/// protocol assigned to that WebView, so ordinary traffic keeps the network stack.
const HTTPS_INTERCEPT_SCHEME: &str = "https";

type NativeResponse = Response<Cow<'static, [u8]>>;
type NativeRequest = Request<Vec<u8>>;
type Responder = Box<dyn FnOnce(NativeResponse)>;
type ProtocolCallback = Arc<
    dyn Fn(&str, WebviewProtocolRequest, bool, WebviewProtocolResponder) + Send + Sync + 'static,
>;

#[derive(Clone)]
struct ProtocolDeclaration {
    scheme: String,
    callback: ProtocolCallback,
}

#[derive(Default)]
struct ProtocolState {
    schemes: BTreeMap<String, u32>,
    sealed: bool,
    flushed: bool,
    engine_initialized: bool,
    /// Rust-owned declarations survive a controller remove/create cycle for the same WebView ID.
    declarations: BTreeMap<String, BTreeMap<String, ProtocolDeclaration>>,
    /// A controller-attached event is the earliest point where ArkWeb guarantees that a
    /// BrowserContext exists for a concrete Web component.
    /// Business WebView ID -> process-unique ArkWeb controller tag.
    attached_webviews: BTreeMap<String, String>,
    /// Per-native-tag installation bookkeeping prevents a concurrent declaration and
    /// controller-attached callback from registering the same handler twice, without allowing a
    /// stale controller completion to mark its replacement as installed.
    installing_schemes: BTreeMap<String, BTreeSet<String>>,
    installed_schemes: BTreeMap<String, BTreeSet<String>>,
    /// https-scheme protocols assigned to a WebView through [`bind_https_intercept`].
    /// The single synthetic `https` scheme handler consults this set at request time, so
    /// extending the set on an attached controller needs no reinstallation. Like custom
    /// protocol declarations, assignments survive a controller remove/create cycle for the
    /// same WebView ID.
    https_intercepts: BTreeMap<String, BTreeSet<String>>,
}

static PROTOCOL_STATE: LazyLock<Mutex<ProtocolState>> =
    LazyLock::new(|| Mutex::new(ProtocolState::default()));

/// ArkWeb scheme flags re-exported under the WebView plugin API.
pub use ohos_web_binding::CustomProtocolOption as WebviewProtocolOptions;

/// Registers a named custom-scheme declaration before ArkTS initializes the Web engine.
///
/// Call [`Self::register`] in the `#[ability]` initializer, before the `WebviewBridgePlugin` is
/// registered. The plugin flushes declarations at its `before-engine-init` event. Registering a
/// new scheme after the engine has started is rejected deterministically.
pub struct WebviewProtocol;

impl WebviewProtocol {
    pub fn register(scheme: impl AsRef<str>, options: WebviewProtocolOptions) -> Result<()> {
        let scheme = scheme.as_ref();
        validate_scheme(scheme)?;

        let mut state = PROTOCOL_STATE
            .lock()
            .map_err(|_| Error::from_reason("Failed to lock WebView protocol state"))?;
        let options_bits = options.bits();
        if !scheme_registration_needed(&state, scheme, options_bits)? {
            return Ok(());
        }

        CustomProtocol::add_protocol_with_option(scheme, options);
        state.schemes.insert(scheme.to_owned(), options_bits);
        Ok(())
    }

    pub(crate) fn flush_before_engine_init() -> Result<()> {
        let mut state = PROTOCOL_STATE
            .lock()
            .map_err(|_| Error::from_reason("Failed to lock WebView protocol state"))?;
        if state.engine_initialized || state.flushed {
            return Ok(());
        }
        if !state.sealed {
            return Err(Error::from_reason(
                "WebView scheme declarations must be sealed before platform registration",
            ));
        }
        CustomProtocol::register();
        state.flushed = true;
        Ok(())
    }

    pub(crate) fn seal_before_engine_init() -> Result<()> {
        let mut state = PROTOCOL_STATE
            .lock()
            .map_err(|_| Error::from_reason("Failed to lock WebView protocol state"))?;
        state.sealed = true;
        Ok(())
    }

    pub(crate) fn validate_process_schemes(registered_schemes: &[(String, u32)]) -> Result<()> {
        let state = PROTOCOL_STATE
            .lock()
            .map_err(|_| Error::from_reason("Failed to lock WebView protocol state"))?;
        ensure_schemes_registered(&state, registered_schemes)
    }

    pub(crate) fn mark_engine_initialized(registered_schemes: &[(String, u32)]) -> Result<()> {
        let mut state = PROTOCOL_STATE
            .lock()
            .map_err(|_| Error::from_reason("Failed to lock WebView protocol state"))?;
        ensure_schemes_registered(&state, registered_schemes)?;
        if state.engine_initialized {
            return Ok(());
        }
        // A native module can be activated after another module initialized ArkWeb. Matching
        // schemes are already registered process-wide, so this module joins without calling the
        // pre-init platform API again. New or conflicting schemes were rejected above.
        state.sealed = true;
        state.flushed = true;
        state.engine_initialized = true;
        Ok(())
    }

    pub(crate) fn declared_schemes() -> Result<Vec<(String, u32)>> {
        let state = PROTOCOL_STATE
            .lock()
            .map_err(|_| Error::from_reason("Failed to lock WebView protocol state"))?;
        Ok(state
            .schemes
            .iter()
            .map(|(scheme, options)| (scheme.clone(), *options))
            .collect())
    }

    fn require_declared(scheme: &str) -> Result<()> {
        validate_scheme(scheme)?;
        let state = PROTOCOL_STATE
            .lock()
            .map_err(|_| Error::from_reason("Failed to lock WebView protocol state"))?;
        if !state.schemes.contains_key(scheme) {
            return Err(Error::from_reason(format!(
                "WebView scheme '{scheme}' was not declared with WebviewProtocol::register"
            )));
        }
        Ok(())
    }
}

fn ensure_schemes_registered(
    state: &ProtocolState,
    registered_schemes: &[(String, u32)],
) -> Result<()> {
    for (scheme, options) in &state.schemes {
        if registered_schemes
            .iter()
            .any(|(registered, registered_options)| {
                registered == scheme && registered_options == options
            })
        {
            continue;
        }
        return Err(Error::from_reason(format!(
            "WebView scheme '{scheme}' from this native module was not registered with matching options before the process-global engine initialized"
        )));
    }
    Ok(())
}

fn scheme_registration_needed(
    state: &ProtocolState,
    scheme: &str,
    options_bits: u32,
) -> Result<bool> {
    if let Some(existing) = state.schemes.get(scheme) {
        if *existing != options_bits {
            return Err(Error::from_reason(format!(
                "WebView scheme '{scheme}' was already registered with different options"
            )));
        }
        // Native module statics survive Ability recreation. Repeating the same declaration is a
        // no-op even after the process-global engine has started.
        return Ok(false);
    }
    if state.engine_initialized {
        return Err(Error::from_reason(format!(
            "WebView scheme '{scheme}' must be registered before Web engine initialization"
        )));
    }
    if state.sealed || state.flushed {
        return Err(Error::from_reason(format!(
            "WebView scheme '{scheme}' must be registered before WebviewBridgePlugin begins Web engine initialization"
        )));
    }
    Ok(true)
}

/// An HTTP-style request delivered for a custom WebView scheme.
pub type WebviewProtocolRequest = NativeRequest;

/// An HTTP-style response consumed by a custom WebView scheme.
pub type WebviewProtocolResponse = NativeResponse;

/// One-shot responder for a custom-scheme request.
///
/// It is `Send` so an async application handler may resolve it on its own worker. ArkWeb owns the
/// underlying handle until the response is delivered.
pub struct WebviewProtocolResponder {
    responder: Responder,
}

unsafe impl Send for WebviewProtocolResponder {}

impl WebviewProtocolResponder {
    pub fn respond<T: Into<Cow<'static, [u8]>>>(self, response: Response<T>) {
        let (parts, body) = response.into_parts();
        (self.responder)(Response::from_parts(parts, body.into()));
    }
}

/// Declares a custom-scheme handler for a module-local WebView ID.
///
/// The declaration may be made before the ArkTS node exists. The handler is attached only when
/// the Web component reports `controller-attached`, after ArkWeb has created its BrowserContext
/// and before the plugin performs the initial navigation. This keeps the first custom-scheme load
/// race-free without retaining an ArkTS object or calling ArkWeb before it is ready.
pub fn bind_custom_protocol<S, F>(
    webview_id: impl Into<String>,
    scheme: S,
    callback: F,
) -> Result<()>
where
    S: AsRef<str>,
    F: Fn(&str, WebviewProtocolRequest, bool) -> Option<WebviewProtocolResponse>
        + Send
        + Sync
        + 'static,
{
    bind_custom_protocol_async(
        webview_id,
        scheme,
        move |url, request, is_main_frame, responder| {
            if let Some(response) = callback(url, request, is_main_frame) {
                responder.respond(response);
            }
        },
    )
}

/// Asynchronous custom-scheme variant. The handler owns the responder and may resolve it later.
pub fn bind_custom_protocol_async<S, F>(
    webview_id: impl Into<String>,
    scheme: S,
    callback: F,
) -> Result<()>
where
    S: AsRef<str>,
    F: Fn(&str, WebviewProtocolRequest, bool, WebviewProtocolResponder) + Send + Sync + 'static,
{
    let webview_id = webview_id.into();
    let scheme = scheme.as_ref().to_owned();
    validate_webview_id(&webview_id)?;
    WebviewProtocol::require_declared(&scheme)?;

    let declaration = ProtocolDeclaration {
        scheme: scheme.clone(),
        callback: Arc::new(callback),
    };
    let declaration_to_install = {
        let mut state = PROTOCOL_STATE
            .lock()
            .map_err(|_| Error::from_reason("Failed to lock WebView protocol state"))?;
        let is_new_declaration = {
            let declarations = state.declarations.entry(webview_id.clone()).or_default();
            if declarations.contains_key(&scheme) {
                false
            } else {
                declarations.insert(scheme.clone(), declaration.clone());
                true
            }
        };
        let native_tag = state.attached_webviews.get(&webview_id).cloned();
        match native_tag {
            Some(native_tag)
                if is_new_declaration && reserve_installation(&mut state, &native_tag, &scheme) =>
            {
                Some((declaration, native_tag))
            }
            _ => {
                // Declarations are persistent. Treat a retry as idempotent so an application can
                // retry a failed create without replacing a closure that an existing controller
                // uses.
                None
            }
        }
    };

    if let Some((declaration, native_tag)) = declaration_to_install {
        install_and_record(&webview_id, &native_tag, declaration)?;
    }
    Ok(())
}

/// Records https-scheme protocol assignments for `webview_id` without touching an
/// already-attached controller.
///
/// Create paths use this instead of [`bind_https_intercept`]: the controller they are about to
/// attach installs the handler from `controller-attached` ahead of the first navigation. If a
/// same-ID predecessor were still attached (ArkTS removes it only after the create request),
/// installing here would reconfigure the outgoing controller and call ArkWeb from whatever
/// thread ran `create` instead of the N-API main thread.
pub(crate) fn record_https_intercept(webview_id: &str, protocols: Vec<String>) -> Result<()> {
    validate_webview_id(webview_id)?;
    let mut accepted = BTreeSet::new();
    for protocol in protocols {
        accepted.insert(normalize_https_protocol(&protocol)?);
    }
    if accepted.is_empty() {
        return Ok(());
    }
    let mut state = PROTOCOL_STATE
        .lock()
        .map_err(|_| Error::from_reason("Failed to lock WebView protocol state"))?;
    state
        .https_intercepts
        .entry(webview_id.to_owned())
        .or_default()
        .extend(accepted);
    Ok(())
}

/// Assigns https-scheme protocols to a WebView for native interception.
///
/// A request whose URL is `https://<protocol>.localhost[:port]/...` and whose `<protocol>` is in
/// the WebView's assigned set is resolved synchronously against the Rust
/// [`crate::WebviewCallbacksBuilder::on_https_intercept_request`] handler and answered from the
/// Rust side; every other request falls through to ArkWeb's network stack. The assignment may be
/// made before the ArkTS node exists; the synthetic `https` scheme handler is installed when the
/// controller attaches (or immediately when it is already attached). Names are normalized to
/// lowercase because ArkWeb lowercases URL hosts. Assignments are idempotent and cumulative.
pub fn bind_https_intercept(webview_id: impl Into<String>, protocols: Vec<String>) -> Result<()> {
    let webview_id = webview_id.into();
    record_https_intercept(&webview_id, protocols)?;
    let install_target = {
        let mut state = PROTOCOL_STATE
            .lock()
            .map_err(|_| Error::from_reason("Failed to lock WebView protocol state"))?;
        // An empty assignment (a plain `register_https_intercept(id, vec![])`, whose
        // `record_https_intercept` call already returned early) must not install the
        // synthetic `https` handler at all — mirror `on_controller_attached`, which
        // only reserves the installation for a non-empty protocol set. Otherwise a
        // cleared assignment leaves a leaked, permanently installed scheme handler.
        if state
            .https_intercepts
            .get(&webview_id)
            .is_none_or(|protocols| protocols.is_empty())
        {
            return Ok(());
        }
        let native_tag = state.attached_webviews.get(&webview_id).cloned();
        native_tag.filter(|native_tag| {
            reserve_installation(&mut state, native_tag, HTTPS_INTERCEPT_SCHEME)
        })
    };
    if let Some(native_tag) = install_target {
        install_https_and_record(&webview_id, &native_tag)?;
    }
    Ok(())
}

/// Flushes queued handlers for a controller whose ArkTS Web component has attached.
///
/// This is called from the scoped named N-API `controller-attached` event. It must complete before
/// ArkTS starts the initial load so a custom-scheme document and every first-page subresource are
/// handled by native Rust code.
pub(crate) fn on_controller_attached(webview_id: &str, native_tag: &str) -> Result<()> {
    validate_webview_id(webview_id)?;
    validate_webview_id(native_tag)?;
    let declarations = {
        let mut state = PROTOCOL_STATE
            .lock()
            .map_err(|_| Error::from_reason("Failed to lock WebView protocol state"))?;
        if !state.engine_initialized {
            return Err(Error::from_reason(
                "WebView custom protocol handler cannot attach before Web engine initialization",
            ));
        }
        let previous_tag = state
            .attached_webviews
            .insert(webview_id.to_owned(), native_tag.to_owned());
        if let Some(previous_tag) = previous_tag.filter(|previous| previous != native_tag) {
            state.installing_schemes.remove(&previous_tag);
            state.installed_schemes.remove(&previous_tag);
        }
        let declared = state
            .declarations
            .get(webview_id)
            .map(|declarations| declarations.values().cloned().collect::<Vec<_>>())
            .unwrap_or_default();
        let install_https = state
            .https_intercepts
            .get(webview_id)
            .is_some_and(|protocols| !protocols.is_empty())
            && reserve_installation(&mut state, native_tag, HTTPS_INTERCEPT_SCHEME);
        (
            declared
                .into_iter()
                .filter(|declaration| {
                    reserve_installation(&mut state, native_tag, &declaration.scheme)
                })
                .collect::<Vec<_>>(),
            install_https,
        )
    };

    let (declarations, install_https) = declarations;
    for declaration in declarations {
        install_and_record(webview_id, native_tag, declaration)?;
    }
    if install_https {
        install_https_and_record(webview_id, native_tag)?;
    }
    Ok(())
}

/// Marks a controller detached while retaining declarations for a future controller with the same
/// WebView ID and matching native tag.
pub(crate) fn on_controller_removed(webview_id: &str, native_tag: &str) -> Result<()> {
    let mut state = PROTOCOL_STATE
        .lock()
        .map_err(|_| Error::from_reason("Failed to lock WebView protocol state"))?;
    if state.attached_webviews.get(webview_id).map(String::as_str) != Some(native_tag) {
        return Ok(());
    }
    state.attached_webviews.remove(webview_id);
    state.installing_schemes.remove(native_tag);
    state.installed_schemes.remove(native_tag);
    Ok(())
}

/// Clears controller-generation state at component/session teardown while retaining declarations
/// and the process-global engine/scheme state for a later appearance.
pub(crate) fn clear_attached() -> Result<()> {
    let mut state = PROTOCOL_STATE
        .lock()
        .map_err(|_| Error::from_reason("Failed to clear WebView protocol controller state"))?;
    state.attached_webviews.clear();
    state.installing_schemes.clear();
    state.installed_schemes.clear();
    Ok(())
}

/// Drops the per-WebView protocol handler declarations and https-scheme assignments for
/// `webview_id`, if any.
///
/// Create-failure rollback path (see `callbacks::remove`): a failed create
/// attached no controller, so no handler was installed — only the queued
/// declarations need removing. The PROCESS-GLOBAL scheme set
/// (`WebviewProtocol::register`) is intentionally untouched: it is shared
/// across webviews, idempotent to re-declare, and bounded by the app's scheme
/// list rather than by create attempts. Returns how many custom schemes were
/// dropped (https assignments are tracked and dropped as one set).
pub fn remove_declarations(webview_id: &str) -> Result<usize> {
    let mut state = PROTOCOL_STATE
        .lock()
        .map_err(|_| Error::from_reason("Failed to lock WebView protocol state"))?;
    // Drop the https assignment before releasing the lock; the value only feeds the count.
    state.https_intercepts.remove(webview_id);
    let dropped = state
        .declarations
        .remove(webview_id)
        .map(|schemes| schemes.len())
        .unwrap_or(0);
    Ok(dropped)
}

fn reserve_installation(state: &mut ProtocolState, native_tag: &str, scheme: &str) -> bool {
    if state
        .installed_schemes
        .get(native_tag)
        .is_some_and(|schemes| schemes.contains(scheme))
        || state
            .installing_schemes
            .get(native_tag)
            .is_some_and(|schemes| schemes.contains(scheme))
    {
        return false;
    }
    state
        .installing_schemes
        .entry(native_tag.to_owned())
        .or_default()
        .insert(scheme.to_owned())
}

fn install_and_record(
    webview_id: &str,
    native_tag: &str,
    declaration: ProtocolDeclaration,
) -> Result<()> {
    let scheme = declaration.scheme.clone();
    match install_declaration(native_tag, declaration) {
        Ok(()) => finish_installation(webview_id, native_tag, &scheme, true),
        Err(error) => {
            let _ = finish_installation(webview_id, native_tag, &scheme, false);
            Err(error)
        }
    }
}

fn finish_installation(
    webview_id: &str,
    native_tag: &str,
    scheme: &str,
    installed: bool,
) -> Result<()> {
    let mut state = PROTOCOL_STATE
        .lock()
        .map_err(|_| Error::from_reason("Failed to lock WebView protocol state"))?;
    let remove_installing_entry = state
        .installing_schemes
        .get_mut(native_tag)
        .map(|schemes| {
            schemes.remove(scheme);
            schemes.is_empty()
        })
        .unwrap_or(false);
    if remove_installing_entry {
        state.installing_schemes.remove(native_tag);
    }
    if installed && state.attached_webviews.get(webview_id).map(String::as_str) == Some(native_tag)
    {
        state
            .installed_schemes
            .entry(native_tag.to_owned())
            .or_default()
            .insert(scheme.to_owned());
    }
    Ok(())
}

fn install_declaration(native_tag: &str, declaration: ProtocolDeclaration) -> Result<()> {
    let ProtocolDeclaration { scheme, callback } = declaration;
    let handler = CustomProtocolHandler::new();
    handler.on_request_start(move |request, request_handle| {
        let url = request.url();
        let method = request.method().as_str().to_owned();
        let headers = request.headers();
        let is_main_frame = request.is_main_frame();

        if let Some(body) = request.http_body_stream() {
            let callback = Arc::clone(&callback);
            body.read_to_end(move |body| {
                let responder = responder_for(request_handle);
                let body = match body {
                    Ok(body) => body,
                    Err(_) => {
                        responder.respond(invalid_request_response());
                        return;
                    }
                };
                match build_request(&method, &url, headers.iter(), body) {
                    Ok(native_request) => callback(&url, native_request, is_main_frame, responder),
                    Err(_) => responder.respond(invalid_request_response()),
                }
            });
        } else {
            let responder = responder_for(request_handle);
            match build_request(&method, &url, headers.iter(), Vec::new()) {
                Ok(native_request) => callback(&url, native_request, is_main_frame, responder),
                Err(_) => responder.respond(invalid_request_response()),
            }
        }
        true
    });

    let attached = Web::new(native_tag.to_owned())
        .custom_protocol(scheme, handler)
        .map_err(|error| {
            Error::from_reason(format!("Failed to bind WebView custom protocol: {error}"))
        })?;
    if attached {
        Ok(())
    } else {
        Err(Error::from_reason(
            "ArkWeb rejected the custom protocol handler for this WebView tag",
        ))
    }
}

fn build_request<'a>(
    method: &str,
    url: &str,
    headers: impl Iterator<Item = (&'a String, &'a String)>,
    body: Vec<u8>,
) -> std::result::Result<WebviewProtocolRequest, http::Error> {
    let mut builder = Request::builder().method(method).uri(url);
    for (key, value) in headers {
        if let (Ok(name), Ok(value)) = (
            HeaderName::from_bytes(key.as_bytes()),
            HeaderValue::from_bytes(value.as_bytes()),
        ) {
            builder = builder.header(name, value);
        }
    }
    builder.body(body)
}

fn invalid_request_response() -> WebviewProtocolResponse {
    let mut response = Response::new(Cow::Borrowed(&b"Invalid custom-scheme request"[..]));
    *response.status_mut() = http::StatusCode::BAD_REQUEST;
    response
}

fn responder_for(request_handle: ohos_web_binding::ResourceHandle) -> WebviewProtocolResponder {
    WebviewProtocolResponder {
        responder: Box::new(move |response| {
            let (parts, body) = response.into_parts();
            let response = ArkWebResponse::new();
            let mut content_type: Option<String> = None;
            for (name, value) in &parts.headers {
                let value = value.to_str().unwrap_or_default();
                if name == http::header::CONTENT_TYPE {
                    content_type = Some(value.to_owned());
                }
                response.set_header(name.as_str(), value, true);
            }
            response.set_status(parts.status.as_u16() as _);
            // ArkWeb classifies a native protocol response by its explicit MIME
            // type, not by sniffing the content-type header alone. The removed
            // ArkTS `WebResourceResponse` path always set it; mirror that so
            // HTML/JS/CSS/WASM from custom-scheme handlers keep the same engine
            // treatment (richerfu review round 2). Split off any parameters so
            // `text/html; charset=utf-8` reports the bare MIME type and passes
            // the charset through the dedicated ArkWeb field instead.
            if let Some(content_type) = content_type {
                let mut parts = content_type.split(';');
                let mime = parts.next().unwrap_or_default().trim();
                if !mime.is_empty() {
                    response.set_mime_type(mime);
                }
                for param in parts {
                    let Some((name, value)) = param.split_once('=') else {
                        continue;
                    };
                    if !name.trim().eq_ignore_ascii_case("charset") {
                        continue;
                    }
                    let charset = value.trim().trim_matches('"');
                    if !charset.is_empty() {
                        response.set_charset(charset);
                    }
                }
            }
            request_handle.receive_response(response);
            request_handle.receive_data(body.as_ref());
            request_handle.finish();
        }),
    }
}

fn install_https_and_record(webview_id: &str, native_tag: &str) -> Result<()> {
    match install_https_declaration(native_tag, webview_id.to_owned()) {
        Ok(()) => finish_installation(webview_id, native_tag, HTTPS_INTERCEPT_SCHEME, true),
        Err(error) => {
            let _ = finish_installation(webview_id, native_tag, HTTPS_INTERCEPT_SCHEME, false);
            Err(error)
        }
    }
}

fn install_https_declaration(native_tag: &str, webview_id: String) -> Result<()> {
    let handler = CustomProtocolHandler::new();
    let native_tag_owned = native_tag.to_owned();
    handler.on_request_start(move |request, request_handle| {
        let url = request.url();
        let Some(protocol) = https_protocol_for_url(&url) else {
            return false;
        };
        let assigned = match PROTOCOL_STATE.lock() {
            Ok(state) => state
                .https_intercepts
                .get(&webview_id)
                .is_some_and(|protocols| {
                    protocols
                        .iter()
                        .any(|assigned| assigned.eq_ignore_ascii_case(protocol))
                }),
            Err(_) => false,
        };
        if !assigned {
            return false;
        }
        let method = request.method();
        let (header_names, header_values) = request_header_arrays(request.headers());
        let decision = match callbacks::https_intercept_decision(WebviewHttpsInterceptRequest {
            id: webview_id.clone(),
            native_tag: native_tag_owned.clone(),
            url,
            method: (!method.is_empty()).then_some(method),
            header_names,
            header_values,
        }) {
            Ok(decision) if decision.handled => decision,
            _ => return false,
        };
        responder_for(request_handle).respond(https_intercept_response(decision));
        true
    });

    let attached = Web::new(native_tag.to_owned())
        .custom_protocol(HTTPS_INTERCEPT_SCHEME, handler)
        .map_err(|error| {
            Error::from_reason(format!(
                "Failed to bind WebView https scheme handler: {error}"
            ))
        })?;
    if attached {
        Ok(())
    } else {
        Err(Error::from_reason(
            "ArkWeb rejected the https scheme handler for this WebView tag",
        ))
    }
}

/// Splits captured request headers into the parallel-array wire form. Entries are sorted by
/// case-insensitive name so callbacks see a deterministic order. An empty set stays `(None,
/// None)` so the payload matches a request without headers.
fn request_header_arrays(
    headers: std::collections::HashMap<String, String>,
) -> (Option<Vec<String>>, Option<Vec<String>>) {
    if headers.is_empty() {
        return (None, None);
    }
    let mut entries: Vec<(String, String)> = headers.into_iter().collect();
    entries.sort_by_key(|(name, _)| name.to_ascii_lowercase());
    let (names, values) = entries.into_iter().unzip();
    (Some(names), Some(values))
}

/// Returns the `<protocol>` label of `https://<protocol>.localhost[:port]/...`, if any.
fn https_protocol_for_url(url: &str) -> Option<&str> {
    let rest = url.strip_prefix("https://")?;
    let authority_end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let authority = &rest[..authority_end];
    // Userinfo is not expected for these URLs, but the host is always the last '@' segment.
    let host_port = authority.rsplit('@').next().unwrap_or(authority);
    // An IPv6 literal never ends in `.localhost`; splitting on ':' would corrupt it.
    if host_port.starts_with('[') {
        return None;
    }
    let host = host_port.split(':').next().unwrap_or(host_port);
    host.strip_suffix(".localhost")
        .filter(|protocol| !protocol.is_empty())
}

fn https_intercept_response(response: WebviewHttpsInterceptResponse) -> WebviewProtocolResponse {
    let status = if response.status == 0 {
        http::StatusCode::OK
    } else {
        http::StatusCode::from_u16(response.status).unwrap_or(http::StatusCode::OK)
    };
    let mime_type = if response.mime_type.is_empty() {
        "application/octet-stream"
    } else {
        response.mime_type.as_str()
    };
    let mut builder = Response::builder().status(status);
    let mut explicit_content_type = None;
    match (
        response.header_names.as_deref(),
        response.header_values.as_deref(),
    ) {
        (Some(names), Some(values)) => {
            if names.len() != values.len() {
                log::warn!(
                    "[https-intercept] applying only the shortest response header array ({} names, {} values)",
                    names.len(),
                    values.len()
                );
            }
            for (name, value) in names.iter().zip(values) {
                let (Ok(name), Ok(value)) = (
                    HeaderName::from_bytes(name.as_bytes()),
                    HeaderValue::from_bytes(value.as_bytes()),
                ) else {
                    log::warn!("[https-intercept] skipping invalid response header");
                    continue;
                };
                if name == http::header::CONTENT_TYPE {
                    explicit_content_type = Some(value);
                } else {
                    builder = builder.header(name, value);
                }
            }
        }
        (Some(_), None) | (None, Some(_)) => {
            log::warn!(
                "[https-intercept] ignoring response headers without a matching name/value array"
            );
        }
        (None, None) => {}
    }
    // An explicit Content-Type wins over `mime_type`, which remains the shorthand channel.
    if let Some(value) = explicit_content_type {
        builder = builder.header(http::header::CONTENT_TYPE, value);
    } else if let Ok(value) = HeaderValue::from_str(mime_type) {
        builder = builder.header(http::header::CONTENT_TYPE, value);
    }
    builder.body(Cow::Owned(response.body)).unwrap_or_else(|_| {
        let mut fallback = Response::new(Cow::Borrowed(&b"Invalid https intercept response"[..]));
        *fallback.status_mut() = http::StatusCode::INTERNAL_SERVER_ERROR;
        fallback
    })
}

fn normalize_https_protocol(protocol: &str) -> Result<String> {
    if protocol.is_empty() {
        return Err(Error::from_reason(
            "WebView https intercept protocol must not be empty",
        ));
    }
    if !protocol
        .bytes()
        .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'))
    {
        return Err(Error::from_reason(
            "WebView https intercept protocol must contain only ASCII letters, digits, '-' or '_'",
        ));
    }
    Ok(protocol.to_ascii_lowercase())
}

fn validate_scheme(scheme: &str) -> Result<()> {
    let mut bytes = scheme.bytes();
    let Some(first) = bytes.next() else {
        return Err(Error::from_reason("WebView scheme must not be empty"));
    };
    if !first.is_ascii_alphabetic()
        || !bytes.all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'+' | b'-' | b'.'))
    {
        return Err(Error::from_reason(
            "WebView scheme must start with a letter and contain only ASCII letters, digits, '+', '-' or '.'",
        ));
    }
    Ok(())
}

fn validate_webview_id(webview_id: &str) -> Result<()> {
    if webview_id.trim().is_empty() {
        return Err(Error::from_reason(
            "WebView custom protocol id must not be empty",
        ));
    }
    if webview_id.contains('\0') {
        return Err(Error::from_reason(
            "WebView custom protocol id must not contain a NUL byte",
        ));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{
        bind_https_intercept, ensure_schemes_registered, https_intercept_response,
        https_protocol_for_url, normalize_https_protocol, request_header_arrays,
        reserve_installation, scheme_registration_needed, validate_scheme, validate_webview_id,
        ProtocolState, PROTOCOL_STATE,
    };
    use crate::WebviewHttpsInterceptResponse;

    #[test]
    fn request_headers_capture_as_sorted_parallel_arrays() {
        let mut headers = std::collections::HashMap::new();
        headers.insert("X-B".to_owned(), "2".to_owned());
        headers.insert("accept".to_owned(), "*/*".to_owned());
        let (names, values) = request_header_arrays(headers);
        assert_eq!(names, Some(vec!["accept".to_owned(), "X-B".to_owned()]));
        assert_eq!(values, Some(vec!["*/*".to_owned(), "2".to_owned()]));
        assert_eq!(
            request_header_arrays(std::collections::HashMap::new()),
            (None, None)
        );
    }

    #[test]
    fn https_intercept_response_writes_captured_headers_and_content_type() {
        let converted = https_intercept_response(WebviewHttpsInterceptResponse {
            handled: true,
            status: 201,
            mime_type: "text/plain".to_owned(),
            body: b"ok".to_vec(),
            header_names: Some(vec!["X-Test".to_owned(), "Cache-Control".to_owned()]),
            header_values: Some(vec!["1".to_owned(), "no-store".to_owned()]),
        });
        assert_eq!(converted.status(), http::StatusCode::CREATED);
        assert_eq!(converted.headers()["x-test"], "1");
        assert_eq!(converted.headers()["cache-control"], "no-store");
        assert_eq!(
            converted.headers()[http::header::CONTENT_TYPE],
            "text/plain"
        );
        assert_eq!(&converted.body()[..], b"ok");
    }

    #[test]
    fn https_intercept_response_explicit_content_type_wins_and_invalid_headers_are_skipped() {
        let converted = https_intercept_response(WebviewHttpsInterceptResponse {
            handled: true,
            status: 200,
            mime_type: "text/html".to_owned(),
            body: Vec::new(),
            header_names: Some(vec![
                "Content-Type".to_owned(),
                "bad header".to_owned(),
                "X-Ok".to_owned(),
            ]),
            header_values: Some(vec![
                "application/json".to_owned(),
                "x".to_owned(),
                "1".to_owned(),
            ]),
        });
        assert_eq!(
            converted
                .headers()
                .get_all(http::header::CONTENT_TYPE)
                .iter()
                .count(),
            1
        );
        assert_eq!(
            converted.headers()[http::header::CONTENT_TYPE],
            "application/json"
        );
        assert_eq!(converted.headers()["x-ok"], "1");
        assert_eq!(converted.headers().len(), 2);
    }

    #[test]
    fn https_intercept_matches_localhost_subdomain_urls_only() {
        assert_eq!(
            https_protocol_for_url("https://asset.localhost/main.js"),
            Some("asset")
        );
        assert_eq!(
            https_protocol_for_url("https://asset.localhost:8443/main.js?x=1"),
            Some("asset")
        );
        assert_eq!(
            https_protocol_for_url("https://asset.localhost"),
            Some("asset")
        );
        assert_eq!(https_protocol_for_url("https://example.com/"), None);
        assert_eq!(https_protocol_for_url("https://localhost/"), None);
        assert_eq!(https_protocol_for_url("http://asset.localhost/"), None);
        assert_eq!(https_protocol_for_url("https://[::1]:8443/"), None);
        assert_eq!(https_protocol_for_url("not a url"), None);
    }

    #[test]
    fn https_intercept_protocol_names_normalize_and_validate() {
        assert_eq!(normalize_https_protocol("Asset").unwrap(), "asset");
        assert_eq!(normalize_https_protocol("asset-v1").unwrap(), "asset-v1");
        assert_eq!(normalize_https_protocol("asset_v1").unwrap(), "asset_v1");
        assert!(normalize_https_protocol("").is_err());
        assert!(normalize_https_protocol("asset.v1").is_err());
        assert!(normalize_https_protocol("asset/v1").is_err());
    }

    #[test]
    fn empty_https_assignment_never_installs_a_scheme_handler() {
        const WEBVIEW: &str = "empty-assignment-webview";
        const TAG: &str = "empty-assignment-native-tag";
        {
            let mut state = PROTOCOL_STATE.lock().unwrap();
            state
                .attached_webviews
                .insert(WEBVIEW.to_owned(), TAG.to_owned());
        }
        // A plain register with no protocols is a no-op: it must not reserve or
        // install the synthetic "https" handler (richerfu review round 2).
        bind_https_intercept(WEBVIEW, Vec::new()).unwrap();
        {
            let mut state = PROTOCOL_STATE.lock().unwrap();
            assert!(!state.https_intercepts.contains_key(WEBVIEW));
            assert!(!state.installing_schemes.contains_key(TAG));
            assert!(!state.installed_schemes.contains_key(TAG));
            state.attached_webviews.remove(WEBVIEW);
            state.installing_schemes.remove(TAG);
            state.installed_schemes.remove(TAG);
        }
    }

    #[test]
    fn protocol_declarations_validate_scheme_and_webview_tag_before_arkweb() {
        assert!(validate_scheme("asset+v1").is_ok());
        assert!(validate_scheme("1asset").is_err());
        assert!(validate_webview_id("article-view").is_ok());
        assert!(validate_webview_id(" ").is_err());
        assert!(validate_webview_id("article\0view").is_err());
    }

    #[test]
    fn per_controller_installation_is_reserved_only_once() {
        let mut state = ProtocolState::default();
        assert!(reserve_installation(&mut state, "native-tag-a", "asset"));
        assert!(!reserve_installation(&mut state, "native-tag-a", "asset"));
        assert!(reserve_installation(&mut state, "native-tag-b", "asset"));

        state.installing_schemes.clear();
        state
            .installed_schemes
            .entry("native-tag-a".to_owned())
            .or_default()
            .insert("asset".to_owned());
        assert!(!reserve_installation(&mut state, "native-tag-a", "asset"));
    }

    #[test]
    fn identical_scheme_registration_is_idempotent_after_engine_initialization() {
        let mut state = ProtocolState::default();
        state.schemes.insert("asset".to_owned(), 7);
        state.flushed = true;
        state.engine_initialized = true;

        assert!(!scheme_registration_needed(&state, "asset", 7).unwrap());
        assert!(scheme_registration_needed(&state, "asset", 8).is_err());
        assert!(scheme_registration_needed(&state, "late", 7).is_err());
    }

    #[test]
    fn late_module_can_join_only_with_process_registered_schemes() {
        let mut state = ProtocolState::default();
        state.schemes.insert("asset".to_owned(), 7);

        assert!(ensure_schemes_registered(&state, &[("asset".to_owned(), 7)]).is_ok());
        assert!(ensure_schemes_registered(&state, &[("asset".to_owned(), 8)]).is_err());
        assert!(ensure_schemes_registered(&state, &[]).is_err());
    }
}
