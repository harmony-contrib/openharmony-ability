//! Module-local Rust bridge plugin registry and lifecycle readiness mirror.

use std::{
    any::Any,
    collections::BTreeMap,
    sync::{Arc, RwLock},
};

use napi_ohos::{bindgen_prelude::Unknown, Error, Result};

use super::contract::{
    validate_plugin_contract, BridgeContextRequirement, BridgeExecution, BridgeMainThreadEvent,
    BridgePlugin, BridgePluginDeclaration, BridgePluginMode, PluginLifecycleEvent,
};

const MAX_LIFECYCLE_HISTORY: usize = 16;

trait RegisteredBridgePlugin: Send + Sync {
    fn required_contexts_for_main_thread_event(
        &self,
        event_name: &str,
    ) -> &'static [BridgeContextRequirement];
    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>>;
    fn on_lifecycle(&self, event: &PluginLifecycleEvent) -> Result<()>;
}

impl<P: BridgePlugin> RegisteredBridgePlugin for P {
    fn required_contexts_for_main_thread_event(
        &self,
        event_name: &str,
    ) -> &'static [BridgeContextRequirement] {
        BridgePlugin::required_contexts_for_main_thread_event(self, event_name)
    }
    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        BridgePlugin::on_main_thread_event(self, event)
    }
    fn on_lifecycle(&self, event: &PluginLifecycleEvent) -> Result<()> {
        BridgePlugin::on_lifecycle(self, event)
    }
}

#[derive(Clone, Copy, Default)]
struct BridgeContextReadiness {
    ability: bool,
    window_stage: bool,
    ui_context: bool,
}

impl BridgeContextReadiness {
    fn supports(self, requirements: &[BridgeContextRequirement]) -> bool {
        requirements.iter().all(|requirement| match requirement {
            BridgeContextRequirement::Ability => self.ability,
            BridgeContextRequirement::WindowStage => self.window_stage,
            BridgeContextRequirement::UiContext => self.ui_context,
        })
    }

    fn observe(&mut self, event: &PluginLifecycleEvent) {
        match event {
            PluginLifecycleEvent::AbilityCreated { .. } => self.ability = true,
            PluginLifecycleEvent::AbilityDestroyed => *self = Self::default(),
            PluginLifecycleEvent::WindowStageCreated => self.window_stage = true,
            PluginLifecycleEvent::WindowStageDestroyed => {
                self.window_stage = false;
                self.ui_context = false;
            }
            PluginLifecycleEvent::PrimaryStagePromoted => {
                self.window_stage = true;
                self.ui_context = true;
            }
            PluginLifecycleEvent::UiContextReady => self.ui_context = true,
            PluginLifecycleEvent::UiContextDestroyed => self.ui_context = false,
            PluginLifecycleEvent::ConfigurationUpdated
            | PluginLifecycleEvent::MemoryLevel { .. }
            | PluginLifecycleEvent::WindowStageEvent { .. } => {}
        }
    }
}

struct RegisteredPluginEntry {
    plugin: Arc<dyn RegisteredBridgePlugin>,
    typed: Arc<dyn Any + Send + Sync>,
    required_contexts: &'static [BridgeContextRequirement],
    execution: BridgeExecution,
    /// Once a plugin becomes ready in one Ability session it keeps receiving that session's
    /// teardown events even after its required context has already disappeared.
    activated: bool,
}

#[derive(Default)]
struct BridgePluginRegistryState {
    plugins: BTreeMap<String, RegisteredPluginEntry>,
    readiness: BridgeContextReadiness,
    lifecycle_history: Vec<PluginLifecycleEvent>,
    session_active: bool,
    session_claimed: bool,
}

