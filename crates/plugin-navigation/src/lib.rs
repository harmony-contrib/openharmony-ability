//! Mobile navigation bridge plugin facade (`ohos.navigation`).
//!
//! Provides native HarmonyOS mobile navigation chrome — a bottom tab bar and a
//! top navigation bar supporting pushed windows, router stacks, and trailing
//! action items — strictly through named N-API value contracts (no JSON).

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, RwLock};

use crossbeam_channel::{unbounded, Receiver, Sender, TrySendError};
use napi_derive_ohos::napi;
use napi_ohos::bindgen_prelude::Unknown;
use napi_ohos::{Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement,
    BridgeMainThreadEvent, BridgeNapiType, BridgePlugin, BridgeRuntime, OpenHarmonyApp,
    PluginLifecycleEvent,
};

/// Inbound navigation event emitted synchronously from the ArkTS navigation UI.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum NavigationEvent {
    TabSelected(NavigationTabSelectedEvent),
    WindowPopped(NavigationWindowPoppedEvent),
    StackPopped(NavigationStackPoppedEvent),
    BarItemClicked(NavigationBarItemClickedEvent),
}

#[derive(Default)]
struct NavigationSessionState {
    retired: AtomicBool,
    session_generation: AtomicU64,
    event_sender: RwLock<Option<Sender<NavigationEvent>>>,
}

impl NavigationSessionState {
    fn is_retired(&self) -> bool {
        self.retired.load(Ordering::Acquire)
    }

    fn mark_retired(&self) {
        self.retired.store(true, Ordering::Release);
    }

    fn ensure_active(&self) -> Result<()> {
        if self.is_retired() {
            return Err(Error::from_reason("Navigation session has been destroyed"));
        }
        Ok(())
    }

    fn bind_generation(&self, generation: u64) -> Result<()> {
        if generation == 0 {
            return Err(Error::from_reason(
                "Navigation bridge session generation is invalid",
            ));
        }
        self.ensure_active()?;
        match self.session_generation.compare_exchange(
            0,
            generation,
            Ordering::AcqRel,
            Ordering::Acquire,
        ) {
            Ok(_) => self.ensure_active(),
            Err(existing) if existing == generation => self.ensure_active(),
            Err(_) => Err(Error::from_reason(
                "Navigation bridge runtime and plugin state belong to different Ability sessions",
            )),
        }
    }

    fn bind_runtime(&self, bridge: &BridgeRuntime) -> Result<()> {
        if bridge.is_closed() {
            return Err(Error::from_reason(
                "Navigation bridge session has been closed",
            ));
        }
        self.bind_generation(bridge.session_generation())?;
        if bridge.is_closed() {
            return Err(Error::from_reason(
                "Navigation bridge session has been closed",
            ));
        }
        Ok(())
    }

    fn set_event_sender(&self, sender: Option<Sender<NavigationEvent>>) -> Result<()> {
        let mut slot = self
            .event_sender
            .write()
            .map_err(|_| Error::from_reason("Navigation event sender lock poisoned"))?;
        self.ensure_active()?;
        *slot = sender;
        Ok(())
    }

    fn subscribe_events(&self) -> Result<Receiver<NavigationEvent>> {
        let (tx, rx) = unbounded();
        self.set_event_sender(Some(tx))?;
        Ok(rx)
    }

    fn emit(&self, event: NavigationEvent) {
        let sender = self
            .event_sender
            .read()
            .ok()
            .and_then(|guard| guard.as_ref().cloned());
        if let Some(sender) = sender {
            if let Err(TrySendError::Full(_)) = sender.try_send(event) {
                openharmony_ability::warn!(
                    "[ohos.navigation] dropping navigation event: channel full"
                );
            }
        }
    }

    fn clear(&self) {
        if let Ok(mut guard) = self.event_sender.write() {
            *guard = None;
        }
    }
}

pub struct NavigationBridgePlugin {
    state: RwLock<Arc<NavigationSessionState>>,
}

impl Default for NavigationBridgePlugin {
    fn default() -> Self {
        Self {
            state: RwLock::new(Arc::new(NavigationSessionState::default())),
        }
    }
}

