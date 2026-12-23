//! Compile-time plugin contracts, lifecycle events, and main-thread inbound events.

use std::{marker::PhantomData, rc::Rc};

use napi_derive_ohos::napi;
use napi_ohos::{bindgen_prelude::Unknown, Env, Error, Result, ValueType};

use super::wire::{validate_identifier, BridgeNapiType};

mod mode {
    pub trait Sealed {}
}

/// Execution mode selected by a bridge plugin at compile time.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeExecution {
    /// The call is transported through a `ThreadsafeFunction` and resolves as a Rust future.
    Async,
    /// The call runs immediately in the active ArkTS N-API environment.
    MainThreadSync,
}

impl BridgeExecution {
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            Self::Async => "async",
            Self::MainThreadSync => "sync-main-thread",
        }
    }
}

/// Marker for plugins callable from any Rust thread through [`super::BridgeRuntime`].
pub enum AsyncBridge {}

/// Marker for plugins callable only through [`super::BridgeMainThread`].
pub enum MainThreadSyncBridge {}

/// Sealed mode trait: framework code owns the only two legal execution modes.
pub trait BridgePluginMode: mode::Sealed + Send + Sync + 'static {
    const EXECUTION: BridgeExecution;
}

impl mode::Sealed for AsyncBridge {}

impl BridgePluginMode for AsyncBridge {
    const EXECUTION: BridgeExecution = BridgeExecution::Async;
}

impl mode::Sealed for MainThreadSyncBridge {}

impl BridgePluginMode for MainThreadSyncBridge {
    const EXECUTION: BridgeExecution = BridgeExecution::MainThreadSync;
}

/// ArkTS context that an ArkTS implementation must wait for before it is activated.
///
/// The associated [`BridgePlugin::REQUIRED_CONTEXTS`] is checked by the Rust event registry. The
/// ArkTS factory declares the same requirement and `BridgeHost` enforces actual activation,
/// because the context objects themselves must never cross the N-API boundary.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeContextRequirement {
    Ability,
    WindowStage,
    UiContext,
}

impl BridgeContextRequirement {
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            Self::Ability => "ability",
            Self::WindowStage => "window-stage",
            Self::UiContext => "ui-context",
        }
    }
}

/// Structural declaration exported to ArkTS after the native module has configured its Rust
/// plugin registry. The host uses this to select the matching factory automatically and to
/// validate the parts of the contract that affect scheduling. Request and response ABI identity
/// remains pinned by each named N-API type.
#[napi(object)]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgePluginDeclaration {
    pub id: String,
    pub execution: String,
    pub requires: Vec<String>,
}

/// A synchronous, ArkTS-originated event scoped to the active N-API environment.
///
/// ArkWeb callbacks such as navigation interception, download admission, title changes, and
/// controller lifecycle signals must finish before ArkTS returns from the active N-API callback.
/// This value is created only by the native N-API export and is deliberately non-Send and
/// non-Sync, so neither the request value nor its response can escape to a Rust worker. A handler
/// may hand decoded, Rust-owned data to a worker, but it must produce this call's response first.
pub struct BridgeMainThreadEvent<'env> {
    plugin_id: String,
    name: String,
    request_type_name: String,
    response_type_name: String,
    value: Unknown<'env>,
    env: &'env Env,
    _not_send_or_sync: PhantomData<Rc<()>>,
}

impl<'env> BridgeMainThreadEvent<'env> {
    #[doc(hidden)]
    pub fn new(
        env: &'env Env,
        plugin_id: impl Into<String>,
        name: impl Into<String>,
        request_type_name: impl Into<String>,
        response_type_name: impl Into<String>,
        value: Unknown<'env>,
    ) -> Result<Self> {
        let plugin_id = plugin_id.into();
        let name = name.into();
        let request_type_name = request_type_name.into();
        let response_type_name = response_type_name.into();
        validate_identifier("plugin id", &plugin_id)?;
        validate_identifier("event", &name)?;
        validate_identifier("request type", &request_type_name)?;
        validate_identifier("response type", &response_type_name)?;
        if value.get_type()? == ValueType::Function {
            return Err(Error::from_reason(
                "Main-thread bridge events cannot carry Function values",
            ));
        }
        Ok(Self {
            plugin_id,
            name,
            request_type_name,
            response_type_name,
            value,
            env,
            _not_send_or_sync: PhantomData,
        })
    }

    pub fn plugin_id(&self) -> &str {
        &self.plugin_id
    }

    pub fn name(&self) -> &str {
        &self.name
    }

    pub fn request_type_name(&self) -> &str {
        &self.request_type_name
    }

    pub fn response_type_name(&self) -> &str {
        &self.response_type_name
    }

    pub(crate) fn request_value(&self) -> (&'env Env, Unknown<'env>) {
        (self.env, self.value)
    }

    /// Decodes the request after verifying its stable named N-API contract.
    pub fn decode<T>(&self) -> Result<T>
    where
        T: BridgeNapiType,
    {
        if self.request_type_name != T::TYPE_NAME {
            return Err(Error::from_reason(format!(
                "Main-thread bridge event '{}.{}' received {}, expected {}",
                self.plugin_id,
                self.name,
                self.request_type_name,
                T::TYPE_NAME,
            )));
        }
        T::from_bridge_value(self.value)
    }

