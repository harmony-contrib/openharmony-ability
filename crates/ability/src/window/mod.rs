//! OpenHarmony window operations.
//!
//! Window operations go through the typed bridge facade `WindowClient` in the
//! `plugin-window` crate (e.g. `app.window()?.focus_window(id).await`). Window
//! creation uses [`crate::OpenHarmonyApp::create_os_window`] / [`WindowCreateParams`]
//! for both floating sub-windows (`independent: false`) and independent
//! `NativeWindowAbility` windows (`independent: true`).

use napi_ohos::bindgen_prelude::*;
use napi_ohos::threadsafe_function::{
    ThreadsafeCallContext, ThreadsafeFunction, ThreadsafeFunctionCallMode,
};
use napi_ohos::ValueType;
use std::collections::{HashMap, HashSet};
use std::sync::{Mutex, RwLock};

/// Fixed per-module window ID block size assigned by ArkTS `BridgeHostRegistry`.
pub(crate) const WINDOW_ID_STRIDE: i64 = 1_000_000;
/// Maximum legal ArkTS/OHOS window ID (`i32::MAX`, which also fits cleanly in `u32`).
const MAX_WINDOW_ID: i64 = i32::MAX as i64;

pub(crate) struct CreateSubWindowWire {
    id: i64,
    params: WindowCreateParams,
}