impl NavigationBridgePlugin {
    pub fn new() -> Self {
        Self::default()
    }

    fn current_state(&self) -> Arc<NavigationSessionState> {
        self.state
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }

    /// Replaces the session-scoped inbound event sender (pass `None` to clear).
    pub fn set_event_sender(
        &self,
        sender: impl Into<Option<Sender<NavigationEvent>>>,
    ) -> Result<()> {
        self.current_state().set_event_sender(sender.into())
    }

    /// Installs a fresh session-scoped channel and returns its receiver.
    /// Poll the receiver on a worker thread (never block the N-API main thread).
    pub fn subscribe_events(&self) -> Result<Receiver<NavigationEvent>> {
        self.current_state().subscribe_events()
    }
}

impl BridgePlugin for NavigationBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.navigation";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::UiContext];

    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        let state = self.current_state();
        match event.name() {
            "tab-selected" => {
                let payload = event.decode::<NavigationTabSelectedEvent>()?;
                state.emit(NavigationEvent::TabSelected(payload));
                event.respond(NavigationEventAcknowledgement { accepted: true })
            }
            "window-popped" => {
                let payload = event.decode::<NavigationWindowPoppedEvent>()?;
                state.emit(NavigationEvent::WindowPopped(payload));
                event.respond(NavigationEventAcknowledgement { accepted: true })
            }
            "stack-popped" => {
                let payload = event.decode::<NavigationStackPoppedEvent>()?;
                state.emit(NavigationEvent::StackPopped(payload));
                event.respond(NavigationEventAcknowledgement { accepted: true })
            }
            "bar-item-clicked" => {
                let payload = event.decode::<NavigationBarItemClickedEvent>()?;
                state.emit(NavigationEvent::BarItemClicked(payload));
                event.respond(NavigationEventAcknowledgement { accepted: true })
            }
            _ => Err(Error::from_reason(format!(
                "Unsupported ohos.navigation main-thread event '{}'",
                event.name()
            ))),
        }
    }

    fn on_lifecycle(&self, event: &PluginLifecycleEvent) -> Result<()> {
        if matches!(event, PluginLifecycleEvent::AbilityDestroyed) {
            let previous = {
                let mut guard = self
                    .state
                    .write()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                guard.mark_retired();
                std::mem::replace(&mut *guard, Arc::new(NavigationSessionState::default()))
            };
            previous.clear();
        }
        Ok(())
    }
}

// ─── Named N-API Request / Response Contracts ───────────────────────────────

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationTabItem {
    pub title: String,
    pub symbol: Option<String>,
    /// Optional PNG bytes rendered as a tab icon when provided.
    pub icon_png: Option<Vec<u8>>,
    pub badge: Option<String>,
    /// Logical window ID shown when this tab is selected.
    pub window_id: i64,
}

impl_bridge_napi_type!(NavigationTabItem, "ohos.navigation.TabItem");

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationSetTabsRequest {
    pub window_id: i64,
    pub tabs: Vec<NavigationTabItem>,
    pub selected: i32,
}

impl_bridge_napi_type!(NavigationSetTabsRequest, "ohos.navigation.SetTabsRequest");

impl NavigationSetTabsRequest {
    fn validate(&self) -> Result<()> {
        if self.tabs.is_empty() {
            return Err(Error::from_reason(
                "ohos.navigation.set-tabs requires at least one tab",
            ));
        }
        if self.selected < 0 || (self.selected as usize) >= self.tabs.len() {
            return Err(Error::from_reason(
                "ohos.navigation.set-tabs selected index out of range",
            ));
        }
        Ok(())
    }
}

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationSelectTabRequest {
    pub window_id: i64,
    pub index: i32,
}

impl_bridge_napi_type!(
    NavigationSelectTabRequest,
    "ohos.navigation.SelectTabRequest"
);

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationSetTabBadgeRequest {
    pub window_id: i64,
    pub index: i32,
    pub badge: String,
}

