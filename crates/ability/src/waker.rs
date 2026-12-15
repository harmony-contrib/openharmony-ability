//! Input and user wakes share one owned FIFO and one main-thread scheduling callback.
//! Each [`OpenHarmonyWaker`] is bound to its [`crate::OpenHarmonyApp`]'s waker slot so
//! multiple native modules never share process-global wake state.

use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc, RwLock,
};

use napi_ohos::{
    threadsafe_function::{ThreadsafeFunction, ThreadsafeFunctionCallMode::NonBlocking},
    Status,
};

use crate::{input::queue::InputQueue, InputEvent};

pub(crate) struct InputWake {
    pub(crate) queue: Arc<InputQueue<InputEvent>>,
    pub(crate) callback: Option<ThreadsafeFunction<(), (), (), Status, false>>,
    pub(crate) scheduled: AtomicBool,
}

fn endpoint_from(slot: &RwLock<Option<Arc<InputWake>>>) -> Option<Arc<InputWake>> {
    match slot.read() {
        Ok(endpoint) => endpoint.clone(),
        Err(error) => {
            crate::warn!("Cannot read native input waker: {error}");
            None
        }
    }
}

fn schedule(endpoint: &InputWake) {
    if endpoint.scheduled.swap(true, Ordering::AcqRel) {
        return;
    }
    let Some(callback) = endpoint.callback.as_ref() else {
        endpoint.scheduled.store(false, Ordering::Release);
        return;
    };
    let status = callback.call((), NonBlocking);
    if status != Status::Ok {
        endpoint.scheduled.store(false, Ordering::Release);
        crate::warn!("Cannot schedule native input queue: {status:?}");
    }
}

pub(crate) fn clear_scheduled(
    slot: &RwLock<Option<Arc<InputWake>>>,
    queue: &Arc<InputQueue<InputEvent>>,
) {
    if let Some(endpoint) = endpoint_from(slot) {
        if Arc::ptr_eq(&endpoint.queue, queue) {
            endpoint.scheduled.store(false, Ordering::Release);
        }
    }
}

pub(crate) fn schedule_input(
    slot: &RwLock<Option<Arc<InputWake>>>,
    queue: &Arc<InputQueue<InputEvent>>,
) {
    if let Some(endpoint) = endpoint_from(slot) {
        if Arc::ptr_eq(&endpoint.queue, queue) {
            schedule(&endpoint);
        }
    }
}

/// App-scoped wake handle obtained via [`crate::OpenHarmonyApp::create_waker`].
#[derive(Clone)]
pub struct OpenHarmonyWaker {
    slot: Arc<RwLock<Option<Arc<InputWake>>>>,
}

impl OpenHarmonyWaker {
    pub(crate) fn from_slot(slot: Arc<RwLock<Option<Arc<InputWake>>>>) -> Self {
        Self { slot }
    }

    pub fn wake(&self) {
        if let Some(endpoint) = endpoint_from(&self.slot) {
            match endpoint.queue.wake() {
                Ok(()) => schedule(&endpoint),
                Err(error) => crate::warn!("{error}"),
            }
        }
    }
}
