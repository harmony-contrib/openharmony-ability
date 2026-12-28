//! Worker-safe async/sync TSFN bridge transport and main-thread synchronous capability.

use std::{
    cell::Cell,
    marker::PhantomData,
    panic::{catch_unwind, AssertUnwindSafe},
    rc::Rc,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
};

use futures_channel::oneshot;
use napi_ohos::{
    bindgen_prelude::{
        CallbackContext, FnArgs, FromNapiValue, Function, FunctionRef, JsObjectValue, JsValue,
        JsValuesTupleIntoVec, Object, PromiseRaw, ToNapiValue, Unknown,
    },
    sys,
    threadsafe_function::{ThreadsafeCallContext, ThreadsafeFunction, ThreadsafeFunctionCallMode},
    Env, Error, Result, Status, ValueType,
};

use super::{
    contract::{validate_plugin_contract, AsyncBridge, BridgePlugin, MainThreadSyncBridge},
    pending::SessionWaiters,
    wire::{validate_wire_call, BridgeCallOptions, BridgeNapiType},
};

struct WireRequest {
    plugin_id: String,
    action: String,
    request_type_name: String,
    response_type_name: String,
    value: Box<dyn BridgeValueEncoder>,
    timeout_ms: u32,
}

impl WireRequest {
    fn new<Request: BridgeNapiType, Response: BridgeNapiType>(
        plugin_id: &str,
        action: &str,
        request: Request,
        timeout_ms: u32,
    ) -> Result<Self> {
        validate_wire_call(plugin_id, action, Request::TYPE_NAME, Response::TYPE_NAME)?;
        Ok(Self {
            plugin_id: plugin_id.to_owned(),
            action: action.to_owned(),
            request_type_name: Request::TYPE_NAME.to_owned(),
            response_type_name: Response::TYPE_NAME.to_owned(),
            value: Box::new(request),
            timeout_ms,
        })
    }
}

trait BridgeValueEncoder: Send {
    fn encode(self: Box<Self>, env: &Env) -> Result<sys::napi_value>;
}

impl<T: BridgeNapiType> BridgeValueEncoder for T {
    fn encode(self: Box<Self>, env: &Env) -> Result<sys::napi_value> {
        Ok((*self).into_bridge_value(env)?.raw())
    }
}

type AsyncBridgeArgs = FnArgs<(String, String, String, String, sys::napi_value, u32)>;
type SyncBridgeArgs = FnArgs<(String, String, String, String, sys::napi_value)>;
type AsyncBridgeFunction<'env> = Function<'env, AsyncBridgeArgs, Unknown<'env>>;
type SyncBridgeFunction<'env> = Function<'env, SyncBridgeArgs, Unknown<'env>>;
type BridgeInvokeTsfn =
    ThreadsafeFunction<WireRequest, Unknown<'static>, AsyncBridgeArgs, Status, false>;
type SyncFromWorkerTsfn =
    ThreadsafeFunction<WireRequest, Unknown<'static>, SyncBridgeArgs, Status, false>;

fn attach_promise<Response: BridgeNapiType, Retained: 'static>(
    value: Unknown<'static>,
    sender: oneshot::Sender<std::result::Result<Response, String>>,
    retained: Retained,
) {
    let promise = PromiseRaw::<'_, Unknown<'static>>::from_unknown(value);
    match promise {
        Ok(promise) => observe_promise(promise, sender, retained, Response::from_bridge_value),
        Err(error) => {
            let _ = sender.send(Err(error.to_string()));
        }
    }
}

pub(crate) fn observe_promise<T, Response, Retained: 'static>(
    promise: PromiseRaw<'_, T>,
    sender: oneshot::Sender<std::result::Result<Response, String>>,
    retained: Retained,
    decode: impl FnOnce(T) -> Result<Response> + 'static,
) where
    T: FromNapiValue,
    Response: 'static,
{
    let sender = Rc::new(Cell::new(Some(sender)));
    let retained = Rc::new(Cell::new(Some(retained)));
    let setup_result = (|| -> Result<()> {
        if !promise.is_promise()? {
            return Err(Error::from_reason("Expected an ArkTS Promise"));
        }
        let resolve_sender = Rc::clone(&sender);
        let reject_sender = Rc::clone(&sender);
        let resolve_retained = Rc::clone(&retained);
        let reject_retained = Rc::clone(&retained);

        promise
            .then(move |context| {
                let result = decode(context.value).map_err(|error| error.to_string());
                send_once_cell(&resolve_sender, result);
                let _ = resolve_retained.take();
                Ok(())
            })?
            .catch(move |context: CallbackContext<Unknown>| {
                let message = format_js_rejection(&context.env, context.value);
                send_once_cell(&reject_sender, Err(message));
                let _ = reject_retained.take();
                Ok(())
            })?;

        Ok(())
    })();

    if let Err(error) = setup_result {
        let _ = retained.take();
        send_once_cell(
            &sender,
            Err(format!("Failed to observe bridge Promise: {error}")),
        );
    }
}