    /// Encodes the response while the originating N-API environment is still active.
    pub fn respond<T>(&self, response: T) -> Result<Unknown<'env>>
    where
        T: BridgeNapiType,
    {
        if self.response_type_name != T::TYPE_NAME {
            return Err(Error::from_reason(format!(
                "Main-thread bridge event '{}.{}' expects {}, attempted to return {}",
                self.plugin_id,
                self.name,
                self.response_type_name,
                T::TYPE_NAME,
            )));
        }
        response.into_bridge_value(self.env)
    }
}

/// Lifecycle notifications delivered to registered Rust plugins.
///
/// Native ability lifecycle events originate from `create_lifecycle_handle`. `UiContextReady`
/// originates in `DefaultXComponent`, because only ArkTS owns that object and its lifetime.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum PluginLifecycleEvent {
    AbilityCreated {
        restored_state: String,
    },
    AbilityDestroyed,
    WindowStageCreated,
    WindowStageDestroyed,
    /// A surviving independent UIAbility window became the session's primary stage after the
    /// main Ability was destroyed (handoff). Equivalent readiness to `WindowStageCreated` +
    /// `UiContextReady`; does not reset `session_active`/`session_claimed`/plugin activation.
    PrimaryStagePromoted,
    ConfigurationUpdated,
    MemoryLevel {
        level: i32,
    },
    WindowStageEvent {
        event_type: i32,
    },
    UiContextReady,
    UiContextDestroyed,
}

impl PluginLifecycleEvent {
    /// Parses the small ArkTS-only lifecycle extension that cannot be observed by Rust directly.
    pub fn from_arkts(kind: &str) -> Result<Self> {
        validate_identifier("lifecycle event", kind)?;
        match kind {
            "ui-context-ready" => Ok(Self::UiContextReady),
            "ui-context-destroy" => Ok(Self::UiContextDestroyed),
            _ => Err(Error::from_reason(format!(
                "Unsupported ArkTS bridge lifecycle event '{kind}'"
            ))),
        }
    }
}

/// Stable Rust-side contract for an ArkTS plugin.
///
/// `type Mode` is intentionally not a runtime flag. A facade for `AsyncBridge` cannot be passed
/// to [`super::BridgeMainThread::call_sync`], and a facade for `MainThreadSyncBridge` cannot be
/// passed to [`super::BridgeRuntime::call_async`].
pub trait BridgePlugin: Send + Sync + 'static {
    type Mode: BridgePluginMode;

    const ID: &'static str;
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] = &[];

    /// Context gate for one ArkTS -> Rust main-thread event.
    ///
    /// Most events use the plugin-wide requirement. A plugin may narrow this only for an event
    /// that provably does not touch the later platform object (for example process-global engine
    /// registration performed after Ability creation but before any UI component exists).
    fn required_contexts_for_main_thread_event(
        &self,
        _event_name: &str,
    ) -> &'static [BridgeContextRequirement] {
        Self::REQUIRED_CONTEXTS
    }

    /// Handles a direct event emitted from ArkTS while its N-API environment is active.
    ///
    /// This hook is not an outbound plugin call: it is the only Rust callback path permitted to
    /// synchronously influence a platform callback or acknowledge a lifecycle notification. The
    /// borrowed event and response are non-Send and non-Sync, so implementations must finish
    /// immediately and must not retain N-API values. Plugins that do not own such a contract keep
    /// the default error.
    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        Err(Error::from_reason(format!(
            "Bridge plugin '{}' does not support main-thread event '{}'",
            event.plugin_id(),
            event.name(),
        )))
    }

    /// Receives ability and UI-context readiness transitions without exposing ArkTS objects to
    /// Rust worker threads.
    fn on_lifecycle(&self, _event: &PluginLifecycleEvent) -> Result<()> {
        Ok(())
    }
}

pub(crate) fn validate_plugin_contract<P>() -> Result<()>
where
    P: BridgePlugin,
{
    validate_identifier("plugin id", P::ID)?;
    for (index, requirement) in P::REQUIRED_CONTEXTS.iter().enumerate() {
        if P::REQUIRED_CONTEXTS[..index].contains(requirement) {
            return Err(Error::from_reason(format!(
                "Bridge plugin '{}' declares a context requirement more than once",
                P::ID
            )));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{BridgeContextRequirement, BridgeExecution, PluginLifecycleEvent};

    #[test]
    fn execution_and_context_strings_match_arkts_contracts() {
        assert_eq!(BridgeExecution::Async.as_str(), "async");
        assert_eq!(BridgeExecution::MainThreadSync.as_str(), "sync-main-thread");
        assert_eq!(BridgeContextRequirement::Ability.as_str(), "ability");
        assert_eq!(
            BridgeContextRequirement::WindowStage.as_str(),
            "window-stage"
        );
        assert_eq!(BridgeContextRequirement::UiContext.as_str(), "ui-context");
    }

    #[test]
    fn from_arkts_parses_only_ui_context_transitions() {
        assert_eq!(
            PluginLifecycleEvent::from_arkts("ui-context-ready").unwrap(),
            PluginLifecycleEvent::UiContextReady
        );
        assert_eq!(
            PluginLifecycleEvent::from_arkts("ui-context-destroy").unwrap(),
            PluginLifecycleEvent::UiContextDestroyed
        );
        assert!(PluginLifecycleEvent::from_arkts("").is_err());
        assert!(PluginLifecycleEvent::from_arkts("ability-created").is_err());
        assert!(PluginLifecycleEvent::from_arkts("window-stage-created").is_err());
        assert!(PluginLifecycleEvent::from_arkts("ui context ready").is_err());
        assert!(PluginLifecycleEvent::from_arkts("ui/context/ready").is_err());
    }
}