impl_bridge_napi_type!(
    NavigationSetTabBadgeRequest,
    "ohos.navigation.SetTabBadgeRequest"
);

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationSetTabTitleRequest {
    pub window_id: i64,
    pub index: i32,
    pub title: String,
}

impl_bridge_napi_type!(
    NavigationSetTabTitleRequest,
    "ohos.navigation.SetTabTitleRequest"
);

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationCloseTabsRequest {
    pub window_id: i64,
}

impl_bridge_napi_type!(
    NavigationCloseTabsRequest,
    "ohos.navigation.CloseTabsRequest"
);

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationBarItem {
    pub id: i32,
    pub title: String,
    pub symbol: Option<String>,
    pub icon_png: Option<Vec<u8>>,
}

impl_bridge_napi_type!(NavigationBarItem, "ohos.navigation.BarItem");

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationSetBarItemsRequest {
    pub window_id: i64,
    pub items: Vec<NavigationBarItem>,
}

impl_bridge_napi_type!(
    NavigationSetBarItemsRequest,
    "ohos.navigation.SetBarItemsRequest"
);

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationStackScreen {
    /// Opaque screen key (decimal string for lossless 64-bit identity across JS).
    pub key: String,
    pub title: String,
}

impl_bridge_napi_type!(NavigationStackScreen, "ohos.navigation.StackScreen");

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationSetStackRequest {
    pub window_id: i64,
    pub screens: Vec<NavigationStackScreen>,
    pub show_root_bar: bool,
}

impl_bridge_napi_type!(NavigationSetStackRequest, "ohos.navigation.SetStackRequest");

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationPushWindowRequest {
    pub parent_window_id: i64,
    pub child_window_id: i64,
    pub title: String,
    pub animated: bool,
}

impl_bridge_napi_type!(
    NavigationPushWindowRequest,
    "ohos.navigation.PushWindowRequest"
);

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationPopWindowRequest {
    pub window_id: i64,
    pub animated: bool,
}

impl_bridge_napi_type!(
    NavigationPopWindowRequest,
    "ohos.navigation.PopWindowRequest"
);

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationAcknowledgement {
    pub accepted: bool,
}

impl_bridge_napi_type!(NavigationAcknowledgement, "ohos.navigation.Acknowledgement");

impl NavigationAcknowledgement {
    fn ensure(self) -> Result<()> {
        if self.accepted {
            Ok(())
        } else {
            Err(Error::from_reason(
                "Navigation plugin rejected the requested operation",
            ))
        }
    }
}

// ─── Named N-API Inbound Event Contracts ────────────────────────────────────

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationTabSelectedEvent {
    pub window_id: i64,
    pub index: i32,
}

impl_bridge_napi_type!(
    NavigationTabSelectedEvent,
    "ohos.navigation.TabSelectedEvent"
);

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationWindowPoppedEvent {
    pub window_id: i64,
}

impl_bridge_napi_type!(
    NavigationWindowPoppedEvent,
    "ohos.navigation.WindowPoppedEvent"
);

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationStackPoppedEvent {
    pub window_id: i64,
    pub to_depth: i32,
}

impl_bridge_napi_type!(
    NavigationStackPoppedEvent,
    "ohos.navigation.StackPoppedEvent"
);

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationBarItemClickedEvent {
    pub window_id: i64,
    pub item_id: i32,
}

impl_bridge_napi_type!(
    NavigationBarItemClickedEvent,
    "ohos.navigation.BarItemClickedEvent"
);

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NavigationEventAcknowledgement {
    pub accepted: bool,
}

impl_bridge_napi_type!(
    NavigationEventAcknowledgement,
    "ohos.navigation.EventAcknowledgement"
);

// ─── Worker-Safe Client ─────────────────────────────────────────────────────

#[derive(Clone)]
pub struct NavigationClient {
    bridge: BridgeRuntime,
    state: Arc<NavigationSessionState>,
}