type PromiseResultSender<T> = Rc<Cell<Option<oneshot::Sender<std::result::Result<T, String>>>>>;

fn send_once_cell<T>(sender: &PromiseResultSender<T>, result: std::result::Result<T, String>) {
    if let Some(sender) = sender.replace(None) {
        let _ = sender.send(result);
    }
}

struct MainThreadTask {
    closed: Arc<AtomicBool>,
    task: Box<dyn FnOnce(&Env) + Send + 'static>,
}

impl MainThreadTask {
    fn execute(self, env: &Env) {
        if self.closed.load(Ordering::Acquire) {
            return;
        }
        if catch_unwind(AssertUnwindSafe(|| (self.task)(env))).is_err() {
            let _ = check_pending_exception(env);
        }
    }
}

type MainThreadTsfn = ThreadsafeFunction<MainThreadTask, (), (), Status, false>;

/// Schedules tasks on the ArkTS/N-API main thread.
#[derive(Clone)]
pub struct MainThreadScheduler {
    dispatch: Arc<MainThreadTsfn>,
    closed: Arc<AtomicBool>,
}

impl MainThreadScheduler {
    pub fn dispatch<F>(&self, task: F) -> Result<()>
    where
        F: FnOnce() + Send + 'static,
    {
        self.dispatch_with_env(move |_| task())
    }

    fn dispatch_with_env<F>(&self, task: F) -> Result<()>
    where
        F: FnOnce(&Env) + Send + 'static,
    {
        if self.closed.load(Ordering::Acquire) {
            return Err(Error::from_reason("Bridge runtime has been closed"));
        }
        let queued = MainThreadTask {
            closed: Arc::clone(&self.closed),
            task: Box::new(task),
        };
        let status = self
            .dispatch
            .call(queued, ThreadsafeFunctionCallMode::NonBlocking);
        (status == Status::Ok).then_some(()).ok_or_else(|| {
            Error::from_reason(format!(
                "Main-thread TSFN dispatch failed with status: {status:?}"
            ))
        })
    }

    pub(crate) async fn run_napi<F, T>(&self, task: F) -> Result<T>
    where
        F: FnOnce(&Env) -> Result<T> + Send + 'static,
        T: Send + 'static,
    {
        let (sender, receiver) = oneshot::channel();
        self.dispatch_with_env(move |env| {
            if sender.is_canceled() {
                return;
            }
            let result = task(env);
            // Some N-API calls leave a JS exception pending on the dispatcher.
            let result = check_pending_exception(env).and(result);
            // Format JS/BusinessError exceptions and drop any JS references on their owning thread.
            let owned = result.map_err(|error| own_napi_error(env, error));
            let _ = sender.send(owned);
        })?;
        receiver
            .await
            .map_err(|_| Error::from_reason("Main-thread task was cancelled or panicked"))?
    }

    pub async fn run<F, T>(&self, task: F) -> Result<T>
    where
        F: FnOnce() -> T + Send + 'static,
        T: Send + 'static,
    {
        let (sender, receiver) = oneshot::channel();
        self.dispatch(move || {
            let _ = sender.send(task());
        })?;
        receiver
            .await
            .map_err(|_| Error::from_reason("Main-thread task was cancelled or panicked"))
    }
}

fn check_pending_exception(env: &Env) -> Result<()> {
    let mut pending = false;
    // SAFETY: The TSFN callback supplies the current thread's live environment.
    napi_ohos::check_status!(unsafe { sys::napi_is_exception_pending(env.raw(), &mut pending) })?;
    if pending {
        let mut raw_exception = std::ptr::null_mut();
        // SAFETY: An exception is pending in `env`; clear and inspect it directly
        // without `Error::from(Unknown)` (which fails on primitive throws and
        // recurses without cycle detection on cyclic `.cause` objects).
        napi_ohos::check_status!(unsafe {
            sys::napi_get_and_clear_last_exception(env.raw(), &mut raw_exception)
        })?;
        // SAFETY: `raw_exception` is a live JS value in `env` just cleared above.
        let value = unsafe { Unknown::from_raw_unchecked(env.raw(), raw_exception) };
        let message = format_js_error_value(env, value, "Pending JavaScript exception");
        return Err(Error::from_reason(message));
    }
    Ok(())
}