impl BridgePluginRegistryState {
    fn record_history(&mut self, event: PluginLifecycleEvent) {
        if self.lifecycle_history.len() >= MAX_LIFECYCLE_HISTORY {
            let drop_index = self
                .lifecycle_history
                .iter()
                .position(|recorded| {
                    matches!(
                        recorded,
                        PluginLifecycleEvent::ConfigurationUpdated
                            | PluginLifecycleEvent::MemoryLevel { .. }
                            | PluginLifecycleEvent::WindowStageEvent { .. }
                    )
                })
                // Preserve AbilityCreated at index 0 when possible while staying bounded.
                .unwrap_or_else(|| usize::from(self.lifecycle_history.len() > 1));
            self.lifecycle_history.remove(drop_index);
        }
        self.lifecycle_history.push(event);
    }
}

fn registry_err(msg: impl Into<String>) -> Error {
    Error::from_reason(msg.into())
}

/// Registration point for Rust facades consuming ArkTS plugin events and lifecycle changes.
#[derive(Default)]
pub struct BridgePluginRegistry {
    state: RwLock<BridgePluginRegistryState>,
}

impl BridgePluginRegistry {
    fn read_state(&self) -> Result<std::sync::RwLockReadGuard<'_, BridgePluginRegistryState>> {
        self.state
            .read()
            .map_err(|_| registry_err("Failed to read bridge plugin registry"))
    }

    fn write_state(&self) -> Result<std::sync::RwLockWriteGuard<'_, BridgePluginRegistryState>> {
        self.state
            .write()
            .map_err(|_| registry_err("Failed to write bridge plugin registry"))
    }

    pub fn register<P: BridgePlugin>(&self, plugin: P) -> Result<()> {
        validate_plugin_contract::<P>()?;
        let plugin = Arc::new(plugin);
        let registered: Arc<dyn RegisteredBridgePlugin> = plugin.clone();
        let typed: Arc<dyn Any + Send + Sync> = plugin;
        let replay = {
            let mut state = self.write_state()?;
            if state.plugins.contains_key(P::ID) {
                return Err(Error::from_reason(format!(
                    "Bridge plugin '{}' is already registered",
                    P::ID
                )));
            }
            let activated = state.session_active && state.readiness.supports(P::REQUIRED_CONTEXTS);
            let replay = if activated {
                state.lifecycle_history.clone()
            } else {
                Vec::new()
            };
            state.plugins.insert(
                P::ID.to_owned(),
                RegisteredPluginEntry {
                    plugin: Arc::clone(&registered),
                    typed,
                    required_contexts: P::REQUIRED_CONTEXTS,
                    execution: P::Mode::EXECUTION,
                    activated,
                },
            );
            replay
        };
        for event in replay {
            registered.on_lifecycle(&event)?;
        }
        Ok(())
    }

    /// Returns the concrete registered plugin while the registry retains module ownership.
    pub fn registered<P: BridgePlugin>(&self) -> Result<Option<Arc<P>>> {
        validate_plugin_contract::<P>()?;
        let typed = self
            .read_state()?
            .plugins
            .get(P::ID)
            .map(|e| Arc::clone(&e.typed));
        let Some(typed) = typed else { return Ok(None) };
        Arc::downcast::<P>(typed).map(Some).map_err(|_| {
            Error::from_reason(format!(
                "Bridge plugin '{}' is registered with a different Rust implementation type",
                P::ID
            ))
        })
    }

    /// Returns a deterministic snapshot of the Rust plugin contracts configured for this module.
    pub fn declarations(&self) -> Result<Vec<BridgePluginDeclaration>> {
        Ok(self
            .read_state()?
            .plugins
            .iter()
            .map(|(id, entry)| BridgePluginDeclaration {
                id: id.clone(),
                execution: entry.execution.as_str().to_owned(),
                requires: entry
                    .required_contexts
                    .iter()
                    .map(|r| r.as_str().to_owned())
                    .collect(),
            })
            .collect())
    }

    /// Delivers an ArkTS direct event to its Rust plugin inside the active main-thread callback.
    pub fn dispatch_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        let plugin = {
            let state = self.read_state()?;
            let id = event.plugin_id();
            let entry = state.plugins.get(id).ok_or_else(|| {
                registry_err(format!("No Rust bridge plugin registered for '{id}'"))
            })?;
            if !state.session_active {
                return Err(registry_err(format!(
                    "Bridge plugin '{id}' received a main-thread event outside an active Ability session"
                )));
            }
            let reqs = entry
                .plugin
                .required_contexts_for_main_thread_event(event.name());
            if !state.readiness.supports(reqs) {
                return Err(registry_err(format!(
                    "Bridge plugin '{id}' received a main-thread event before its required context was ready"
                )));
            }
            Arc::clone(&entry.plugin)
        };
        plugin.on_main_thread_event(event)
    }

    pub(crate) fn mark_session_claimed(&self) {
        if let Ok(mut state) = self.write_state() {
            state.session_claimed = true;
        }
    }

    pub fn dispatch_lifecycle(&self, event: PluginLifecycleEvent) -> Result<()> {
        let deliveries = {
            let mut state = self.write_state()?;
            if matches!(event, PluginLifecycleEvent::AbilityCreated { .. }) {
                state.readiness = BridgeContextReadiness::default();
                state.lifecycle_history.clear();
                state.session_active = true;
                state.session_claimed = true;
                state.plugins.values_mut().for_each(|e| e.activated = false);
            } else if matches!(event, PluginLifecycleEvent::AbilityDestroyed) {
                if !state.session_active && !state.session_claimed {
                    return Ok(());
                }
            } else if !state.session_active {
                return Ok(());
            }

            // Synthesize missing teardown transitions in strict reverse-startup order when
            // AbilityDestroyed arrives while inner contexts are still marked active.
            let mut sequence = Vec::with_capacity(3);
            if matches!(event, PluginLifecycleEvent::AbilityDestroyed) {
                if state.readiness.ui_context {
                    sequence.push(PluginLifecycleEvent::UiContextDestroyed);
                }
                if state.readiness.window_stage {
                    sequence.push(PluginLifecycleEvent::WindowStageDestroyed);
                }
            }
            sequence.push(event);

            let mut per_plugin: BTreeMap<
                String,
                (Arc<dyn RegisteredBridgePlugin>, Vec<PluginLifecycleEvent>),
            > = BTreeMap::new();
            for step in sequence {
                state.readiness.observe(&step);
                state.record_history(step.clone());
                let (readiness, history, active) = (
                    state.readiness,
                    state.lifecycle_history.clone(),
                    state.session_active,
                );
                for (id, entry) in state.plugins.iter_mut() {
                    let events = if entry.activated {
                        vec![step.clone()]
                    } else if active && readiness.supports(entry.required_contexts) {
                        entry.activated = true;
                        history.clone()
                    } else if matches!(step, PluginLifecycleEvent::AbilityDestroyed) {
                        vec![PluginLifecycleEvent::AbilityDestroyed]
                    } else {
                        continue;
                    };
                    per_plugin
                        .entry(id.clone())
                        .or_insert_with(|| (Arc::clone(&entry.plugin), Vec::new()))
                        .1
                        .extend(events);
                }
                if matches!(step, PluginLifecycleEvent::AbilityDestroyed) {
                    state.session_active = false;
                    state.session_claimed = false;
                    state.lifecycle_history.clear();
                    state.plugins.values_mut().for_each(|e| e.activated = false);
                }
            }
            per_plugin
        };

        let mut first_error = None;
        for (plugin_id, (plugin, events)) in deliveries {
            for event in events {
                if let Err(error) = plugin.on_lifecycle(&event) {
                    crate::warn!(
                        "Bridge plugin '{plugin_id}' lifecycle handler failed on {event:?}: {error}"
                    );
                    first_error.get_or_insert(error);
                }
            }
        }
        first_error.map_or(Ok(()), Err)
    }
}

