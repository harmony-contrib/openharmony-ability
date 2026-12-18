//! Sound encapsulation for UI-thread-affine (`!Send` / `!Sync`) state.
//!
//! `OpenHarmonyApp` is `Clone + Send + Sync` so worker threads can hold app handles
//! for async bridge calls and geometry reads. UI-thread-only state (`event_loop`,
//! `IME` editors, ArkUI `XComponent` handles, `Gesture` handles, `FunctionRef`, etc.)
//! lives inside [`UiThreadState<T>`], which enforces `ThreadId` affinity at runtime
//! before touching its inner `RefCell` and refuses to drop `!Send` values on foreign
//! threads.

use std::{
    cell::RefCell,
    fmt,
    thread::{self, ThreadId},
};

/// Error returned when accessing [`UiThreadState`] violates thread or borrow rules.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum UiThreadError {
    /// Accessed from a thread other than the UI thread that created the state.
    WrongThread,
    /// Re-entrantly borrowed mutably while another borrow is active on the UI thread.
    AlreadyBorrowed,
}

impl fmt::Display for UiThreadError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::WrongThread => write!(f, "UI-thread state accessed from a non-UI thread"),
            Self::AlreadyBorrowed => {
                write!(f, "UI-thread state is already borrowed on the UI thread")
            }
        }
    }
}

impl std::error::Error for UiThreadError {}

/// Runtime-checked container allowing UI-thread-only `!Send` / `!Sync` state to live
/// inside a `Send + Sync` owner (`OpenHarmonyApp`).
///
/// Every access checks `thread::current().id() == self.thread_id` before touching the
/// inner `RefCell`. On `Drop`, if the last reference drops on a foreign thread, the
/// inner value is forgotten rather than dropped off-thread, preventing UB on `!Send`
/// destructors.
pub(crate) struct UiThreadState<T> {
    thread_id: ThreadId,
    value: RefCell<Option<T>>,
}

// SAFETY: Every access to `self.value` (shared, mutable, and `Drop`) checks
// `thread::current().id() == self.thread_id` before touching the `RefCell` or the
// contained `T`. No foreign thread ever reads, mutates, or drops `T`.
unsafe impl<T> Send for UiThreadState<T> {}
unsafe impl<T> Sync for UiThreadState<T> {}

impl<T> UiThreadState<T> {
    /// Creates UI-thread state bound to the calling thread.
    pub(crate) fn new(value: T) -> Self {
        Self::new_for_thread(thread::current().id(), value)
    }

    /// Creates UI-thread state bound to an explicit `thread_id`.
    pub(crate) fn new_for_thread(thread_id: ThreadId, value: T) -> Self {
        Self {
            thread_id,
            value: RefCell::new(Some(value)),
        }
    }

    /// Returns whether the calling thread is the bound UI thread.
    #[inline]
    pub(crate) fn is_current_thread(&self) -> bool {
        thread::current().id() == self.thread_id
    }

    /// Borrows the inner value immutably on the bound UI thread.
    pub(crate) fn with<R>(&self, f: impl FnOnce(&T) -> R) -> Result<R, UiThreadError> {
        if !self.is_current_thread() {
            return Err(UiThreadError::WrongThread);
        }
        let guard = self
            .value
            .try_borrow()
            .map_err(|_| UiThreadError::AlreadyBorrowed)?;
        Ok(f(guard.as_ref().expect("live UiThreadState")))
    }

    /// Borrows the inner value mutably on the bound UI thread.
    pub(crate) fn with_mut<R>(&self, f: impl FnOnce(&mut T) -> R) -> Result<R, UiThreadError> {
        if !self.is_current_thread() {
            return Err(UiThreadError::WrongThread);
        }
        let mut guard = self
            .value
            .try_borrow_mut()
            .map_err(|_| UiThreadError::AlreadyBorrowed)?;
        Ok(f(guard.as_mut().expect("live UiThreadState")))
    }
}

impl<T: Default> Default for UiThreadState<T> {
    fn default() -> Self {
        Self::new(T::default())
    }
}

impl<T> Drop for UiThreadState<T> {
    fn drop(&mut self) {
        if self.is_current_thread() {
            let _ = self.value.get_mut().take();
        } else if let Some(value) = self.value.get_mut().take() {
            // Never run a `!Send` destructor on a foreign thread.
            std::mem::forget(value);
        }
    }
}

#[cfg(test)]
mod tests {
    use std::{
        rc::Rc,
        sync::{
            atomic::{AtomicBool, Ordering},
            Arc,
        },
    };

    use super::{UiThreadError, UiThreadState};

    #[test]
    fn ui_thread_state_is_send_and_sync_for_non_send_payload() {
        fn assert_send_sync<T: Send + Sync>() {}
        assert_send_sync::<UiThreadState<Rc<i32>>>();
    }

    #[test]
    fn allows_access_on_bound_thread_and_rejects_foreign_thread() {
        let state = Arc::new(UiThreadState::new(Rc::new(41i32)));
        assert_eq!(state.with(|v| **v), Ok(41));
        assert_eq!(
            state.with_mut(|v| {
                *v = Rc::new(42);
                **v
            }),
            Ok(42)
        );

        let worker_state = Arc::clone(&state);
        let handle = std::thread::spawn(move || {
            assert!(!worker_state.is_current_thread());
            assert_eq!(worker_state.with(|v| **v), Err(UiThreadError::WrongThread));
            assert_eq!(
                worker_state.with_mut(|v| **v),
                Err(UiThreadError::WrongThread)
            );
        });
        handle.join().unwrap();
        assert_eq!(state.with(|v| **v), Ok(42));
    }

    #[test]
    fn detects_reentrant_mutable_borrow_without_panicking() {
        let state = UiThreadState::new(10i32);
        let nested = state.with_mut(|_| state.with_mut(|v| *v));
        assert_eq!(nested, Ok(Err(UiThreadError::AlreadyBorrowed)));
    }

    #[test]
    fn foreign_thread_drop_does_not_run_non_send_destructor() {
        struct DropTracker {
            _not_send: Rc<()>,
            dropped: Arc<AtomicBool>,
        }
        impl Drop for DropTracker {
            fn drop(&mut self) {
                self.dropped.store(true, Ordering::SeqCst);
            }
        }

        let dropped_same = Arc::new(AtomicBool::new(false));
        {
            let _same = UiThreadState::new(DropTracker {
                _not_send: Rc::new(()),
                dropped: Arc::clone(&dropped_same),
            });
        }
        assert!(dropped_same.load(Ordering::SeqCst));

        let dropped_foreign = Arc::new(AtomicBool::new(false));
        let state = UiThreadState::new(DropTracker {
            _not_send: Rc::new(()),
            dropped: Arc::clone(&dropped_foreign),
        });
        std::thread::spawn(move || drop(state)).join().unwrap();
        assert!(!dropped_foreign.load(Ordering::SeqCst));
    }
}