fn clear_pending_exception(env: &Env) {
    let mut pending = false;
    // SAFETY: Called on the N-API thread with a live environment.
    let status = unsafe { sys::napi_is_exception_pending(env.raw(), &mut pending) };
    if status == sys::Status::napi_ok && pending {
        let mut ignored = std::ptr::null_mut();
        // SAFETY: Clears a pending exception left by a throwing getter or coercion.
        let _ = unsafe { sys::napi_get_and_clear_last_exception(env.raw(), &mut ignored) };
    }
}

struct JsErrorFields {
    name: Option<String>,
    code: Option<String>,
    message: Option<String>,
    coerced: Option<String>,
}

fn coerce_js_value_to_string(env: &Env, value: Unknown<'_>) -> Option<String> {
    match value
        .coerce_to_string()
        .and_then(|text| text.into_utf8().and_then(|utf8| utf8.into_owned()))
    {
        Ok(text) => Some(text),
        Err(_) => {
            clear_pending_exception(env);
            None
        }
    }
}

fn read_js_error_property(
    env: &Env,
    object: &Object<'_>,
    key: &str,
    allow_numeric: bool,
) -> Option<String> {
    let value = match object.get_named_property::<Unknown<'_>>(key) {
        Ok(value) => value,
        Err(_) => {
            clear_pending_exception(env);
            return None;
        }
    };
    let value_type = match value.get_type() {
        Ok(value_type) => value_type,
        Err(_) => {
            clear_pending_exception(env);
            return None;
        }
    };
    match value_type {
        ValueType::String => coerce_js_value_to_string(env, value),
        ValueType::Number | ValueType::BigInt if allow_numeric => {
            coerce_js_value_to_string(env, value)
        }
        _ => None,
    }
}

fn inspect_js_error(env: &Env, value: Unknown<'_>) -> JsErrorFields {
    let mut fields = JsErrorFields {
        name: None,
        code: None,
        message: None,
        coerced: None,
    };
    match value.get_type() {
        Ok(ValueType::Object) => {
            let object = Object::from_raw(env.raw(), value.raw());
            fields.name = read_js_error_property(env, &object, "name", false);
            fields.code = read_js_error_property(env, &object, "code", true);
            fields.message = read_js_error_property(env, &object, "message", false);
        }
        Ok(_) => {}
        Err(_) => clear_pending_exception(env),
    }
    fields.coerced = coerce_js_value_to_string(env, value);
    fields
}

fn format_js_error_parts(
    name: Option<&str>,
    code: Option<&str>,
    message: Option<&str>,
    coerced: Option<&str>,
    fallback: &str,
) -> String {
    let name = name
        .map(str::trim)
        .filter(|s| !s.is_empty() && *s != "Object");
    let code = code.map(str::trim).filter(|s| !s.is_empty());
    let message = message.map(str::trim).filter(|s| !s.is_empty());
    let coerced = coerced
        .map(str::trim)
        .filter(|s| !s.is_empty() && *s != "[object Object]");

    if let Some(code) = code {
        let prefix = name.unwrap_or("BusinessError");
        if let Some(message) = message {
            return format!("{prefix} {code}: {message}");
        }
        if let Some(coerced) = coerced {
            if coerced.contains(code) {
                return coerced.to_owned();
            }
            return format!("{coerced} (code {code})");
        }
        return format!("{prefix} {code}");
    }

    if let Some(coerced) = coerced {
        return coerced.to_owned();
    }
    if let Some(message) = message {
        return match name {
            Some(name) => format!("{name}: {message}"),
            None => message.to_owned(),
        };
    }
    if let Some(name) = name {
        return name.to_owned();
    }
    fallback.to_owned()
}