#[cfg(test)]
mod tests {
    use std::sync::{
        atomic::{AtomicUsize, Ordering},
        Arc, Mutex,
    };

    use super::{
        BridgeContextReadiness, BridgeContextRequirement as Req, BridgePlugin,
        BridgePluginRegistry, PluginLifecycleEvent as E, MAX_LIFECYCLE_HISTORY,
    };
    use crate::bridge::contract::AsyncBridge;

    struct StatefulPlugin(AtomicUsize);
    impl BridgePlugin for StatefulPlugin {
        type Mode = AsyncBridge;
        const ID: &'static str = "test.stateful";
    }

    struct WrongTypePlugin;
    impl BridgePlugin for WrongTypePlugin {
        type Mode = AsyncBridge;
        const ID: &'static str = "test.stateful";
    }

    struct RecordingUiPlugin(Arc<Mutex<Vec<E>>>);
    impl BridgePlugin for RecordingUiPlugin {
        type Mode = AsyncBridge;
        const ID: &'static str = "test.recording-ui";
        const REQUIRED_CONTEXTS: &'static [Req] = &[Req::UiContext];
        fn on_lifecycle(&self, event: &E) -> napi_ohos::Result<()> {
            self.0.lock().unwrap().push(event.clone());
            Ok(())
        }
    }

