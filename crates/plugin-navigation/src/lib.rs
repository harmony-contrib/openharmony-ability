//! Mobile navigation bridge plugin facade (`ohos.navigation`).
//!
//! Provides native HarmonyOS mobile navigation chrome — a bottom tab bar and a
//! top navigation bar supporting pushed windows, router stacks, and trailing
//! action items — strictly through named N-API value contracts (no JSON).

use std::sync::OnceLock;

use crossbeam_channel::{unbounded, Receiver, Sender};
use napi_derive_ohos::napi;
use napi_ohos::bindgen_prelude::Unknown;
use napi_ohos::{Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement,
    BridgeMainThreadEvent, BridgeNapiType, BridgePlugin, BridgeRuntime, OpenHarmonyApp,
};

/// Inbound navigation event emitted synchronously from the ArkTS navigation UI.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum NavigationEvent {
    TabSelected(NavigationTabSelectedEvent),
    WindowPopped(NavigationWindowPoppedEvent),
    StackPopped(NavigationStackPoppedEvent),
    BarItemClicked(NavigationBarItemClickedEvent),
}

static NAVIGATION_EVENT_CHANNEL: OnceLock<(Sender<NavigationEvent>, Receiver<NavigationEvent>)> =
    OnceLock::new();

fn navigation_event_channel() -> &'static (Sender<NavigationEvent>, Receiver<NavigationEvent>) {
    NAVIGATION_EVENT_CHANNEL.get_or_init(unbounded)
}

/// Process-wide receiver for navigation UI events (`tab-selected`, `window-popped`,
/// `stack-popped`, `bar-item-clicked`). Poll on a worker thread (never block the main thread).
pub fn navigation_event_receiver() -> &'static Receiver<NavigationEvent> {
    &navigation_event_channel().1
}

#[derive(Default)]
pub struct NavigationBridgePlugin;

impl NavigationBridgePlugin {
    pub fn new() -> Self {
        Self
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
        match event.name() {
            "tab-selected" => {
                let payload = event.decode::<NavigationTabSelectedEvent>()?;
                let _ = navigation_event_channel()
                    .0
                    .send(NavigationEvent::TabSelected(payload));
                event.respond(NavigationEventAcknowledgement { accepted: true })
            }
            "window-popped" => {
                let payload = event.decode::<NavigationWindowPoppedEvent>()?;
                let _ = navigation_event_channel()
                    .0
                    .send(NavigationEvent::WindowPopped(payload));
                event.respond(NavigationEventAcknowledgement { accepted: true })
            }
            "stack-popped" => {
                let payload = event.decode::<NavigationStackPoppedEvent>()?;
                let _ = navigation_event_channel()
                    .0
                    .send(NavigationEvent::StackPopped(payload));
                event.respond(NavigationEventAcknowledgement { accepted: true })
            }
            "bar-item-clicked" => {
                let payload = event.decode::<NavigationBarItemClickedEvent>()?;
                let _ = navigation_event_channel()
                    .0
                    .send(NavigationEvent::BarItemClicked(payload));
                event.respond(NavigationEventAcknowledgement { accepted: true })
            }
            _ => Err(Error::from_reason(format!(
                "Unsupported ohos.navigation main-thread event '{}'",
                event.name()
            ))),
        }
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
}

impl NavigationClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self {
            bridge: app.bridge()?,
        })
    }

    pub fn from_bridge(bridge: BridgeRuntime) -> Self {
        Self { bridge }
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
}
