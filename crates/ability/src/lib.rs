mod app;
mod area;
mod bridge;
mod configuration;
mod cursor;
mod display_layout;
mod draw;
mod event;
mod input;
mod lifecycle;
mod memory;
mod node;
mod render;
mod stage;
mod ui_thread;
mod waker;

pub mod version;

#[cfg(feature = "window")]
pub mod window;

// ─── Logging macros (gated behind "log" feature) ───
// Re-export `log` under a hidden path so downstream crates using `#[ability]` or
// these macros never need a direct `log` dependency.

#[cfg(feature = "log")]
#[doc(hidden)]
pub use log as __log;

#[cfg(feature = "log")]
#[macro_export]
macro_rules! error {
    ($($arg:tt)*) => { $crate::__log::error!($($arg)*) }
}
#[cfg(not(feature = "log"))]
#[macro_export]
macro_rules! error {
    (target: $target:expr, $($arg:tt)*) => {{
        if false { let _ = $target; let _ = format_args!($($arg)*); }
    }};
    ($($arg:tt)*) => {{
        if false { let _ = format_args!($($arg)*); }
    }};
}

#[cfg(feature = "log")]
#[macro_export]
macro_rules! info {
    ($($arg:tt)*) => { $crate::__log::info!($($arg)*) }
}
#[cfg(not(feature = "log"))]
#[macro_export]
macro_rules! info {
    (target: $target:expr, $($arg:tt)*) => {{
        if false { let _ = $target; let _ = format_args!($($arg)*); }
    }};
    ($($arg:tt)*) => {{
        if false { let _ = format_args!($($arg)*); }
    }};
}

#[cfg(feature = "log")]
#[macro_export]
macro_rules! warn {
    ($($arg:tt)*) => { $crate::__log::warn!($($arg)*) }
}
#[cfg(not(feature = "log"))]
#[macro_export]
macro_rules! warn {
    (target: $target:expr, $($arg:tt)*) => {{
        if false { let _ = $target; let _ = format_args!($($arg)*); }
    }};
    ($($arg:tt)*) => {{
        if false { let _ = format_args!($($arg)*); }
    }};
}

#[cfg(feature = "log")]
#[macro_export]
macro_rules! debug {
    ($($arg:tt)*) => { $crate::__log::debug!($($arg)*) }
}
#[cfg(not(feature = "log"))]
#[macro_export]
macro_rules! debug {
    (target: $target:expr, $($arg:tt)*) => {{
        if false { let _ = $target; let _ = format_args!($($arg)*); }
    }};
    ($($arg:tt)*) => {{
        if false { let _ = format_args!($($arg)*); }
    }};
}

// ─── Re-exports ───

pub use app::*;
pub use area::*;
pub use bridge::*;
pub use configuration::*;
pub use cursor::*;
pub use display_layout::*;
pub use draw::*;
pub use event::*;
pub use input::*;
pub use lifecycle::*;
pub use memory::*;
pub use node::*;
pub use render::*;
pub use stage::*;
pub use version::*;
pub use waker::*;

#[cfg(feature = "window")]
pub use window::*;

/// Re-exported for direct N-API callbacks (`OpenHarmonyApp::with_*`) and
/// [`impl_bridge_napi_type!`](crate::impl_bridge_napi_type) expansions in
/// application/plugin crates.
pub use napi_ohos;
pub use raw_window_handle;

// re-export arkui and avoid the need to import it in the lib.rs
pub use napi_ohos::Either;
pub use ohos_arkui_binding as arkui;
pub use ohos_arkui_binding;
pub use ohos_device_binding as device;
pub use ohos_display_binding as display;
pub use ohos_ime_binding as ime;
#[cfg(feature = "window")]
pub use ohos_window_manager_binding as window_manager;
pub use ohos_xcomponent_binding as xcomponent;
