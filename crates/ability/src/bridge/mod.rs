//! Typed, lifecycle-aware transport between Rust plugins and ArkTS plugins.
//!
//! `BridgeRuntime` is the worker-safe half of the bridge: it owns only N-API
//! `ThreadsafeFunction`s and can therefore turn an ArkTS `Promise<T>` into a Rust future.
//! `BridgeMainThread` is deliberately a separate, non-cloneable capability. It is constructed
//! only from an N-API `Env` on the Ability main thread and is the sole route for synchronous plugins.
//! This split makes it impossible to accidentally invoke a synchronous ArkTS plugin from a Rust
//! worker through the public typed API.

mod contract;
mod pending;
mod registry;
mod runtime;
mod wire;

pub use contract::{
    AsyncBridge, BridgeContextRequirement, BridgeExecution, BridgeMainThreadEvent, BridgePlugin,
    BridgePluginDeclaration, BridgePluginMode, MainThreadSyncBridge, PluginLifecycleEvent,
};
pub use registry::BridgePluginRegistry;
pub use runtime::{attach_bridge_session, BridgeMainThread, BridgeRuntime, MainThreadScheduler};
pub use wire::{BridgeCallOptions, BridgeNapiType};

pub(crate) use runtime::{observe_promise, ContextTarget, MainThreadBridgeEndpoint};