impl NavigationClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        let plugin = app
            .registered_plugin::<NavigationBridgePlugin>()?
            .ok_or_else(|| {
                Error::from_reason(
                    "NavigationBridgePlugin is not registered on this OpenHarmonyApp",
                )
            })?;
        app.with_active_bridge_session(|bridge| Self::from_plugin(bridge, &plugin))
    }

    pub fn from_plugin(bridge: BridgeRuntime, plugin: &NavigationBridgePlugin) -> Result<Self> {
        if bridge.is_closed() {
            return Err(Error::from_reason(
                "Navigation bridge session has been closed",
            ));
        }
        let state = plugin.current_state();
        state.bind_runtime(&bridge)?;
        Ok(Self { bridge, state })
    }

    fn ensure_active(&self) -> Result<()> {
        if self.bridge.is_closed() {
            return Err(Error::from_reason(
                "Navigation bridge session has been closed",
            ));
        }
        self.state.ensure_active()
    }

    /// Replaces the session-scoped inbound event sender (pass `None` to clear).
    pub fn set_event_sender(
        &self,
        sender: impl Into<Option<Sender<NavigationEvent>>>,
    ) -> Result<()> {
        self.ensure_active()?;
        self.state.set_event_sender(sender.into())
    }

    /// Installs a fresh session-scoped channel and returns its receiver.
    /// Poll the receiver on a worker thread (never block the N-API main thread).
    pub fn subscribe_events(&self) -> Result<Receiver<NavigationEvent>> {
        self.ensure_active()?;
        self.state.subscribe_events()
    }

    pub async fn set_tabs(&self, request: NavigationSetTabsRequest) -> Result<()> {
        request.validate()?;
        self.acknowledge("set-tabs", request).await
    }

    pub async fn select_tab(&self, window_id: i64, index: i32) -> Result<()> {
        if index < 0 {
            return Err(Error::from_reason(
                "ohos.navigation.select-tab index must be non-negative",
            ));
        }
        self.acknowledge(
            "select-tab",
            NavigationSelectTabRequest { window_id, index },
        )
        .await
    }

    pub async fn set_tab_badge(
        &self,
        window_id: i64,
        index: i32,
        badge: impl Into<String>,
    ) -> Result<()> {
        if index < 0 {
            return Err(Error::from_reason(
                "ohos.navigation.set-tab-badge index must be non-negative",
            ));
        }
        self.acknowledge(
            "set-tab-badge",
            NavigationSetTabBadgeRequest {
                window_id,
                index,
                badge: badge.into(),
            },
        )
        .await
    }

    pub async fn set_tab_title(
        &self,
        window_id: i64,
        index: i32,
        title: impl Into<String>,
    ) -> Result<()> {
        if index < 0 {
            return Err(Error::from_reason(
                "ohos.navigation.set-tab-title index must be non-negative",
            ));
        }
        self.acknowledge(
            "set-tab-title",
            NavigationSetTabTitleRequest {
                window_id,
                index,
                title: title.into(),
            },
        )
        .await
    }

    pub async fn close_tabs(&self, window_id: i64) -> Result<()> {
        self.acknowledge("close-tabs", NavigationCloseTabsRequest { window_id })
            .await
    }

    pub async fn set_bar_items(&self, window_id: i64, items: Vec<NavigationBarItem>) -> Result<()> {
        self.acknowledge(
            "set-bar-items",
            NavigationSetBarItemsRequest { window_id, items },
        )
        .await
    }

    pub async fn set_stack(
        &self,
        window_id: i64,
        screens: Vec<NavigationStackScreen>,
        show_root_bar: bool,
    ) -> Result<()> {
        self.acknowledge(
            "set-stack",
            NavigationSetStackRequest {
                window_id,
                screens,
                show_root_bar,
            },
        )
        .await
    }

    pub async fn push_window(
        &self,
        parent_window_id: i64,
        child_window_id: i64,
        title: impl Into<String>,
        animated: bool,
    ) -> Result<()> {
        self.acknowledge(
            "push-window",
            NavigationPushWindowRequest {
                parent_window_id,
                child_window_id,
                title: title.into(),
                animated,
            },
        )
        .await
    }

    pub async fn pop_window(&self, window_id: i64, animated: bool) -> Result<()> {
        self.acknowledge(
            "pop-window",
            NavigationPopWindowRequest {
                window_id,
                animated,
            },
        )
        .await
    }

    async fn acknowledge<Request: BridgeNapiType>(
        &self,
        action: &str,
        request: Request,
    ) -> Result<()> {
        self.ensure_active()?;
        self.bridge
            .call_async::<NavigationBridgePlugin, Request, NavigationAcknowledgement>(
                action,
                request,
                BridgeCallOptions::default(),
            )
            .await?
            .ensure()
    }
}