fn format_thrown_js_error_parts(
    name: Option<&str>,
    code: Option<&str>,
    message: Option<&str>,
    coerced: Option<&str>,
    original_reason: &str,
) -> Option<String> {
    let trimmed_code = code.map(str::trim).filter(|s| !s.is_empty());
    // `ToNapiValue` for a pure Rust `Error::from_reason` synthesizes a JS Error
    // with `code = "GenericFailure"` and `message = original_reason`. Preserve the
    // original Rust reason verbatim in that case.
    if trimmed_code == Some(Status::GenericFailure.as_ref())
        && message.unwrap_or("") == original_reason
    {
        return None;
    }
    let has_distinct_code = trimmed_code.is_some_and(|c| c != Status::GenericFailure.as_ref());
    let needs_plain_object_fallback =
        original_reason.trim().is_empty() || original_reason.trim() == "[object Object]";
    if !has_distinct_code && !needs_plain_object_fallback {
        return None;
    }
    let effective_code = has_distinct_code.then_some(trimmed_code).flatten();
    let formatted = format_js_error_parts(name, effective_code, message, coerced, original_reason);
    (!formatted.is_empty()).then_some(formatted)
}

fn format_js_error_value(env: &Env, value: Unknown<'_>, fallback: &str) -> String {
    let fields = inspect_js_error(env, value);
    format_js_error_parts(
        fields.name.as_deref(),
        fields.code.as_deref(),
        fields.message.as_deref(),
        fields.coerced.as_deref(),
        fallback,
    )
}

fn format_js_rejection(env: &Env, value: Unknown<'_>) -> String {
    format_js_error_value(
        env,
        value,
        "Bridge handler rejected without a string message",
    )
}

fn own_napi_error(env: &Env, error: Error) -> Error {
    let status = error.status;
    let original_reason = error.reason.clone();
    if status != Status::GenericFailure {
        drop(error);
        return Error::new(status, original_reason);
    }
    // Unwrap any JS error reference (`maybe_raw`) on its owning N-API thread so we can
    // preserve OHOS `BusinessError` `.code`/`.message` and release the `napi_ref` here.
    // SAFETY: `env` is the current N-API/UI thread's live environment.
    let raw = unsafe { <Error as ToNapiValue>::to_napi_value(env.raw(), error) };
    let reason = match raw {
        Ok(raw) => {
            // SAFETY: `raw` is a live JS value in `env` returned by `to_napi_value`.
            let value = unsafe { Unknown::from_raw_unchecked(env.raw(), raw) };
            let fields = inspect_js_error(env, value);
            format_thrown_js_error_parts(
                fields.name.as_deref(),
                fields.code.as_deref(),
                fields.message.as_deref(),
                fields.coerced.as_deref(),
                &original_reason,
            )
            .unwrap_or(original_reason)
        }
        Err(_) => {
            clear_pending_exception(env);
            original_reason
        }
    };
    Error::new(status, reason)
}

pub(crate) enum ContextTarget {
    Ability,
    Stage,
    Window(i64),
    Ui(i64),
}

type Resolver<A> = FunctionRef<A, Option<Object<'static>>>;

fn optional_resolver<A: JsValuesTupleIntoVec>(
    bindings: &Object<'_>,
    key: &str,
) -> Result<Option<Resolver<A>>> {
    bindings
        .get::<Function<'_, A, Option<Object<'static>>>>(key)?
        .map(|resolve| resolve.create_ref())
        .transpose()
}

fn resolve<'env, A: JsValuesTupleIntoVec>(
    env: &'env Env,
    resolver: &Option<Resolver<A>>,
    args: A,
    name: &str,
) -> Result<Object<'env>> {
    let function = resolver.as_ref().ok_or_else(|| {
        Error::from_reason(format!(
            "{name} access requires a newer @ohos-rs/ability HAR"
        ))
    })?;
    function
        .borrow_back(env)?
        .call(args)?
        .ok_or_else(|| Error::from_reason(format!("No active {name}")))
}

type SyncBridgeFunctionRef = FunctionRef<SyncBridgeArgs, Unknown<'static>>;

/// UI-thread-owned references to the ArkTS session bindings.
///
/// Stored exclusively inside `UiThreadState` on `OpenHarmonyApp` so it is never dereferenced
/// or dropped off the N-API main thread.
pub(crate) struct MainThreadBridgeEndpoint {
    owner_env: usize,
    invoke_sync: SyncBridgeFunctionRef,
    get_ui_context: Option<Resolver<i64>>,
    get_window: Option<Resolver<i64>>,
    get_ability_context: Option<Resolver<()>>,
    get_window_stage: Option<Resolver<()>>,
}