pub(crate) type CreateSubWindowTsfn =
    ThreadsafeFunction<CreateSubWindowWire, (), FnArgs<(Object<'static>,)>, Status, false>;

struct PendingFloat {
    waker: Option<crate::OpenHarmonyWaker>,
    intake_pending: bool,
}

struct WindowIdRange {
    base: i64,
    next_id: i64,
    max_id: i64,
}

impl Default for WindowIdRange {
    fn default() -> Self {
        Self::from_base(0)
    }
}

impl WindowIdRange {
    fn from_base(base: i64) -> Self {
        if !(0..MAX_WINDOW_ID).contains(&base) {
            return Self {
                base,
                next_id: MAX_WINDOW_ID.saturating_add(1),
                max_id: MAX_WINDOW_ID,
            };
        }
        let max_id = base
            .checked_add(WINDOW_ID_STRIDE)
            .map_or(MAX_WINDOW_ID, |end| end.min(MAX_WINDOW_ID));
        Self {
            base,
            next_id: base + 1,
            max_id,
        }
    }

    fn allocate_with_parent(&mut self, parent_window_id: Option<i64>) -> Result<i64> {
        if !(0..MAX_WINDOW_ID).contains(&self.base) {
            return Err(Error::from_reason(format!(
                "Window ID base {} is outside valid range 0..{}",
                self.base, MAX_WINDOW_ID
            )));
        }
        let id = self.next_id;
        if id <= self.base || id > self.max_id || id > MAX_WINDOW_ID {
            return Err(Error::from_reason(format!(
                "Window ID range ({}..={}) exhausted",
                self.base + 1,
                self.max_id
            )));
        }
        if let Some(parent_id) = parent_window_id {
            if parent_id != 0 && !(parent_id > self.base && parent_id < id) {
                return Err(Error::from_reason(format!(
                    "parent_window_id {parent_id} is not an active window in this session"
                )));
            }
        }
        self.next_id = id.saturating_add(1);
        Ok(id)
    }
}

#[derive(Default)]
struct SurfaceWindowState {
    /// Managed window IDs expected to mount a render surface on this app,
    /// mapped to whether they are hosted on main `WindowStage` (`0`).
    live_or_pending: HashMap<i64, bool>,
    /// Managed window IDs hosted on an independent `NativeWindowAbility` stage
    /// (or parented under one) so nested child windows inherit that ancestry.
    independent_ancestry: HashSet<i64>,
}

pub(crate) fn params_expect_surface(
    params: &WindowCreateParams,
    current_module_name: Option<&str>,
) -> bool {
    let Some(target) = params
        .native_module_name
        .as_deref()
        .map(str::trim)
        .filter(|name| !name.is_empty())
    else {
        return false;
    };
    match current_module_name
        .map(str::trim)
        .filter(|name| !name.is_empty())
    {
        Some(current) => target == current,
        None => true,
    }
}

/// Per-[`crate::OpenHarmonyApp`] window creation transport and readiness registry.
pub(crate) struct WindowCreationRegistry {
    id_range: Mutex<WindowIdRange>,
    tsfn: RwLock<Option<CreateSubWindowTsfn>>,
    pending: Mutex<Option<HashMap<i64, PendingFloat>>>,
    /// Creation ids settled with `registered = false` (including rejected
    /// platform creation and deferred creation canceled before show), mapped to
    /// whether the failure has already been reported by [`Self::take_failed`]
    /// or [`Self::take_all_failed`]. Entries stay terminal (not ready) until
    /// `settle(id, true)` or `reset()`, while each failure is reported once.
    failed: Mutex<HashMap<i64, bool>>,
    surface_windows: Mutex<SurfaceWindowState>,
}

impl Default for WindowCreationRegistry {
    fn default() -> Self {
        Self {
            id_range: Mutex::new(WindowIdRange::default()),
            tsfn: RwLock::new(None),
            pending: Mutex::new(None),
            failed: Mutex::new(HashMap::new()),
            surface_windows: Mutex::default(),
        }
    }
}

impl WindowCreationRegistry {
    pub(crate) fn new() -> Self {
        Self::default()
    }

    fn id_range_guard(&self) -> std::sync::MutexGuard<'_, WindowIdRange> {
        self.id_range
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    pub(crate) fn set_tsfn(&self, tsfn: Option<CreateSubWindowTsfn>, window_id_base: Option<i64>) {
        let mut slot = self
            .tsfn
            .write()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(base) = window_id_base {
            *self.id_range_guard() = WindowIdRange::from_base(base);
        }
        *slot = tsfn;
    }

    /// Clears the window-creation TSFN, drains any unsettled pending entries, wakes
    /// their waiters outside the mutex, and clears the failed / reported state
    /// map during bridge-session teardown.
    pub(crate) fn reset(&self) {
        if let Ok(mut slot) = self.tsfn.write() {
            *slot = None;
        }
        let wakers: Vec<crate::OpenHarmonyWaker> = {
            let mut guard = self.pending_guard();
            guard
                .take()
                .map(|map| map.into_values().filter_map(|p| p.waker).collect())
                .unwrap_or_default()
        };
        self.failed_guard().clear();
        {
            let mut surface_windows = self.surface_windows_guard();
            surface_windows.live_or_pending.clear();
            surface_windows.independent_ancestry.clear();
        }
        for waker in wakers {
            waker.wake();
        }
    }

    fn surface_windows_guard(&self) -> std::sync::MutexGuard<'_, SurfaceWindowState> {
        self.surface_windows
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn pending_guard(&self) -> std::sync::MutexGuard<'_, Option<HashMap<i64, PendingFloat>>> {
        self.pending
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn failed_guard(&self) -> std::sync::MutexGuard<'_, HashMap<i64, bool>> {
        self.failed
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    pub(crate) fn create_os_window(
        &self,
        params: WindowCreateParams,
        current_module_name: Option<&str>,
    ) -> napi_ohos::Result<i64> {
        params.validate()?;
        let tsfn_guard = self
            .tsfn
            .read()
            .map_err(|_| Error::from_reason("create_sub_window TSFN lock poisoned"))?;
        let Some(tsfn) = tsfn_guard.as_ref() else {
            crate::error!(
                "create_os_window: TSFN not initialized (BridgeBindings.createSubWindow not attached)"
            );
            return Err(Error::from_reason("create_sub_window TSFN not initialized"));
        };

        let expects_surface = params_expect_surface(&params, current_module_name);
        let independent = params.independent;
        let parent_window_id = params.parent_window_id;

        let id = self
            .id_range_guard()
            .allocate_with_parent(parent_window_id)?;
        crate::debug!("create_os_window: Pre-allocated window ID: {}", id);

        let stage_hosted = !independent && self.is_parent_stage_hosted(parent_window_id);
        self.register_pending_window(id, expects_surface, stage_hosted);

        let status = tsfn.call(
            CreateSubWindowWire { id, params },
            ThreadsafeFunctionCallMode::NonBlocking,
        );

        if status != Status::Ok {
            // The create request never reached ArkTS, so no window exists and
            // no settlement will arrive: drop the pending gate without leaving
            // a failed-creation marker that would surface a window id the
            // caller never received. Once queued, ArkTS owns intake and
            // settlement even if the caller drops its window handle.
            self.cancel_pending(id);
            crate::error!("create_os_window: TSFN dispatch failed: {:?}", status);
            return Err(Error::from_reason(format!(
                "create_sub_window TSFN call failed: {status:?}"
            )));
        }

        crate::debug!(
            "create_os_window: Dispatched ArkTS createSubWindow for ID: {}",
            id
        );
        Ok(id)
    }

    fn is_parent_stage_hosted(&self, parent_window_id: Option<i64>) -> bool {
        let Some(parent_id) = parent_window_id.filter(|&id| id > 0) else {
            return true;
        };
        !self
            .surface_windows_guard()
            .independent_ancestry
            .contains(&parent_id)
    }

    pub(crate) fn forget_window(&self, id: i64) {
        let mut surface_windows = self.surface_windows_guard();
        surface_windows.live_or_pending.remove(&id);
        surface_windows.independent_ancestry.remove(&id);
    }

    pub(crate) fn forget_stage_hosted_windows(&self) -> Vec<i64> {
        let mut surface_windows = self.surface_windows_guard();
        surface_windows
            .live_or_pending
            .extract_if(|_, stage_hosted| *stage_hosted)
            .map(|(id, _)| id)
            .collect()
    }

    pub(crate) fn is_live_or_pending(&self, id: i64) -> bool {
        self.surface_windows_guard()
            .live_or_pending
            .contains_key(&id)
    }

    pub(crate) fn register_pending_window(
        &self,
        id: i64,
        expects_surface: bool,
        stage_hosted: bool,
    ) {
        {
            let mut surface_windows = self.surface_windows_guard();
            if stage_hosted {
                surface_windows.independent_ancestry.remove(&id);
            } else {
                surface_windows.independent_ancestry.insert(id);
            }
            if expects_surface {
                surface_windows.live_or_pending.insert(id, stage_hosted);
            } else {
                surface_windows.live_or_pending.remove(&id);
            }
        }
        self.pending_guard()
            .get_or_insert_with(HashMap::new)
            .insert(
                id,
                PendingFloat {
                    waker: None,
                    intake_pending: true,
                },
            );
        crate::info!(
            "register_pending_float: id={} (createSubWindow dispatched, awaiting ArkTS settlement)",
            id
        );
    }

    #[cfg(test)]
    pub(crate) fn register_pending(&self, id: i64) {
        self.register_pending_window(id, true, true);
    }

    pub(crate) fn is_intake_pending(&self, id: i64) -> bool {
        self.pending_guard()
            .as_ref()
            .and_then(|m| m.get(&id))
            .is_some_and(|pending| pending.intake_pending)
    }

    pub(crate) fn mark_intake_complete(&self, id: i64) {
        if let Some(pending) = self.pending_guard().as_mut().and_then(|m| m.get_mut(&id)) {
            pending.intake_pending = false;
        }
    }

    /// Drops the pending gate for `id` without marking it failed, waking any
    /// attached waiter. Used when the create request could not be dispatched.
    pub(crate) fn cancel_pending(&self, id: i64) {
        self.forget_window(id);
        let waker = {
            let mut guard = self.pending_guard();
            let mut waker = None;
            let mut empty = false;
            if let Some(map) = guard.as_mut() {
                if let Some(pending) = map.remove(&id) {
                    waker = pending.waker;
                }
                empty = map.is_empty();
            }
            if empty {
                *guard = None;
            }
            waker
        };
        if let Some(waker) = waker {
            waker.wake();
        }
    }

    pub(crate) fn is_ready(&self, id: i64) -> bool {
        let pending = self
            .pending_guard()
            .as_ref()
            .is_some_and(|m| m.contains_key(&id));
        !pending && !self.is_failed(id)
    }

    /// Whether window `id`'s creation chain settled with `registered = false`.
    /// This state is terminal until `settle(id, true)` or `reset()`.
    pub(crate) fn is_failed(&self, id: i64) -> bool {
        self.failed_guard().contains_key(&id)
    }

    /// Reports the failed marker for `id` once, returning whether this call
    /// reported it. Checking and marking reported run atomically under the
    /// single `failed` mutex so a concurrent `settle(id, true)` or `reset()`
    /// cannot interleave.
    pub(crate) fn take_failed(&self, id: i64) -> bool {
        let mut failed = self.failed_guard();
        let Some(reported) = failed.get_mut(&id) else {
            return false;
        };
        !std::mem::replace(reported, true)
    }

    /// Reports every failed creation id not yet reported, marking them
    /// reported. The failed state stays terminal; ids are reported once.
    pub(crate) fn take_all_failed(&self) -> Vec<i64> {
        let mut failed = self.failed_guard();
        let mut fresh = Vec::new();
        for (&id, reported) in failed.iter_mut() {
            if !*reported {
                *reported = true;
                fresh.push(id);
            }
        }
        fresh
    }

    pub(crate) fn set_waker(&self, id: i64, waker: crate::OpenHarmonyWaker) {
        let mut waker = Some(waker);
        let wake_now = {
            let mut map = self.pending_guard();
            match map.as_mut().and_then(|m| m.get_mut(&id)) {
                Some(pending) => {
                    pending.waker = waker.take();
                    false
                }
                None => true,
            }
        };
        if let (true, Some(waker)) = (wake_now, waker) {
            waker.wake();
        }
    }

    pub(crate) fn clear_waker(&self, id: i64) {
        let _old_waker = {
            let mut guard = self.pending_guard();
            guard
                .as_mut()
                .and_then(|m| m.get_mut(&id))
                .and_then(|pending| pending.waker.take())
        };
    }

    pub(crate) fn settle(&self, window_id: i64, registered: bool) {
        if !registered {
            self.forget_window(window_id);
        }
        {
            let mut failed = self.failed_guard();
            if registered {
                failed.remove(&window_id);
            } else {
                // A new failure starts unreported (`false`); repeated `false`
                // settlements for an already-failed id keep its reported flag.
                failed.entry(window_id).or_insert(false);
            }
        }
        let waker = {
            let mut guard = self.pending_guard();
            let mut waker = None;
            let mut empty = false;
            if let Some(map) = guard.as_mut() {
                match map.remove(&window_id) {
                    Some(pending) => {
                        if registered {
                            crate::info!(
                                "notify_float_window_registered: id={} registered=true (window ready; queued window ops may replay)",
                                window_id
                            );
                        } else {
                            crate::warn!(
                                "notify_float_window_registered: id={} registered=false (creation failed; queued window ops must be discarded)",
                                window_id
                            );
                        }
                        waker = pending.waker;
                    }
                    None => {
                        crate::debug!(
                            "notify_float_window_registered: id={} registered={} (already settled)",
                            window_id,
                            registered
                        );
                    }
                }
                empty = map.is_empty();
            }
            if empty {
                *guard = None;
            }
            waker
        };
        if let Some(waker) = waker {
            waker.wake();
        }
    }
}

pub(crate) fn parse_create_sub_window_tsfn(
    bindings: &Object<'_>,
) -> Result<Option<CreateSubWindowTsfn>> {
    if !bindings.has_named_property("createSubWindow")? {
        return Ok(None);
    }
    let prop: Unknown<'_> = bindings.get_named_property("createSubWindow")?;
    if prop.get_type()? != ValueType::Function {
        return Ok(None);
    }
    let create_fn: Function<'_, Object<'_>, ()> = bindings.get_named_property("createSubWindow")?;
    let tsfn = create_fn
        .build_threadsafe_function::<CreateSubWindowWire>()
        .callee_handled::<false>()
        .build_callback(move |ctx: ThreadsafeCallContext<CreateSubWindowWire>| {
            let CreateSubWindowWire { id, params } = ctx.value;
            Ok(FnArgs {
                data: (params.into_options(ctx.env, id)?,),
            })
        })?;
    Ok(Some(tsfn))
}

pub(crate) fn parse_window_id_base(bindings: &Object<'_>) -> Result<Option<i64>> {
    if !bindings.has_named_property("windowIdBase")? {
        return Ok(None);
    }
    let prop: Unknown<'_> = bindings.get_named_property("windowIdBase")?;
    if prop.get_type()? != ValueType::Number {
        return Ok(None);
    }
    let base: i64 = bindings.get_named_property("windowIdBase")?;
    if !(0..MAX_WINDOW_ID).contains(&base) {
        return Err(Error::from_reason(format!(
            "BridgeBindings.windowIdBase must be in 0..{MAX_WINDOW_ID}"
        )));
    }
    Ok(Some(base))
}

// ─── Content protection (OH_WindowManager_SetWindowPrivacyMode, API 15+) ─────

#[cfg(feature = "api-15")]
const WM_ERRORCODE_DEVICE_NOT_SUPPORTED: i64 = 801;

/// Typed error for [`set_window_privacy_mode`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WindowPrivacyError {
    /// System does not support window privacy mode (missing `api-15` feature or
    /// error code `801`).
    NotSupported,
    /// Platform error code (`201` missing `ohos.permission.PRIVACY_WINDOW`,
    /// `1300002` abnormal window state, etc.).
    OsCode(i32),
    /// Caller-provided real window id is invalid (`<= 0`) or non-code failure.
    Bridge(String),
}