    struct OutcomePlugin<const ID_FAIL: bool>(Arc<AtomicUsize>);
    impl BridgePlugin for OutcomePlugin<true> {
        type Mode = AsyncBridge;
        const ID: &'static str = "test.a-failing";
        fn on_lifecycle(&self, _: &E) -> napi_ohos::Result<()> {
            Err(napi_ohos::Error::from_reason("intentional failure"))
        }
    }
    impl BridgePlugin for OutcomePlugin<false> {
        type Mode = AsyncBridge;
        const ID: &'static str = "test.z-healthy";
        fn on_lifecycle(&self, _: &E) -> napi_ohos::Result<()> {
            self.0.fetch_add(1, Ordering::SeqCst);
            Ok(())
        }
    }

    fn created(state: &str) -> E {
        E::AbilityCreated {
            restored_state: state.into(),
        }
    }

    fn fire(registry: &BridgePluginRegistry, events: &[E]) {
        for event in events {
            registry.dispatch_lifecycle(event.clone()).unwrap();
        }
    }

    #[test]
    fn registration_declarations_and_typed_lookup_work() {
        let reg = BridgePluginRegistry::default();
        reg.register(StatefulPlugin(AtomicUsize::new(7))).unwrap();
        assert!(reg.register(StatefulPlugin(AtomicUsize::new(0))).is_err());

        let first = reg.registered::<StatefulPlugin>().unwrap().unwrap();
        let second = reg.registered::<StatefulPlugin>().unwrap().unwrap();
        assert!(Arc::ptr_eq(&first, &second));
        first.0.store(9, Ordering::SeqCst);
        assert_eq!(second.0.load(Ordering::SeqCst), 9);
        assert!(reg.registered::<WrongTypePlugin>().is_err());

        let decls = reg.declarations().unwrap();
        assert_eq!(decls.len(), 1);
        assert_eq!(decls[0].id, "test.stateful");
        assert_eq!(decls[0].execution, "async");
        assert!(decls[0].requires.is_empty());
    }

    #[test]
    fn replay_teardown_and_synthesized_destroy_order() {
        let log = Arc::new(Mutex::new(Vec::new()));
        let reg = BridgePluginRegistry::default();
        reg.register(RecordingUiPlugin(Arc::clone(&log))).unwrap();

        fire(&reg, &[created("s1")]);
        assert!(log.lock().unwrap().is_empty());
        fire(&reg, &[E::WindowStageCreated, E::UiContextReady]);
        assert_eq!(log.lock().unwrap().len(), 3);

        // Abrupt AbilityDestroyed synthesizes UiContextDestroyed -> WindowStageDestroyed first.
        fire(&reg, &[E::AbilityDestroyed]);
        assert_eq!(
            &log.lock().unwrap()[3..],
            &[
                E::UiContextDestroyed,
                E::WindowStageDestroyed,
                E::AbilityDestroyed
            ]
        );

        let n = log.lock().unwrap().len();
        fire(&reg, &[E::WindowStageCreated, E::UiContextReady]);
        assert_eq!(log.lock().unwrap().len(), n);

        fire(&reg, &[created("s2"), E::UiContextReady]);
        assert_eq!(
            &log.lock().unwrap()[n..],
            &[created("s2"), E::UiContextReady]
        );
    }