/// Extension trait providing the `navigation()` client on [`OpenHarmonyApp`].
pub trait NavigationExt {
    fn navigation(&self) -> Result<NavigationClient>;
}

impl NavigationExt for OpenHarmonyApp {
    fn navigation(&self) -> Result<NavigationClient> {
        NavigationClient::new(self)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn navigation_plugin_identity_and_context() {
        assert_eq!(NavigationBridgePlugin::ID, "ohos.navigation");
        assert_eq!(
            NavigationBridgePlugin::REQUIRED_CONTEXTS,
            &[BridgeContextRequirement::UiContext]
        );
    }

    #[test]
    fn navigation_contracts_use_named_napi_types() {
        assert_eq!(NavigationTabItem::TYPE_NAME, "ohos.navigation.TabItem");
        assert_eq!(
            NavigationSetTabsRequest::TYPE_NAME,
            "ohos.navigation.SetTabsRequest"
        );
        assert_eq!(
            NavigationSelectTabRequest::TYPE_NAME,
            "ohos.navigation.SelectTabRequest"
        );
        assert_eq!(
            NavigationSetTabBadgeRequest::TYPE_NAME,
            "ohos.navigation.SetTabBadgeRequest"
        );
        assert_eq!(
            NavigationSetTabTitleRequest::TYPE_NAME,
            "ohos.navigation.SetTabTitleRequest"
        );
        assert_eq!(
            NavigationCloseTabsRequest::TYPE_NAME,
            "ohos.navigation.CloseTabsRequest"
        );
        assert_eq!(NavigationBarItem::TYPE_NAME, "ohos.navigation.BarItem");
        assert_eq!(
            NavigationSetBarItemsRequest::TYPE_NAME,
            "ohos.navigation.SetBarItemsRequest"
        );
        assert_eq!(
            NavigationStackScreen::TYPE_NAME,
            "ohos.navigation.StackScreen"
        );
        assert_eq!(
            NavigationSetStackRequest::TYPE_NAME,
            "ohos.navigation.SetStackRequest"
        );
        assert_eq!(
            NavigationPushWindowRequest::TYPE_NAME,
            "ohos.navigation.PushWindowRequest"
        );
        assert_eq!(
            NavigationPopWindowRequest::TYPE_NAME,
            "ohos.navigation.PopWindowRequest"
        );
        assert_eq!(
            NavigationAcknowledgement::TYPE_NAME,
            "ohos.navigation.Acknowledgement"
        );
        assert_eq!(
            NavigationTabSelectedEvent::TYPE_NAME,
            "ohos.navigation.TabSelectedEvent"
        );
        assert_eq!(
            NavigationWindowPoppedEvent::TYPE_NAME,
            "ohos.navigation.WindowPoppedEvent"
        );
        assert_eq!(
            NavigationStackPoppedEvent::TYPE_NAME,
            "ohos.navigation.StackPoppedEvent"
        );
        assert_eq!(
            NavigationBarItemClickedEvent::TYPE_NAME,
            "ohos.navigation.BarItemClickedEvent"
        );
        assert_eq!(
            NavigationEventAcknowledgement::TYPE_NAME,
            "ohos.navigation.EventAcknowledgement"
        );
    }

    #[test]
    fn set_tabs_validation_rejects_empty_or_oob() {
        let empty = NavigationSetTabsRequest {
            window_id: 0,
            tabs: vec![],
            selected: 0,
        };
        assert!(empty.validate().is_err());

        let oob = NavigationSetTabsRequest {
            window_id: 0,
            tabs: vec![NavigationTabItem {
                title: "Home".into(),
                symbol: Some("house".into()),
                icon_png: None,
                badge: None,
                window_id: 1,
            }],
            selected: 1,
        };
        assert!(oob.validate().is_err());

        let ok = NavigationSetTabsRequest {
            window_id: 0,
            tabs: vec![NavigationTabItem {
                title: "Home".into(),
                symbol: Some("house".into()),
                icon_png: None,
                badge: Some("3".into()),
                window_id: 1,
            }],
            selected: 0,
        };
        assert!(ok.validate().is_ok());
    }

    #[test]
    fn event_channel_is_instance_scoped_and_clears_on_ability_destroy() {
        let plugin_a = NavigationBridgePlugin::new();
        let plugin_b = NavigationBridgePlugin::new();
        let session_a1 = plugin_a.current_state();

        let rx_a = plugin_a.subscribe_events().unwrap();
        let (tx_b, rx_b) = unbounded();
        plugin_b.set_event_sender(tx_b).unwrap();

        let ev_a = NavigationEvent::TabSelected(NavigationTabSelectedEvent {
            window_id: 0,
            index: 2,
        });
        let ev_b = NavigationEvent::WindowPopped(NavigationWindowPoppedEvent { window_id: 7 });
        session_a1.emit(ev_a.clone());
        plugin_b.current_state().emit(ev_b.clone());

        assert_eq!(rx_a.try_recv().unwrap(), ev_a);
        assert!(rx_a.try_recv().is_err());
        assert_eq!(rx_b.try_recv().unwrap(), ev_b);
        assert!(rx_b.try_recv().is_err());

        // AbilityDestroyed drops the sender on plugin_a without affecting plugin_b.
        plugin_a
            .on_lifecycle(&PluginLifecycleEvent::AbilityDestroyed)
            .unwrap();
        assert!(matches!(
            rx_a.try_recv(),
            Err(crossbeam_channel::TryRecvError::Disconnected)
        ));
        plugin_b.current_state().emit(ev_b.clone());
        assert_eq!(rx_b.try_recv().unwrap(), ev_b);

        // Retained session state from the destroyed Ability cannot mutate the next session.
        let session_a2 = plugin_a.current_state();
        assert!(!Arc::ptr_eq(&session_a1, &session_a2));
        assert!(session_a1.subscribe_events().is_err());
        let rx_a2 = plugin_a.subscribe_events().unwrap();
        assert!(session_a1.set_event_sender(None).is_err());
        session_a2.emit(ev_a.clone());
        assert_eq!(rx_a2.try_recv().unwrap(), ev_a);
    }

    #[test]
    fn emit_is_nonblocking_when_bounded_channel_is_full() {
        let plugin = NavigationBridgePlugin::new();
        let (tx, rx) = crossbeam_channel::bounded::<NavigationEvent>(1);
        plugin.set_event_sender(tx).unwrap();
        let state = plugin.current_state();

        let first = NavigationEvent::WindowPopped(NavigationWindowPoppedEvent { window_id: 1 });
        let second = NavigationEvent::WindowPopped(NavigationWindowPoppedEvent { window_id: 2 });
        state.emit(first.clone());
        state.emit(second);

        assert_eq!(rx.try_recv().unwrap(), first);
        assert!(rx.try_recv().is_err());
    }

    #[test]
    fn session_state_enforces_single_bridge_generation() {
        let plugin = NavigationBridgePlugin::new();
        let state_1 = plugin.current_state();
        assert!(state_1.bind_generation(0).is_err());
        assert!(state_1.bind_generation(3).is_ok());
        assert!(state_1.bind_generation(3).is_ok());
        assert!(state_1.bind_generation(4).is_err());

        plugin
            .on_lifecycle(&PluginLifecycleEvent::AbilityDestroyed)
            .unwrap();
        assert!(state_1.bind_generation(3).is_err());
        let state_2 = plugin.current_state();
        assert!(state_2.bind_generation(4).is_ok());
        assert!(state_2.bind_generation(3).is_err());
    }
}