impl std::fmt::Display for WindowPrivacyError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            WindowPrivacyError::NotSupported => {
                write!(f, "window privacy mode not supported on this device")
            }
            WindowPrivacyError::OsCode(code) => write!(f, "window manager error code {code}"),
            WindowPrivacyError::Bridge(reason) => {
                write!(f, "window privacy mode bridge failure: {reason}")
            }
        }
    }
}

impl std::error::Error for WindowPrivacyError {}

/// Marks a window as privacy mode (content excluded from screenshots, recording
/// and casting) or clears the flag.
///
/// `real_window_id` is the native OHOS window id (`getWindowProperties().id`).
/// Requires `ohos.permission.PRIVACY_WINDOW` in the host app's `module.json5`.
pub fn set_window_privacy_mode(
    real_window_id: i32,
    is_privacy: bool,
) -> std::result::Result<(), WindowPrivacyError> {
    if real_window_id <= 0 {
        return Err(WindowPrivacyError::Bridge(format!(
            "invalid real window id {real_window_id}"
        )));
    }
    #[cfg(not(feature = "api-15"))]
    {
        let _ = is_privacy;
        Err(WindowPrivacyError::NotSupported)
    }
    #[cfg(feature = "api-15")]
    {
        ohos_window_manager_binding::Window::from_id(real_window_id)
            .set_privacy_mode(is_privacy)
            .map_err(|error| match error.code() {
                Some(WM_ERRORCODE_DEVICE_NOT_SUPPORTED) => WindowPrivacyError::NotSupported,
                Some(code) => WindowPrivacyError::OsCode(i32::try_from(code).unwrap_or(i32::MAX)),
                None => WindowPrivacyError::Bridge(error.to_string()),
            })
    }
}