    #[test]
    fn unactivated_plugins_still_receive_terminal_ability_destroyed_without_replaying_unmet_events()
    {
        let log = Arc::new(Mutex::new(Vec::new()));
        let reg = BridgePluginRegistry::default();
        reg.register(RecordingUiPlugin(Arc::clone(&log))).unwrap();

        // Ability creates and tears down before UiContext ever becomes ready.
        fire(
            &reg,
            &[created("s1"), E::WindowStageCreated, E::AbilityDestroyed],
        );
        assert_eq!(*log.lock().unwrap(), vec![E::AbilityDestroyed]);

        // Duplicate AbilityDestroyed after session ends is ignored.
        fire(&reg, &[E::AbilityDestroyed]);
        assert_eq!(*log.lock().unwrap(), vec![E::AbilityDestroyed]);
    }

    #[test]
    fn claimed_session_delivers_terminal_ability_destroyed_once_even_before_ability_created() {
        let log = Arc::new(Mutex::new(Vec::new()));
        let reg = BridgePluginRegistry::default();
        reg.register(RecordingUiPlugin(Arc::clone(&log))).unwrap();

        // Non-destroy events before AbilityCreated are still ignored while claimed.
        reg.mark_session_claimed();
        fire(&reg, &[E::WindowStageCreated, E::UiContextReady]);
        assert!(log.lock().unwrap().is_empty());

        // Aborted startup before AbilityCreated delivers terminal AbilityDestroyed once.
        fire(&reg, &[E::AbilityDestroyed]);
        assert_eq!(*log.lock().unwrap(), vec![E::AbilityDestroyed]);

        // Subsequent AbilityDestroyed (e.g. from release_bridge_session) is a no-op.
        fire(&reg, &[E::AbilityDestroyed]);
        assert_eq!(*log.lock().unwrap(), vec![E::AbilityDestroyed]);
    }

    #[test]
    fn lifecycle_replay_keeps_anchors_and_stays_bounded() {
        let reg = BridgePluginRegistry::default();
        fire(&reg, &[created("anchor"), E::WindowStageCreated]);
        (0..32).for_each(|event_type| fire(&reg, &[E::WindowStageEvent { event_type }]));
        (0..32).for_each(|_| fire(&reg, &[E::UiContextReady, E::UiContextDestroyed]));
        fire(&reg, &[E::UiContextReady]);

        let log = Arc::new(Mutex::new(Vec::new()));
        reg.register(RecordingUiPlugin(Arc::clone(&log))).unwrap();
        let log = log.lock().unwrap();
        assert!(log.len() <= MAX_LIFECYCLE_HISTORY);
        assert_eq!(
            (log.first(), log.last()),
            (Some(&created("anchor")), Some(&E::UiContextReady))
        );
    }