impl MainThreadBridgeEndpoint {
    /// Release references only in the originating UI-thread environment.
    /// A stale environment cannot safely call `napi_delete_reference`.
    pub(crate) fn dispose(self, env: Option<&Env>) {
        if env.is_none_or(|e| e.raw() as usize != self.owner_env) {
            std::mem::forget(self);
        }
    }

    pub(crate) fn resolve<'env>(
        &self,
        env: &'env Env,
        target: ContextTarget,
    ) -> Result<Object<'env>> {
        if env.raw() as usize != self.owner_env {
            return Err(Error::from_reason(
                "Context belongs to another N-API environment",
            ));
        }
        match target {
            ContextTarget::Ability => {
                resolve(env, &self.get_ability_context, (), "UIAbilityContext")
            }
            ContextTarget::Stage => resolve(env, &self.get_window_stage, (), "WindowStage"),
            ContextTarget::Window(id) => {
                resolve(env, &self.get_window, id, &format!("Window for ID {id}"))
            }
            ContextTarget::Ui(id) => resolve(
                env,
                &self.get_ui_context,
                id,
                &format!("UIContext for window {id}"),
            ),
        }
    }
}

/// Main-thread and `Env`-scoped capability to invoke a synchronous ArkTS plugin.
///
/// The `Rc` marker makes this type `!Send` and `!Sync`; it cannot be captured by a worker or put
/// in a static. Its lifetime is tied to the N-API callback that supplied `Env`.
pub struct BridgeMainThread<'env> {
    env: &'env Env,
    endpoint: &'env MainThreadBridgeEndpoint,
    _not_send_or_sync: PhantomData<Rc<()>>,
}

impl<'env> BridgeMainThread<'env> {
    pub(crate) fn new(env: &'env Env, endpoint: &'env MainThreadBridgeEndpoint) -> Self {
        Self {
            env,
            endpoint,
            _not_send_or_sync: PhantomData,
        }
    }

    /// Calls a synchronous, main-thread-only ArkTS plugin with named N-API request and response
    /// values.
    pub fn call_sync<P, Request, Response>(
        &self,
        action: impl AsRef<str>,
        request: Request,
    ) -> Result<Response>
    where
        P: BridgePlugin<Mode = MainThreadSyncBridge>,
        Request: BridgeNapiType,
        Response: BridgeNapiType,
    {
        validate_plugin_contract::<P>()?;
        let action = action.as_ref();
        validate_wire_call(P::ID, action, Request::TYPE_NAME, Response::TYPE_NAME)?;
        if self.env.raw() as usize != self.endpoint.owner_env {
            return Err(Error::from_reason(
                "Synchronous bridge plugins may only run from the active ArkTS N-API environment",
            ));
        }

        let request = request.into_bridge_value(self.env)?.raw();
        let invoke = self.endpoint.invoke_sync.borrow_back(self.env)?;
        let response = invoke.call(FnArgs {
            data: (
                P::ID.to_owned(),
                action.to_owned(),
                Request::TYPE_NAME.to_owned(),
                Response::TYPE_NAME.to_owned(),
                request,
            ),
        })?;
        Response::from_bridge_value(response)
    }
}

/// Per-module worker-safe runtime owned by one NativeAbility bridge session.
#[derive(Clone)]
pub struct BridgeRuntime {
    invoke: Arc<BridgeInvokeTsfn>,
    invoke_sync_from_worker: Arc<SyncFromWorkerTsfn>,
    main_thread: MainThreadScheduler,
    main_thread_id: std::thread::ThreadId,
    closed: Arc<AtomicBool>,
    session_generation: u64,
    pub(crate) waiters: Arc<SessionWaiters>,
}

pub(crate) struct BridgeBindings {
    pub(crate) runtime: BridgeRuntime,
    pub(crate) main_thread_endpoint: MainThreadBridgeEndpoint,
    #[cfg(feature = "window")]
    pub(crate) create_sub_window_tsfn: Option<crate::window::CreateSubWindowTsfn>,
    #[cfg(feature = "window")]
    pub(crate) window_id_base: Option<i64>,
}