// ─── Submodules ──────────────────────────────────────────────────────────────

mod create;
mod cursor_grab;
mod pointer;
mod properties;
mod snapshot;

pub use create::{WindowCreateParams, WindowPosition};
pub use cursor_grab::{set_cursor_grab, CursorGrabError};
pub use pointer::PointerError;
#[cfg(feature = "api-20")]
pub use pointer::{pointer_location, GlobalPointerLocation};
#[cfg(feature = "api-22")]
pub use pointer::{set_pointer_style, set_pointer_visible};
pub use properties::{get_window_rects, WindowPropertiesError, WindowRects};
pub use snapshot::{snapshot_window, WindowSnapshot, WindowSnapshotError};

#[cfg(test)]
mod tests {
    use super::*;

    const A: i64 = 9_000_001;
    const B: i64 = 9_000_002;
    const C: i64 = 9_000_003;

    #[test]
    fn surface_wait_tracks_the_interval_between_creation_and_close() {
        let registry = WindowCreationRegistry::new();
        assert!(!registry.is_live_or_pending(4));
        registry.register_pending(4);
        assert!(registry.is_live_or_pending(4));
        registry.settle(4, true);
        assert!(registry.is_live_or_pending(4));
        registry.forget_window(4);
        assert!(!registry.is_live_or_pending(4));
        registry.register_pending(5);
        registry.settle(5, false);
        assert!(!registry.is_live_or_pending(5));
        registry.register_pending(6);
        registry.reset();
        assert!(!registry.is_live_or_pending(6));
    }