    #[test]
    fn lifecycle_failure_does_not_block_other_plugins() {
        let ok = Arc::new(AtomicUsize::new(0));
        let reg = BridgePluginRegistry::default();
        reg.register(OutcomePlugin::<true>(Arc::clone(&ok)))
            .unwrap();
        reg.register(OutcomePlugin::<false>(Arc::clone(&ok)))
            .unwrap();
        assert!(reg.dispatch_lifecycle(created("")).is_err());
        assert_eq!(ok.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn readiness_tracks_all_context_transitions() {
        let mut r = BridgeContextReadiness::default();
        assert!(r.supports(&[]) && !r.supports(&[Req::Ability]));
        [
            created(""),
            E::WindowStageCreated,
            E::UiContextReady,
            E::ConfigurationUpdated,
            E::MemoryLevel { level: 1 },
            E::WindowStageEvent { event_type: 1 },
        ]
        .iter()
        .for_each(|ev| r.observe(ev));
        assert!(r.supports(&[Req::Ability, Req::WindowStage, Req::UiContext]));
        r.observe(&E::UiContextDestroyed);
        assert!(!r.ui_context && r.window_stage && r.ability);
        r.observe(&E::UiContextReady);
        r.observe(&E::WindowStageDestroyed);
        assert!(!r.ui_context && !r.window_stage && r.ability);
        r.observe(&E::AbilityDestroyed);
        assert!(!r.ability);
    }

    #[test]
    fn primary_stage_promotion_restores_readiness_without_resetting_session() {
        let log = Arc::new(Mutex::new(Vec::new()));
        let reg = BridgePluginRegistry::default();
        reg.register(RecordingUiPlugin(Arc::clone(&log))).unwrap();

        fire(
            &reg,
            &[created("s1"), E::WindowStageCreated, E::UiContextReady],
        );
        assert_eq!(log.lock().unwrap().len(), 3);

        // Main stage destroyed during handoff: window-stage/ui-context readiness drops, but the
        // session stays active and the already-activated plugin is not reset.
        fire(&reg, &[E::WindowStageDestroyed]);
        {
            let state = reg.state.read().unwrap();
            assert!(state.session_active);
            assert!(state.readiness.ability);
            assert!(!state.readiness.window_stage);
            assert!(!state.readiness.ui_context);
            assert!(state.plugins["test.recording-ui"].activated);
        }
        assert_eq!(&log.lock().unwrap()[3..], &[E::WindowStageDestroyed]);

        // Promoting the surviving independent stage restores WindowStage + UiContext readiness
        // without replaying AbilityCreated or resetting activation.
        fire(&reg, &[E::PrimaryStagePromoted]);
        {
            let state = reg.state.read().unwrap();
            assert!(state.session_active);
            assert!(state
                .readiness
                .supports(&[Req::Ability, Req::WindowStage, Req::UiContext]));
            assert!(state.plugins["test.recording-ui"].activated);
            assert_eq!(state.lifecycle_history[0], created("s1"));
        }
        assert_eq!(&log.lock().unwrap()[4..], &[E::PrimaryStagePromoted]);

        // Final teardown after promotion synthesizes the reverse-order transitions once; a
        // duplicate AbilityDestroyed is ignored (idempotent).
        fire(&reg, &[E::AbilityDestroyed]);
        let after_destroy = log.lock().unwrap().clone();
        assert_eq!(
            &after_destroy[5..],
            &[
                E::UiContextDestroyed,
                E::WindowStageDestroyed,
                E::AbilityDestroyed
            ]
        );
        assert!(!reg.state.read().unwrap().session_active);
        fire(&reg, &[E::AbilityDestroyed]);
        assert_eq!(*log.lock().unwrap(), after_destroy);
    }

    #[test]
    fn primary_stage_promoted_activates_a_previously_unready_plugin_with_history() {
        let log = Arc::new(Mutex::new(Vec::new()));
        let reg = BridgePluginRegistry::default();
        reg.register(RecordingUiPlugin(Arc::clone(&log))).unwrap();

        // A plugin requiring UiContext never became ready before the main stage was destroyed.
        fire(
            &reg,
            &[
                created("s1"),
                E::WindowStageCreated,
                E::WindowStageDestroyed,
            ],
        );
        assert!(log.lock().unwrap().is_empty());

        fire(&reg, &[E::PrimaryStagePromoted]);
        assert_eq!(
            *log.lock().unwrap(),
            vec![
                created("s1"),
                E::WindowStageCreated,
                E::WindowStageDestroyed,
                E::PrimaryStagePromoted
            ]
        );
        assert!(reg.state.read().unwrap().plugins["test.recording-ui"].activated);
    }
}