/// Builds and installs one module's Ability-session transport before any component render is
/// required. Kept public only for code generated by `#[ability]` in downstream crates.
#[doc(hidden)]
pub fn attach_bridge_session(
    env: &Env,
    bindings: &Object<'_>,
    owner: &str,
    app: &crate::OpenHarmonyApp,
) -> Result<()> {
    let bindings = BridgeRuntime::from_bindings(env, bindings)?;
    app.begin_bridge_session(
        owner,
        bindings.runtime,
        bindings.main_thread_endpoint,
        #[cfg(feature = "window")]
        bindings.create_sub_window_tsfn,
        #[cfg(feature = "window")]
        bindings.window_id_base,
    )
}

impl BridgeRuntime {
    /// Returns whether this runtime's Ability session has been closed.
    pub fn is_closed(&self) -> bool {
        self.closed.load(Ordering::Acquire)
    }

    /// Returns the monotonic generation assigned when this runtime claimed its Ability session.
    pub fn session_generation(&self) -> u64 {
        self.session_generation
    }

    pub(crate) fn set_session_generation(&mut self, generation: u64) {
        self.session_generation = generation;
    }

    pub(crate) fn mark_closed(&self) {
        self.closed.store(true, Ordering::Release);
    }

    fn ensure_open(&self) -> Result<()> {
        if self.is_closed() {
            return Err(Error::from_reason(
                "Bridge runtime has been closed. Re-obtain it during the next active NativeAbility session.",
            ));
        }
        Ok(())
    }

    /// Returns whether the calling thread is this session's ArkTS/N-API main thread.
    pub fn is_main_thread(&self) -> bool {
        std::thread::current().id() == self.main_thread_id
    }

    pub(crate) fn from_bindings(env: &Env, bindings: &Object<'_>) -> Result<BridgeBindings> {
        let invoke: AsyncBridgeFunction<'_> = bindings.get_named_property("bridgeInvoke")?;
        let invoke_sync: SyncBridgeFunction<'_> =
            bindings.get_named_property("bridgeInvokeSync")?;
        let dispatch: Function<'_, (), ()> = bindings.get_named_property("bridgeDispatch")?;

        let invoke_sync_ref = invoke_sync.create_ref()?;

        let invoke = invoke
            .build_threadsafe_function::<WireRequest>()
            .callee_handled::<false>()
            .build_callback(|context: ThreadsafeCallContext<WireRequest>| {
                let r = context.value;
                let value = r.value.encode(&context.env)?;
                Ok(FnArgs {
                    data: (
                        r.plugin_id,
                        r.action,
                        r.request_type_name,
                        r.response_type_name,
                        value,
                        r.timeout_ms,
                    ),
                })
            })?;

        let invoke_sync_from_worker = invoke_sync
            .build_threadsafe_function::<WireRequest>()
            .callee_handled::<false>()
            .build_callback(|context: ThreadsafeCallContext<WireRequest>| {
                let r = context.value;
                let value = r.value.encode(&context.env)?;
                Ok(FnArgs {
                    data: (
                        r.plugin_id,
                        r.action,
                        r.request_type_name,
                        r.response_type_name,
                        value,
                    ),
                })
            })?;

        let dispatch = dispatch
            .build_threadsafe_function::<MainThreadTask>()
            .callee_handled::<false>()
            .build_callback(|context: ThreadsafeCallContext<MainThreadTask>| {
                context.value.execute(&context.env);
                Ok(())
            })?;

        #[cfg(feature = "window")]
        let create_sub_window_tsfn = crate::window::parse_create_sub_window_tsfn(bindings)?;
        #[cfg(feature = "window")]
        let window_id_base = crate::window::parse_window_id_base(bindings)?;

        let closed = Arc::new(AtomicBool::new(false));
        Ok(BridgeBindings {
            runtime: Self {
                invoke: Arc::new(invoke),
                invoke_sync_from_worker: Arc::new(invoke_sync_from_worker),
                main_thread: MainThreadScheduler {
                    dispatch: Arc::new(dispatch),
                    closed: Arc::clone(&closed),
                },
                main_thread_id: std::thread::current().id(),
                closed,
                session_generation: 0,
                waiters: Arc::default(),
            },
            main_thread_endpoint: MainThreadBridgeEndpoint {
                owner_env: env.raw() as usize,
                invoke_sync: invoke_sync_ref,
                get_ui_context: optional_resolver(bindings, "bridgeGetUIContext")?,
                get_window: optional_resolver(bindings, "bridgeGetWindow")?,
                get_ability_context: optional_resolver(bindings, "bridgeGetAbilityContext")?,
                get_window_stage: optional_resolver(bindings, "bridgeGetWindowStage")?,
            },
            #[cfg(feature = "window")]
            create_sub_window_tsfn,
            #[cfg(feature = "window")]
            window_id_base,
        })
    }