    #[test]
    fn register_gates_and_notify_settles() {
        let reg = WindowCreationRegistry::new();
        reg.register_pending(A);
        assert!(!reg.is_ready(A));
        reg.settle(A, true);
        assert!(reg.is_ready(A));
    }

    #[test]
    fn notify_failure_marks_failed_not_ready() {
        let reg = WindowCreationRegistry::new();
        reg.register_pending(B);
        assert!(!reg.is_ready(B));
        reg.settle(B, false);
        assert!(!reg.is_ready(B));
        assert!(reg.is_failed(B));
        assert!(reg.take_failed(B));
        // The failed state stays terminal after reporting; the marker is reported once.
        assert!(reg.is_failed(B));
        assert!(!reg.is_ready(B));
        assert!(!reg.take_failed(B));
        assert!(reg.is_failed(B));
        assert!(!reg.is_ready(B));
    }

    #[test]
    fn take_all_failed_reports_each_failed_id_once_and_keeps_failed_terminal() {
        let reg = WindowCreationRegistry::new();
        reg.register_pending(B);
        reg.settle(B, false);
        reg.register_pending(C);
        reg.settle(C, false);

        let mut reported = reg.take_all_failed();
        reported.sort_unstable();
        assert_eq!(reported, vec![B, C]);
        assert!(reg.take_all_failed().is_empty());
        assert!(reg.is_failed(B));
        assert!(reg.is_failed(C));
        assert!(!reg.is_ready(B));
        assert!(!reg.is_ready(C));

        reg.reset();
        assert!(!reg.is_failed(B));
        assert!(!reg.is_failed(C));
        assert!(reg.is_ready(B));
        assert!(reg.is_ready(C));
    }

    #[test]
    fn cancel_pending_leaves_id_ready_and_not_failed() {
        let reg = WindowCreationRegistry::new();
        reg.register_pending(B);
        assert!(!reg.is_ready(B));
        reg.cancel_pending(B);
        assert!(reg.is_ready(B));
        assert!(!reg.is_failed(B));
        assert!(reg.take_all_failed().is_empty());
    }

    #[test]
    fn unknown_ids_read_ready_and_settlement_is_idempotent() {
        let reg = WindowCreationRegistry::new();
        assert!(reg.is_ready(0));
        assert!(reg.is_ready(9_000_004));

        reg.register_pending(C);
        assert!(!reg.is_ready(C));
        reg.settle(C, false);
        reg.settle(C, false);
        assert!(!reg.is_ready(C));
        assert!(reg.is_failed(C));
        assert_eq!(reg.take_all_failed(), vec![C]);
        assert!(reg.take_all_failed().is_empty());
        // Repeated false settlement after reporting must not re-arm reporting.
        reg.settle(C, false);
        assert!(!reg.take_failed(C));
        assert!(reg.take_all_failed().is_empty());
        assert!(reg.is_failed(C));
        assert!(!reg.is_ready(C));
        reg.settle(C, true);
        assert!(reg.is_ready(C));
        assert!(!reg.is_failed(C));
        assert!(!reg.take_failed(C));
        assert!(reg.take_all_failed().is_empty());
        // A fresh failure after recovery starts unreported again.
        reg.register_pending(C);
        reg.settle(C, false);
        assert!(reg.take_failed(C));
        assert!(!reg.take_failed(C));
    }

    #[test]
    fn per_registry_pending_state_is_isolated() {
        let reg_a = WindowCreationRegistry::new();
        let reg_b = WindowCreationRegistry::new();
        reg_a.register_pending(42);
        assert!(!reg_a.is_ready(42));
        assert!(reg_b.is_ready(42));
        reg_a.settle(42, true);
        assert!(reg_a.is_ready(42));
    }

