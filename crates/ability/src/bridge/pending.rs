//! Per-session notifications. Only Rust senders live here, including for pending JS promises.

use std::{
    collections::HashMap,
    future::{poll_fn, Future},
    pin::Pin,
    sync::{Arc, Mutex},
    task::Poll,
};

use futures_channel::oneshot;
use napi_ohos::{Error, Result};

#[derive(Default)]
pub(crate) struct SessionWaiters {
    state: Mutex<State>,
}

#[derive(Default)]
struct State {
    closed: bool,
    next: u64,
    entries: HashMap<u64, (Option<i64>, oneshot::Sender<()>)>,
}

pub(crate) struct Subscription {
    owner: Arc<SessionWaiters>,
    key: u64,
    receiver: oneshot::Receiver<()>,
}

impl SessionWaiters {
    /// A window ID waits for activation. None observes only session teardown.
    pub(crate) fn subscribe(self: &Arc<Self>, window: Option<i64>) -> Result<Subscription> {
        let mut state = self.state.lock().unwrap();
        if state.closed {
            return Err(Error::from_reason("Bridge session ended"));
        }
        let (sender, receiver) = oneshot::channel();
        let key = state.next;
        state.next += 1;
        state.entries.insert(key, (window, sender));
        Ok(Subscription {
            owner: self.clone(),
            key,
            receiver,
        })
    }

    pub(crate) fn surface(&self, id: i64, ready: bool) {
        let senders = self
            .state
            .lock()
            .unwrap()
            .entries
            .extract_if(|_, (window, _)| *window == Some(id))
            .map(|(_, (_, sender))| sender)
            .collect::<Vec<_>>();
        // Waking a task may re-enter the app. Never wake while holding the lock.
        if ready {
            for sender in senders {
                let _ = sender.send(());
            }
        }
    }

    pub(crate) fn close(&self) {
        let mut state = self.state.lock().unwrap();
        state.closed = true;
        let pending = std::mem::take(&mut state.entries);
        drop(state);
        drop(pending);
    }
}

impl Subscription {
    pub(crate) async fn ready(mut self) -> Result<()> {
        (&mut self.receiver)
            .await
            .map_err(|_| Error::from_reason("Window or session ended before surface creation"))
    }

    pub(crate) async fn until_closed<T>(
        mut self,
        mut result: oneshot::Receiver<std::result::Result<T, String>>,
    ) -> Result<T> {
        poll_fn(|cx| {
            if Pin::new(&mut self.receiver).poll(cx).is_ready() {
                return Poll::Ready(Err(Error::from_reason(
                    "Bridge session ended while awaiting Promise",
                )));
            }
            Pin::new(&mut result).poll(cx).map(|value| {
                value
                    .map_err(|_| Error::from_reason("Promise callback was dropped"))?
                    .map_err(Error::from_reason)
            })
        })
        .await
    }
}

impl Drop for Subscription {
    fn drop(&mut self) {
        let entry = self.owner.state.lock().unwrap().entries.remove(&self.key);
        drop(entry);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shutdown_cancels_a_never_resolving_promise() {
        use std::task::{Context, Waker};

        let waiters = Arc::new(SessionWaiters::default());
        let mut cx = Context::from_waker(Waker::noop());
        let (sender, receiver) = oneshot::channel::<std::result::Result<i32, String>>();
        let mut request = std::pin::pin!(waiters.subscribe(None).unwrap().until_closed(receiver));
        assert!(request.as_mut().poll(&mut cx).is_pending());
        waiters.close();
        let Poll::Ready(Err(error)) = request.as_mut().poll(&mut cx) else {
            panic!("an unsettled Promise must not delay teardown");
        };
        assert!(error.reason.contains("session ended"));
        assert!(sender.send(Ok(42)).is_err());
    }

    #[test]
    fn observers_are_independent_and_removed_on_cancellation() {
        let waiters = Arc::new(SessionWaiters::default());
        let mut first = waiters.subscribe(Some(1)).unwrap();
        let mut second = waiters.subscribe(Some(1)).unwrap();
        let mut other = waiters.subscribe(Some(2)).unwrap();
        let mut session = waiters.subscribe(None).unwrap();
        drop(waiters.subscribe(Some(2)).unwrap());
        assert_eq!(waiters.state.lock().unwrap().entries.len(), 4);
        waiters.surface(1, true);
        assert_eq!(first.receiver.try_recv(), Ok(Some(())));
        assert_eq!(second.receiver.try_recv(), Ok(Some(())));
        assert_eq!(other.receiver.try_recv(), Ok(None));
        waiters.surface(2, false);
        assert!(other.receiver.try_recv().is_err());
        assert_eq!(session.receiver.try_recv(), Ok(None));
        waiters.close();
        assert!(session.receiver.try_recv().is_err());
        assert!(waiters.subscribe(None).is_err());
    }
}