    pub fn main_thread(&self) -> MainThreadScheduler {
        self.main_thread.clone()
    }

    /// Calls an action owned by an asynchronous plugin with named N-API request and response
    /// values. `Request` is materialized only on the ArkTS callback thread; `Response` is decoded
    /// directly to its concrete type there before it is sent back to the Rust worker.
    pub async fn call_async<P, Request, Response>(
        &self,
        action: impl AsRef<str>,
        request: Request,
        options: BridgeCallOptions,
    ) -> Result<Response>
    where
        P: BridgePlugin<Mode = AsyncBridge>,
        Request: BridgeNapiType,
        Response: BridgeNapiType,
    {
        self.call_async_with_retained::<P, Request, Response, ()>(action, request, options, ())
            .await
    }

    /// Calls an asynchronous plugin action while retaining `retained` until the ArkTS Promise
    /// settles (or dispatch fails), even if the returned future is dropped before completion.
    pub async fn call_async_with_retained<P, Request, Response, Retained>(
        &self,
        action: impl AsRef<str>,
        request: Request,
        options: BridgeCallOptions,
        retained: Retained,
    ) -> Result<Response>
    where
        P: BridgePlugin<Mode = AsyncBridge>,
        Request: BridgeNapiType,
        Response: BridgeNapiType,
        Retained: Send + 'static,
    {
        validate_plugin_contract::<P>()?;
        self.ensure_open()?;
        let action = action.as_ref();
        let request =
            WireRequest::new::<Request, Response>(P::ID, action, request, options.timeout_ms())?;
        let (sender, receiver) = oneshot::channel::<std::result::Result<Response, String>>();
        let retained = Arc::new(Mutex::new(Some(retained)));
        let callback_retained = Arc::clone(&retained);

        crate::debug!("[bridge] call_raw: {}/{}", P::ID, action);
        let status = self.invoke.call_with_return_value(
            request,
            ThreadsafeFunctionCallMode::NonBlocking,
            move |result, env| {
                let retained = callback_retained
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .take();
                match result {
                    Ok(value) => attach_promise::<Response, _>(value, sender, retained),
                    Err(error) => {
                        drop(retained);
                        let owned = own_napi_error(&env, error);
                        let _ = sender.send(Err(owned.to_string()));
                    }
                }
                Ok(())
            },
        );
        if status != Status::Ok {
            drop(
                retained
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .take(),
            );
            return Err(Error::from_reason(format!(
                "Bridge TSFN dispatch failed with status: {status:?}"
            )));
        }
        drop(retained);
        receiver
            .await
            .map_err(|_| Error::from_reason("Bridge response channel was cancelled"))?
            .map_err(Error::from_reason)
    }

    /// Invokes a synchronous, main-thread-only ArkTS plugin from a Rust worker via TSFN.
    /// Must not be called from the N-API main thread (would deadlock awaiting its own queue).
    pub async fn call_sync_from_worker<P, Request, Response>(
        &self,
        action: impl AsRef<str>,
        request: Request,
    ) -> Result<Response>
    where
        P: BridgePlugin<Mode = MainThreadSyncBridge>,
        Request: BridgeNapiType,
        Response: BridgeNapiType,
    {
        self.ensure_open()?;
        if self.is_main_thread() {
            return Err(Error::from_reason(
                "call_sync_from_worker must run on a Rust worker; the N-API main thread would \
                 deadlock awaiting its own ThreadsafeFunction queue",
            ));
        }
        validate_plugin_contract::<P>()?;
        let request = WireRequest::new::<Request, Response>(P::ID, action.as_ref(), request, 0)?;
        let (sender, receiver) = oneshot::channel::<std::result::Result<Response, String>>();
        let status = self.invoke_sync_from_worker.call_with_return_value(
            request,
            ThreadsafeFunctionCallMode::NonBlocking,
            move |result, env| {
                let wire_result = match result {
                    Ok(value) => Response::from_bridge_value(value).map_err(|e| e.to_string()),
                    Err(error) => Err(own_napi_error(&env, error).to_string()),
                };
                let _ = sender.send(wire_result);
                Ok(())
            },
        );
        if status != Status::Ok {
            return Err(Error::from_reason(format!(
                "Sync-from-worker TSFN dispatch failed with status: {status:?}"
            )));
        }
        receiver
            .await
            .map_err(|_| Error::from_reason("Bridge sync-from-worker channel was cancelled"))?
            .map_err(Error::from_reason)
    }
}