    #[test]
    fn window_id_ranges_are_scoped_per_registry_and_reset_drains_pending() {
        let reg_a = WindowCreationRegistry::new();
        let reg_b = WindowCreationRegistry::new();

        assert_eq!(
            reg_a.id_range_guard().allocate_with_parent(None).unwrap(),
            1
        );
        assert_eq!(
            reg_a.id_range_guard().allocate_with_parent(None).unwrap(),
            2
        );

        reg_a.set_tsfn(None, Some(0));
        reg_b.set_tsfn(None, Some(WINDOW_ID_STRIDE));
        assert_eq!(
            reg_a.id_range_guard().allocate_with_parent(None).unwrap(),
            1
        );
        assert_eq!(
            reg_b.id_range_guard().allocate_with_parent(None).unwrap(),
            WINDOW_ID_STRIDE + 1
        );
        assert_eq!(
            reg_b.id_range_guard().allocate_with_parent(None).unwrap(),
            WINDOW_ID_STRIDE + 2
        );

        reg_a.register_pending(1);
        reg_a.register_pending(2);
        assert!(!reg_a.is_ready(1));
        assert!(!reg_a.is_ready(2));
        reg_a.reset();
        assert!(reg_a.is_ready(1));
        assert!(reg_a.is_ready(2));
    }

    #[test]
    fn window_id_allocation_enforces_stride_and_i32_u32_upper_bounds() {
        let reg = WindowCreationRegistry::new();
        reg.set_tsfn(None, Some(0));

        // Without an attached TSFN, create_os_window must fail before consuming an ID or registering pending.
        let err = reg
            .create_os_window(WindowCreateParams::default(), None)
            .unwrap_err();
        assert!(err.reason.contains("not initialized"));
        assert_eq!(reg.id_range_guard().next_id, 1);
        assert!(reg.pending_guard().is_none());

        reg.id_range_guard().next_id = WINDOW_ID_STRIDE;
        assert_eq!(
            reg.id_range_guard().allocate_with_parent(None).unwrap(),
            WINDOW_ID_STRIDE
        );

        // Exhausted stride must fail before touching pending entries.
        let err = reg.id_range_guard().allocate_with_parent(None).unwrap_err();
        assert!(err.reason.contains("exhausted"));
        assert!(reg.pending_guard().is_none());

        // Partial range near i32::MAX caps cleanly at i32::MAX.
        let near_max_base = MAX_WINDOW_ID - 2;
        reg.set_tsfn(None, Some(near_max_base));
        assert_eq!(
            reg.id_range_guard().allocate_with_parent(None).unwrap(),
            MAX_WINDOW_ID - 1
        );
        assert_eq!(
            reg.id_range_guard().allocate_with_parent(None).unwrap(),
            MAX_WINDOW_ID
        );
        assert!(reg.id_range_guard().allocate_with_parent(None).is_err());

        // Bases at/above i32::MAX (including u32 overflow like 4_295_000_000) or negative fail.
        for invalid_base in [-1, MAX_WINDOW_ID, 2_148_000_000, 4_295_000_000] {
            reg.set_tsfn(None, Some(invalid_base));
            assert!(reg.id_range_guard().allocate_with_parent(None).is_err());
            assert!(reg
                .create_os_window(WindowCreateParams::default(), None)
                .is_err());
            assert!(reg.pending_guard().is_none());
        }
    }

    #[test]
    fn intake_pending_tracks_intake_separately_from_settlement_and_clears_on_teardown() {
        use std::sync::{atomic::AtomicBool, Arc};

        let reg = WindowCreationRegistry::new();
        assert!(!reg.is_intake_pending(0));
        assert!(!reg.is_intake_pending(A));
        // Marking an unknown ID complete is a safe no-op.
        reg.mark_intake_complete(A);
        assert!(!reg.is_intake_pending(A));

        // register_pending sets both pending readiness and intake_pending.
        reg.register_pending(A);
        assert!(!reg.is_ready(A));
        assert!(reg.is_intake_pending(A));

        // Attach a waker and confirm mark_intake_complete clears intake_pending WITHOUT
        // settling readiness or firing the creation waker.
        let app = crate::OpenHarmonyApp::new();
        app.waker
            .write()
            .unwrap()
            .replace(Arc::new(crate::waker::InputWake {
                queue: app.input_queue.clone(),
                callback: None,
                scheduled: AtomicBool::new(false),
            }));
        reg.set_waker(A, app.create_waker());
        reg.mark_intake_complete(A);
        assert!(!reg.is_intake_pending(A));
        assert!(!reg.is_ready(A));
        assert!(app.input_queue.pop().unwrap().is_none());

        // Settling later marks readiness true and wakes the creation waker.
        reg.settle(A, true);
        assert!(reg.is_ready(A));
        assert!(!reg.is_intake_pending(A));
        assert!(matches!(
            app.input_queue.pop().unwrap(),
            Some(crate::input::queue::Delivery::Wake)
        ));

        // Direct settle without prior mark_intake_complete also clears intake_pending.
        reg.register_pending(B);
        assert!(reg.is_intake_pending(B));
        reg.settle(B, false);
        assert!(!reg.is_intake_pending(B));
        assert!(!reg.is_ready(B));
        assert!(reg.is_failed(B));

        // reset drains all pending entries and clears intake_pending.
        reg.register_pending(A);
        reg.register_pending(B);
        assert!(reg.is_intake_pending(A));
        assert!(reg.is_intake_pending(B));
        reg.reset();
        assert!(!reg.is_intake_pending(A));
        assert!(!reg.is_intake_pending(B));
        assert!(reg.is_ready(A));
        assert!(reg.is_ready(B));
        assert!(!reg.is_failed(B));
    }

