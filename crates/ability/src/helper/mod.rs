use std::{cell::RefCell, rc::Rc};

use napi_ohos::Env;

thread_local! {
    static MAIN_THREAD_ENV: Rc<RefCell<Option<Env>>> = Rc::new(RefCell::new(None));
}

pub fn set_main_thread_env(env: Env) {
    MAIN_THREAD_ENV.with(|rc| {
        *rc.borrow_mut() = Some(env);
    });
}

/// Get a handle to the main thread env.
/// Only returns Some when called from the main thread where set_main_thread_env was called.
///
/// `#[doc(hidden)]` (issue #87 major-10): this exposes raw NAPI machinery that
/// upper layers (tao/tauri) currently need for TSFN-adjacent calls, but it is
/// not part of the supported API surface — do not build new features on it.
#[doc(hidden)]
pub fn get_main_thread_env() -> Rc<RefCell<Option<Env>>> {
    MAIN_THREAD_ENV.with(Rc::clone)
}

/// Whether the running host is a desktop (PC/2-in-1) form factor.
///
/// Unifies the two probes that used to disagree: the compile-time
/// `cfg(desktop)` emitted by this crate's build script (`OHOS_DEVICE_TYPE=desktop`)
/// and the runtime device-type query used by the `#[napi] is_desktop_device()`
/// entry point. A desktop build reports true everywhere; a mobile build also
/// reports true when it actually runs on a 2-in-1 / PC device — the same answer
/// either way, so Rust-side gating (tao/wry) and ArkTS-side gating
/// (`is_desktop_device`) can no longer diverge.
///
/// Compiled from this crate's build-script cfg — `cargo:rustc-cfg` only
/// applies to the crate whose build script emits it, so dependents (tao,
/// wry) cannot see `cfg(desktop)`/`cfg(mobile)` themselves; this query is
/// how they gate desktop-only behavior (e.g. tao's multi-UIAbility spawn)
/// without duplicating the env-var logic in their own build scripts. The
/// build-time half matches `tauri_utils::platform::is_mobile_target` (which
/// drives the tauri lib's `cfg(desktop)`/`cfg(mobile)` aliases): both read the
/// same `OHOS_DEVICE_TYPE`.
///
/// On non-OHOS targets neither cfg is set (the build script only emits
/// them for `target_env = "ohos"`), and `device_type()` is unavailable, so
/// this returns false — call sites in tao/wry are `cfg(target_env = "ohos")`-gated
/// and never observe that value.
pub fn is_desktop_form() -> bool {
    cfg!(desktop)
        || crate::version::device_type().is_some_and(|kind| {
            let kind = kind.trim();
            kind.eq_ignore_ascii_case("2in1") || kind.eq_ignore_ascii_case("pc")
        })
}