#[cfg(test)]
mod tests {
    use super::{format_js_error_parts, format_thrown_js_error_parts, WireRequest};

    #[test]
    fn wire_request_payload_is_send() {
        fn assert_send<T: Send>() {}
        assert_send::<WireRequest>();
    }

    #[test]
    fn business_error_formatting_preserves_code_and_message() {
        // Plain OHOS BusinessError object (`{ code: 801, message: "..." }`)
        assert_eq!(
            format_js_error_parts(
                None,
                Some("801"),
                Some("Capability not supported."),
                Some("[object Object]"),
                "fallback",
            ),
            "BusinessError 801: Capability not supported."
        );
        // Subclassed Error / BusinessError with numeric code
        assert_eq!(
            format_js_error_parts(
                Some("BusinessError"),
                Some("401"),
                Some("Parameter error."),
                Some("BusinessError: Parameter error."),
                "fallback",
            ),
            "BusinessError 401: Parameter error."
        );
        // Plain object with code only
        assert_eq!(
            format_js_error_parts(
                None,
                Some("1300002"),
                None,
                Some("[object Object]"),
                "fallback"
            ),
            "BusinessError 1300002"
        );
        // Plain object with message only
        assert_eq!(
            format_js_error_parts(
                None,
                None,
                Some("Custom failure"),
                Some("[object Object]"),
                "fallback",
            ),
            "Custom failure"
        );
        // Standard JS Error without code preserves coerced form
        assert_eq!(
            format_js_error_parts(
                Some("Error"),
                None,
                Some("Boom"),
                Some("Error: Boom"),
                "fallback",
            ),
            "Error: Boom"
        );
        // Plain string rejection / primitive throw
        assert_eq!(
            format_js_error_parts(None, None, None, Some("denied"), "fallback"),
            "denied"
        );
        assert_eq!(
            format_js_error_parts(None, None, None, Some("42"), "Pending JavaScript exception"),
            "42"
        );
        // Uncoercible / empty object uses fallback
        assert_eq!(
            format_js_error_parts(None, None, None, Some("[object Object]"), "fallback"),
            "fallback"
        );
        assert_eq!(
            format_js_error_parts(None, None, None, None, "Pending JavaScript exception"),
            "Pending JavaScript exception"
        );
    }

    #[test]
    fn thrown_error_formatter_keeps_rust_errors_verbatim_and_enriches_business_errors() {
        // Pure Rust Error::from_reason synthesized by ToNapiValue (`code == "GenericFailure"`).
        assert_eq!(
            format_thrown_js_error_parts(
                Some("Error"),
                Some("GenericFailure"),
                Some("No active UIContext"),
                Some("Error: No active UIContext"),
                "No active UIContext",
            ),
            None
        );
        assert_eq!(
            format_thrown_js_error_parts(
                Some("Error"),
                Some("GenericFailure"),
                Some(""),
                Some("Error"),
                "",
            ),
            None
        );
        // Plain JS Error without BusinessError code stays unchanged.
        assert_eq!(
            format_thrown_js_error_parts(
                Some("Error"),
                None,
                Some("Boom"),
                Some("Error: Boom"),
                "Error: Boom",
            ),
            None
        );
        // Plain OHOS BusinessError object thrown across N-API.
        assert_eq!(
            format_thrown_js_error_parts(
                None,
                Some("801"),
                Some("Capability not supported."),
                Some("[object Object]"),
                "[object Object]",
            ),
            Some("BusinessError 801: Capability not supported.".to_owned())
        );
        // Error subclass carrying numeric BusinessError code.
        assert_eq!(
            format_thrown_js_error_parts(
                Some("BusinessError"),
                Some("401"),
                Some("Parameter error."),
                Some("BusinessError: Parameter error."),
                "BusinessError: Parameter error.",
            ),
            Some("BusinessError 401: Parameter error.".to_owned())
        );
        // Plain object with only message thrown across N-API.
        assert_eq!(
            format_thrown_js_error_parts(
                None,
                None,
                Some("Missing permission"),
                Some("[object Object]"),
                "[object Object]",
            ),
            Some("Missing permission".to_owned())
        );
    }
}