    #[test]
    fn clear_waker_removes_waker_without_clearing_intake_or_settling() {
        use std::sync::{atomic::AtomicBool, Arc};

        let reg = WindowCreationRegistry::new();
        let app = crate::OpenHarmonyApp::new();
        app.waker
            .write()
            .unwrap()
            .replace(Arc::new(crate::waker::InputWake {
                queue: app.input_queue.clone(),
                callback: None,
                scheduled: AtomicBool::new(false),
            }));

        // Clearing an unknown ID is a safe no-op.
        reg.clear_waker(9_999_999);

        reg.register_pending(A);
        reg.set_waker(A, app.create_waker());
        assert!(!reg.is_ready(A));
        assert!(reg.is_intake_pending(A));

        // clear_waker detaches the waker without settling readiness or clearing intake_pending.
        reg.clear_waker(A);
        assert!(!reg.is_ready(A));
        assert!(reg.is_intake_pending(A));
        assert!(app.input_queue.pop().unwrap().is_none());

        // Settling afterward does not wake the cleared waker.
        reg.settle(A, true);
        assert!(reg.is_ready(A));
        assert!(!reg.is_intake_pending(A));
        assert!(app.input_queue.pop().unwrap().is_none());

        // OpenHarmonyApp::clear_window_waker delegates to clear_waker and allows re-attaching a waker.
        app.window_creation.register_pending(B);
        app.set_window_waker(B, app.create_waker());
        app.clear_window_waker(B);
        assert!(!app.is_window_ready(B));
        assert!(app.window_creation.is_intake_pending(B));
        assert!(app.input_queue.pop().unwrap().is_none());

        app.set_window_waker(B, app.create_waker());
        app.window_creation.settle(B, true);
        assert!(app.is_window_ready(B));
        assert!(!app.window_creation.is_intake_pending(B));
        assert!(matches!(
            app.input_queue.pop().unwrap(),
            Some(crate::input::queue::Delivery::Wake)
        ));
    }

    #[test]
    fn privacy_mode_rejects_invalid_ids_before_ffi() {
        assert!(matches!(
            set_window_privacy_mode(0, true),
            Err(WindowPrivacyError::Bridge(_))
        ));
        assert!(matches!(
            set_window_privacy_mode(-1, false),
            Err(WindowPrivacyError::Bridge(_))
        ));
    }

    #[test]
    fn initial_size_and_position_are_independently_optional() {
        let mut params = WindowCreateParams::default();
        assert!(params.size.is_none() && params.position.is_none());
        assert!(params.validate().is_ok());

        params.position = Some(WindowPosition { x: -800, y: 0 });
        assert!(params.validate().is_ok());
        params.size = Some(crate::Size {
            width: 1,
            height: 600,
        });
        assert!(params.validate().is_ok());
        params.position = None;
        assert!(params.validate().is_ok());
    }

    #[test]
    fn invalid_size_fails_before_dispatch_or_id_allocation() {
        let reg = WindowCreationRegistry::new();
        for (width, height) in [(0, 1), (1, 0), (-1, 1), (1, -1)] {
            let err = reg
                .create_os_window(
                    WindowCreateParams {
                        size: Some(crate::Size { width, height }),
                        ..Default::default()
                    },
                    None,
                )
                .unwrap_err();
            assert!(err.reason.contains("width and height must be positive"));
            assert_eq!(reg.id_range_guard().next_id, 1);
            assert!(reg.pending_guard().is_none());
        }
    }

    #[test]
    fn parent_window_id_validation_rejects_invalid_params_before_id_allocation() {
        let reg = WindowCreationRegistry::new();
        reg.set_tsfn(None, Some(0));

        // Valid parent_window_id passes validation (reaches TSFN-not-initialized error).
        for valid_parent in [None, Some(0), Some(7), Some(MAX_WINDOW_ID)] {
            let params = WindowCreateParams {
                parent_window_id: valid_parent,
                ..Default::default()
            };
            assert!(params.validate().is_ok());
            let err = reg.create_os_window(params, None).unwrap_err();
            assert!(err.reason.contains("not initialized"));
            assert_eq!(reg.id_range_guard().next_id, 1);
            assert!(reg.pending_guard().is_none());
        }

        // Negative or > MAX_WINDOW_ID fails validation before TSFN / ID allocation.
        for invalid_parent in [-1, i64::MIN, MAX_WINDOW_ID + 1, i64::MAX] {
            let err = reg
                .create_os_window(
                    WindowCreateParams {
                        parent_window_id: Some(invalid_parent),
                        ..Default::default()
                    },
                    None,
                )
                .unwrap_err();
            assert!(err.reason.contains("parent_window_id"));
            assert_eq!(reg.id_range_guard().next_id, 1);
            assert!(reg.pending_guard().is_none());
        }

        // independent: true + parent_window_id: Some(_) rejected before ID allocation.
        for parent in [0, 7] {
            let err = reg
                .create_os_window(
                    WindowCreateParams {
                        independent: true,
                        parent_window_id: Some(parent),
                        ..Default::default()
                    },
                    None,
                )
                .unwrap_err();
            assert!(err.reason.contains("Independent Ability"));
            assert_eq!(reg.id_range_guard().next_id, 1);
            assert!(reg.pending_guard().is_none());
        }
    }

