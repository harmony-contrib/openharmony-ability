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
        CallbackContext, FnArgs, Function, FunctionRef, JsObjectValue, JsValue, Object, PromiseRaw,
        Unknown,
    },
    sys,
    threadsafe_function::{ThreadsafeCallContext, ThreadsafeFunction, ThreadsafeFunctionCallMode},
    Env, Error, Result, Status, ValueType,
};

use super::{
    contract::{validate_plugin_contract, AsyncBridge, BridgePlugin, MainThreadSyncBridge},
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
    let sender = Rc::new(Cell::new(Some(sender)));
    let retained = Rc::new(Cell::new(Some(retained)));

    let setup_result = (|| -> Result<()> {
        if value.get_type()? != ValueType::Object {
            send_once_cell(
                &sender,
                Err("Bridge handler did not return a Promise payload".to_owned()),
            );
            let _ = retained.take();
            return Ok(());
        }

        let promise: PromiseRaw<'static, Unknown<'static>> = unsafe { value.cast()? };
        let resolve_sender = Rc::clone(&sender);
        let reject_sender = Rc::clone(&sender);
        let resolve_retained = Rc::clone(&retained);
        let reject_retained = Rc::clone(&retained);

        promise
            .then(move |context| {
                let result =
                    Response::from_bridge_value(context.value).map_err(|error| error.to_string());
                send_once_cell(&resolve_sender, result);
                let _ = resolve_retained.take();
                Ok(())
            })?
            .catch(move |context: CallbackContext<Unknown>| {
                let message = context
                    .value
                    .coerce_to_string()
                    .and_then(|value| value.into_utf8().and_then(|value| value.into_owned()))
                    .unwrap_or_else(|_| {
                        "Bridge handler rejected without a string message".to_owned()
                    });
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
    task: Box<dyn FnOnce() + Send + 'static>,
}

impl MainThreadTask {
    fn execute(self) {
        if !self.closed.load(Ordering::Acquire) {
            let _ = catch_unwind(AssertUnwindSafe(self.task));
        }
    }
}

type MainThreadTsfn = ThreadsafeFunction<MainThreadTask, (), (), Status, false>;

/// Schedules Rust-only state transitions onto the ArkTS/N-API main thread.
#[derive(Clone)]
pub struct MainThreadScheduler {
    dispatch: Option<Arc<MainThreadTsfn>>,
    closed: Arc<AtomicBool>,
}

impl MainThreadScheduler {
    pub fn dispatch<F>(&self, task: F) -> Result<()>
    where
        F: FnOnce() + Send + 'static,
    {
        if self.closed.load(Ordering::Acquire) {
            return Err(Error::from_reason("Bridge runtime has been closed"));
        }
        let dispatch = self
            .dispatch
            .as_ref()
            .ok_or_else(|| Error::from_reason("Main-thread TSFN dispatch is unavailable"))?;
        let queued = MainThreadTask {
            closed: Arc::clone(&self.closed),
            task: Box::new(task),
        };
        let status = dispatch.call(queued, ThreadsafeFunctionCallMode::NonBlocking);
        (status == Status::Ok).then_some(()).ok_or_else(|| {
            Error::from_reason(format!(
                "Main-thread TSFN dispatch failed with status: {status:?}"
            ))
        })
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

type SyncBridgeFunctionRef = FunctionRef<SyncBridgeArgs, Unknown<'static>>;

/// UI-thread-owned reference to the ArkTS synchronous dispatcher.
///
/// Stored exclusively inside `UiThreadState` on `OpenHarmonyApp` so it is never dereferenced
/// or dropped off the N-API main thread.
pub(crate) struct MainThreadBridgeEndpoint {
    owner_env: usize,
    invoke_sync: Option<SyncBridgeFunctionRef>,
}

impl MainThreadBridgeEndpoint {
    #[cfg(test)]
    pub(crate) fn new_for_test() -> Self {
        Self {
            owner_env: 0,
            invoke_sync: None,
        }
    }

    /// Explicitly releases the underlying `napi_ref` while the originating UI-thread `Env`
    /// is active. If called without a matching `Env`, leaks the ref instead of invoking
    /// `napi_delete_reference` against a stale environment.
    pub(crate) fn dispose(mut self, env: Option<&Env>) {
        let Some(invoke_sync) = self.invoke_sync.take() else {
            return;
        };
        if env.is_some_and(|e| e.raw() as usize == self.owner_env) {
            drop(invoke_sync);
        } else {
            std::mem::forget(invoke_sync);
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

        let invoke_ref = self.endpoint.invoke_sync.as_ref().ok_or_else(|| {
            Error::from_reason("Synchronous bridge endpoint has already been disposed")
        })?;
        let request = request.into_bridge_value(self.env)?.raw();
        let invoke = invoke_ref.borrow_back(self.env)?;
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
    invoke: Option<Arc<BridgeInvokeTsfn>>,
    invoke_sync_from_worker: Option<Arc<SyncFromWorkerTsfn>>,
    main_thread: MainThreadScheduler,
    main_thread_id: std::thread::ThreadId,
    closed: Arc<AtomicBool>,
    session_generation: u64,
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
    #[cfg(test)]
    pub(crate) fn new_for_test() -> Self {
        let closed = Arc::new(AtomicBool::new(false));
        Self {
            invoke: None,
            invoke_sync_from_worker: None,
            main_thread: MainThreadScheduler {
                dispatch: None,
                closed: Arc::clone(&closed),
            },
            main_thread_id: std::thread::current().id(),
            closed,
            session_generation: 0,
        }
    }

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

    pub(crate) fn close(&self) {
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
                context.value.execute();
                Ok(())
            })?;

        #[cfg(feature = "window")]
        let create_sub_window_tsfn = crate::window::parse_create_sub_window_tsfn(bindings)?;
        #[cfg(feature = "window")]
        let window_id_base = crate::window::parse_window_id_base(bindings)?;

        let closed = Arc::new(AtomicBool::new(false));
        Ok(BridgeBindings {
            runtime: Self {
                invoke: Some(Arc::new(invoke)),
                invoke_sync_from_worker: Some(Arc::new(invoke_sync_from_worker)),
                main_thread: MainThreadScheduler {
                    dispatch: Some(Arc::new(dispatch)),
                    closed: Arc::clone(&closed),
                },
                main_thread_id: std::thread::current().id(),
                closed,
                session_generation: 0,
            },
            main_thread_endpoint: MainThreadBridgeEndpoint {
                owner_env: env.raw() as usize,
                invoke_sync: Some(invoke_sync_ref),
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
        self.call_raw_with_retained::<Request, Response, Retained>(
            P::ID,
            action.as_ref(),
            request,
            options,
            retained,
        )
        .await
    }

    pub(crate) async fn call_raw_with_retained<Request, Response, Retained>(
        &self,
        plugin_id: &str,
        action: &str,
        request: Request,
        options: BridgeCallOptions,
        retained: Retained,
    ) -> Result<Response>
    where
        Request: BridgeNapiType,
        Response: BridgeNapiType,
        Retained: Send + 'static,
    {
        self.ensure_open()?;
        let request = WireRequest::new::<Request, Response>(
            plugin_id,
            action,
            request,
            options.timeout_ms(),
        )?;
        let invoke = self
            .invoke
            .as_ref()
            .ok_or_else(|| Error::from_reason("Bridge TSFN transport is unavailable"))?;
        let (sender, receiver) = oneshot::channel::<std::result::Result<Response, String>>();
        let retained = Arc::new(Mutex::new(Some(retained)));
        let callback_retained = Arc::clone(&retained);

        crate::debug!("[bridge] call_raw: {}/{}", plugin_id, action);
        let status = invoke.call_with_return_value(
            request,
            ThreadsafeFunctionCallMode::NonBlocking,
            move |result, _env| {
                let retained = callback_retained
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .take();
                match result {
                    Ok(value) => attach_promise::<Response, _>(value, sender, retained),
                    Err(error) => {
                        drop(retained);
                        let _ = sender.send(Err(error.to_string()));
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
        let invoke_sync_from_worker = self
            .invoke_sync_from_worker
            .as_ref()
            .ok_or_else(|| Error::from_reason("Sync-from-worker TSFN transport is unavailable"))?;
        let (sender, receiver) = oneshot::channel::<std::result::Result<Response, String>>();
        let status = invoke_sync_from_worker.call_with_return_value(
            request,
            ThreadsafeFunctionCallMode::NonBlocking,
            move |result, _env| {
                let wire_result = match result {
                    Ok(value) => Response::from_bridge_value(value).map_err(|e| e.to_string()),
                    Err(error) => Err(error.to_string()),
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
    use std::{
        future::Future,
        pin::pin,
        sync::{
            atomic::{AtomicBool, Ordering},
            Arc,
        },
        task::{Context, Poll, RawWaker, RawWakerVTable, Waker},
    };

    use futures_channel::oneshot;

    use super::{
        AsyncBridge, BridgeCallOptions, BridgePlugin, BridgeRuntime, MainThreadTask, WireRequest,
    };

    struct TestAsyncPlugin;
    impl BridgePlugin for TestAsyncPlugin {
        type Mode = AsyncBridge;
        const ID: &'static str = "test.async";
    }

    struct DropFlag(Arc<AtomicBool>);
    impl Drop for DropFlag {
        fn drop(&mut self) {
            self.0.store(true, Ordering::SeqCst);
        }
    }

    fn noop_waker() -> Waker {
        const VTABLE: RawWakerVTable =
            RawWakerVTable::new(|data| RawWaker::new(data, &VTABLE), |_| {}, |_| {}, |_| {});
        unsafe { Waker::from_raw(RawWaker::new(std::ptr::null(), &VTABLE)) }
    }

    #[test]
    fn wire_request_payload_is_send() {
        fn assert_send<T: Send>() {}
        assert_send::<WireRequest>();
    }

    #[test]
    fn queued_main_thread_task_is_skipped_and_dropped_after_runtime_close() {
        let runtime = BridgeRuntime::new_for_test();
        let scheduler = runtime.main_thread();

        let ran_before_close = Arc::new(AtomicBool::new(false));
        let flag = Arc::clone(&ran_before_close);
        MainThreadTask {
            closed: Arc::clone(&runtime.closed),
            task: Box::new(move || {
                flag.store(true, Ordering::SeqCst);
            }),
        }
        .execute();
        assert!(ran_before_close.load(Ordering::SeqCst));

        let ran_after_close = Arc::new(AtomicBool::new(false));
        let flag = Arc::clone(&ran_after_close);
        let (sender, mut receiver) = oneshot::channel::<u32>();
        let queued = MainThreadTask {
            closed: Arc::clone(&runtime.closed),
            task: Box::new(move || {
                flag.store(true, Ordering::SeqCst);
                let _ = sender.send(42);
            }),
        };

        runtime.close();
        queued.execute();

        assert!(!ran_after_close.load(Ordering::SeqCst));
        assert!(matches!(receiver.try_recv(), Err(oneshot::Canceled)));
        assert!(scheduler.dispatch(|| {}).is_err());
    }

    #[test]
    fn call_async_with_retained_drops_retained_when_dispatch_fails() {
        let runtime = BridgeRuntime::new_for_test();
        let waker = noop_waker();
        let mut cx = Context::from_waker(&waker);

        let dropped = Arc::new(AtomicBool::new(false));
        let fut = pin!(
            runtime.call_async_with_retained::<TestAsyncPlugin, String, String, _>(
                "ping",
                "hello".to_owned(),
                BridgeCallOptions::default(),
                DropFlag(Arc::clone(&dropped)),
            )
        );
        assert!(matches!(fut.poll(&mut cx), Poll::Ready(Err(_))));
        assert!(dropped.load(Ordering::SeqCst));

        runtime.close();
        let dropped_closed = Arc::new(AtomicBool::new(false));
        let fut = pin!(
            runtime.call_async_with_retained::<TestAsyncPlugin, String, String, _>(
                "ping",
                "hello".to_owned(),
                BridgeCallOptions::default(),
                DropFlag(Arc::clone(&dropped_closed)),
            )
        );
        assert!(matches!(fut.poll(&mut cx), Poll::Ready(Err(_))));
        assert!(dropped_closed.load(Ordering::SeqCst));
    }
}