    #[test]
    fn params_expect_surface_filters_webview_only_and_cross_module_windows() {
        let webview_only = WindowCreateParams::default();
        assert!(!params_expect_surface(&webview_only, Some("mod_a")));
        assert!(!params_expect_surface(&webview_only, None));

        let blank_module = WindowCreateParams {
            native_module_name: Some("   ".into()),
            ..Default::default()
        };
        assert!(!params_expect_surface(&blank_module, Some("mod_a")));
        assert!(!params_expect_surface(&blank_module, None));

        let foreign_module = WindowCreateParams {
            native_module_name: Some("mod_b".into()),
            ..Default::default()
        };
        assert!(!params_expect_surface(&foreign_module, Some("mod_a")));
        assert!(params_expect_surface(&foreign_module, Some("mod_b")));
        assert!(params_expect_surface(&foreign_module, Some(" mod_b ")));
        // Without init_context.module_name (e.g. unit tests), a non-empty target is allowed.
        assert!(params_expect_surface(&foreign_module, None));
    }

    #[test]
    fn surface_window_tracking_excludes_non_rendering_and_forgets_stage_hosted_windows() {
        let registry = WindowCreationRegistry::new();

        // WebView-only / cross-module window never enters live_or_pending, even after settle(true).
        registry.register_pending_window(10, false, true);
        assert!(!registry.is_live_or_pending(10));
        registry.settle(10, true);
        assert!(!registry.is_live_or_pending(10));

        // Stage-hosted rendering window is forgotten when main WindowStage is destroyed.
        registry.register_pending_window(11, true, true);
        // Independent NativeWindowAbility rendering window survives main WindowStage destruction.
        registry.register_pending_window(12, true, false);
        assert!(!registry.is_parent_stage_hosted(Some(12)));
        assert!(registry.is_parent_stage_hosted(Some(11)));
        // Child floating sub-window under an independent window inherits non-stage-hosted ancestry.
        let child_stage_hosted = registry.is_parent_stage_hosted(Some(12));
        registry.register_pending_window(13, true, child_stage_hosted);
        // Child floating sub-window under a stage-hosted window is stage-hosted.
        let nested_stage_hosted = registry.is_parent_stage_hosted(Some(11));
        registry.register_pending_window(14, true, nested_stage_hosted);

        let mut forgotten = registry.forget_stage_hosted_windows();
        forgotten.sort_unstable();
        assert_eq!(forgotten, vec![11, 14]);
        assert!(!registry.is_live_or_pending(11));
        assert!(!registry.is_live_or_pending(14));
        assert!(registry.is_live_or_pending(12));
        assert!(registry.is_live_or_pending(13));

        registry.forget_window(12);
        registry.forget_window(13);
        assert!(!registry.is_live_or_pending(12));
        assert!(!registry.is_live_or_pending(13));
    }

    #[test]
    fn allocate_with_parent_enforces_topological_and_session_bounds() {
        let mut range = WindowIdRange::from_base(WINDOW_ID_STRIDE);
        let base = WINDOW_ID_STRIDE;

        // Before allocating any managed window, only None and Some(0) are valid.
        for bad_parent in [-1, 1, base, base + 1, base + 2, base + WINDOW_ID_STRIDE + 1] {
            let err = range.allocate_with_parent(Some(bad_parent)).unwrap_err();
            assert!(err.reason.contains("not an active window in this session"));
            assert_eq!(range.next_id, base + 1);
        }

        // Main-window parent (0) allocates base + 1.
        let first = range.allocate_with_parent(Some(0)).unwrap();
        assert_eq!(first, base + 1);
        assert_eq!(range.next_id, base + 2);

        // Self (base + 2), future (base + 3), and other-session IDs (1, base, 2*STRIDE + 1) are rejected without advancing next_id.
        for bad_parent in [1, base, base + 2, base + 3, base + WINDOW_ID_STRIDE + 1] {
            let err = range.allocate_with_parent(Some(bad_parent)).unwrap_err();
            assert!(err.reason.contains("not an active window in this session"));
            assert_eq!(range.next_id, base + 2);
        }

        // Previously allocated in-session ID (base + 1) succeeds and allocates base + 2.
        let second = range.allocate_with_parent(Some(first)).unwrap();
        assert_eq!(second, base + 2);
        assert_eq!(range.next_id, base + 3);

        // Main-window parent (0) and any previously allocated ID (first or second) remain valid.
        let third = range.allocate_with_parent(Some(second)).unwrap();
        assert_eq!(third, base + 3);
        let fourth = range.allocate_with_parent(Some(0)).unwrap();
        assert_eq!(fourth, base + 4);
    }

    #[cfg(not(feature = "api-15"))]
    #[test]
    fn privacy_mode_reports_not_supported_without_api15() {
        assert_eq!(
            set_window_privacy_mode(1, true),
            Err(WindowPrivacyError::NotSupported)
        );
    }
}
