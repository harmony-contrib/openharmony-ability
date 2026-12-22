//! Menu bridge plugin facade for openharmony-ability.
//!
//! Provides `MenuBridgePlugin` (ID = `ohos.menu`, Mode = `AsyncBridge`,
//! REQUIRED_CONTEXTS = `[UiContext]`) and the `MenuClient` worker-safe facade.
//!
//! All event senders and per-window menubar visibility/content caches are
//! instance-scoped on [`MenuBridgePlugin`] and cleared on `AbilityDestroyed`.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, RwLock};

use crossbeam_channel::{Sender, TrySendError};
use napi_derive_ohos::napi;
use napi_ohos::bindgen_prelude::{FromNapiValue, ToNapiValue, Uint8Array, Unknown};
use napi_ohos::{Env, Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement,
    BridgeMainThreadEvent, BridgeNapiType, BridgePlugin, BridgeRuntime, OpenHarmonyApp,
    PluginLifecycleEvent,
};

// ─── Menu data types (named N-API objects, zero JSON across the bridge) ──────

#[napi(object)]
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AboutMetadataData {
    pub name: Option<String>,
    pub version: Option<String>,
    #[napi(js_name = "shortVersion")]
    pub short_version: Option<String>,
    pub authors: Option<Vec<String>>,
    pub comments: Option<String>,
    pub copyright: Option<String>,
    pub license: Option<String>,
    pub website: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MenuItemData {
    pub id: String,
    pub item_type: String,
    pub text: Option<String>,
    pub enabled: Option<bool>,
    pub accelerator: Option<String>,
    /// Show the chord while the native renderer owns key dispatch and context.
    /// Missing/false retains ordinary native menu accelerator handling.
    pub accelerator_display_only: Option<bool>,
    pub predefined_type: Option<String>,
    pub checked: Option<bool>,
    /// Raw encoded image bytes (for example PNG/WebP); transmitted as `Uint8Array`.
    pub icon: Option<Vec<u8>>,
    pub native_icon: Option<String>,
    pub submenu_items: Option<Vec<MenuItemData>>,
    pub about_metadata: Option<AboutMetadataData>,
}

#[napi(object)]
struct MenuItemWire {
    pub id: String,
    #[napi(js_name = "type")]
    pub item_type: String,
    pub text: Option<String>,
    pub enabled: Option<bool>,
    pub accelerator: Option<String>,
    #[napi(js_name = "acceleratorDisplayOnly")]
    pub accelerator_display_only: Option<bool>,
    #[napi(js_name = "predefinedType")]
    pub predefined_type: Option<String>,
    pub checked: Option<bool>,
    pub icon: Option<Uint8Array>,
    #[napi(js_name = "nativeIcon")]
    pub native_icon: Option<String>,
    #[napi(js_name = "submenuItems")]
    pub submenu_items: Option<Vec<MenuItemWire>>,
    #[napi(js_name = "aboutMetadata")]
    pub about_metadata: Option<AboutMetadataData>,
}

impl From<MenuItemData> for MenuItemWire {
    fn from(item: MenuItemData) -> Self {
        Self {
            id: item.id,
            item_type: item.item_type,
            text: item.text,
            enabled: item.enabled,
            accelerator: item.accelerator,
            accelerator_display_only: item.accelerator_display_only,
            predefined_type: item.predefined_type,
            checked: item.checked,
            icon: item.icon.map(Uint8Array::new),
            native_icon: item.native_icon,
            submenu_items: item
                .submenu_items
                .map(|children| children.into_iter().map(Into::into).collect()),
            about_metadata: item.about_metadata,
        }
    }
}

impl From<MenuItemWire> for MenuItemData {
    fn from(wire: MenuItemWire) -> Self {
        Self {
            id: wire.id,
            item_type: wire.item_type,
            text: wire.text,
            enabled: wire.enabled,
            accelerator: wire.accelerator,
            accelerator_display_only: wire.accelerator_display_only,
            predefined_type: wire.predefined_type,
            checked: wire.checked,
            icon: wire.icon.map(|bytes| bytes.as_ref().to_vec()),
            native_icon: wire.native_icon,
            submenu_items: wire
                .submenu_items
                .map(|children| children.into_iter().map(Into::into).collect()),
            about_metadata: wire.about_metadata,
        }
    }
}

// ─── Instance-scoped session state ───────────────────────────────────────────

#[derive(Default)]
struct MenuSessionState {
    retired: AtomicBool,
    session_generation: AtomicU64,
    click_sender: RwLock<Option<Sender<MenuClickEvent>>>,
    open_sender: RwLock<Option<Sender<MenuOpenEvent>>>,
    menubar_visible: RwLock<HashMap<String, bool>>,
    menu_has_content: RwLock<HashMap<String, bool>>,
}

impl MenuSessionState {
    fn is_retired(&self) -> bool {
        self.retired.load(Ordering::Acquire)
    }

    fn mark_retired(&self) {
        self.retired.store(true, Ordering::Release);
    }

    fn ensure_active(&self) -> Result<()> {
        if self.is_retired() {
            return Err(Error::from_reason("Menu session has been destroyed"));
        }
        Ok(())
    }

    fn bind_generation(&self, generation: u64) -> Result<()> {
        if generation == 0 {
            return Err(Error::from_reason(
                "Menu bridge session generation is invalid",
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
                "Menu bridge runtime and plugin state belong to different Ability sessions",
            )),
        }
    }

    fn bind_runtime(&self, bridge: &BridgeRuntime) -> Result<()> {
        if bridge.is_closed() {
            return Err(Error::from_reason("Menu bridge session has been closed"));
        }
        self.bind_generation(bridge.session_generation())?;
        if bridge.is_closed() {
            return Err(Error::from_reason("Menu bridge session has been closed"));
        }
        Ok(())
    }

    fn set_click_sender(&self, sender: Option<Sender<MenuClickEvent>>) -> Result<()> {
        let mut slot = self
            .click_sender
            .write()
            .map_err(|_| Error::from_reason("Menu click sender lock poisoned"))?;
        self.ensure_active()?;
        *slot = sender;
        Ok(())
    }

    fn set_open_sender(&self, sender: Option<Sender<MenuOpenEvent>>) -> Result<()> {
        let mut slot = self
            .open_sender
            .write()
            .map_err(|_| Error::from_reason("Menu open sender lock poisoned"))?;
        self.ensure_active()?;
        *slot = sender;
        Ok(())
    }

    fn emit_click(&self, event: MenuClickEvent) {
        let sender = self
            .click_sender
            .read()
            .ok()
            .and_then(|guard| guard.as_ref().cloned());
        if let Some(sender) = sender {
            if let Err(TrySendError::Full(_)) = sender.try_send(event) {
                openharmony_ability::warn!("[ohos.menu] dropping menu-click event: channel full");
            }
        }
    }

    fn emit_open(&self, event: MenuOpenEvent) {
        let sender = self
            .open_sender
            .read()
            .ok()
            .and_then(|guard| guard.as_ref().cloned());
        if let Some(sender) = sender {
            if let Err(TrySendError::Full(_)) = sender.try_send(event) {
                openharmony_ability::warn!("[ohos.menu] dropping menu-open event: channel full");
            }
        }
    }

    fn record_has_content(&self, window_id: String, has_content: bool) {
        if let Ok(mut cache) = self.menu_has_content.write() {
            if !self.is_retired() {
                cache.insert(window_id, has_content);
            }
        }
    }

    fn record_visible(&self, window_id: String, visible: bool) {
        if let Ok(mut cache) = self.menubar_visible.write() {
            if !self.is_retired() {
                cache.insert(window_id, visible);
            }
        }
    }

    fn is_menubar_visible(&self, window_id: &str) -> bool {
        if self.is_retired() {
            return false;
        }
        let has_content = self
            .menu_has_content
            .read()
            .ok()
            .and_then(|cache| cache.get(window_id).copied())
            .unwrap_or(false);
        if !has_content {
            return false;
        }
        self.menubar_visible
            .read()
            .ok()
            .and_then(|cache| cache.get(window_id).copied())
            .unwrap_or(true)
    }

    fn clear(&self) {
        if let Ok(mut slot) = self.click_sender.write() {
            *slot = None;
        }
        if let Ok(mut slot) = self.open_sender.write() {
            *slot = None;
        }
        if let Ok(mut cache) = self.menubar_visible.write() {
            cache.clear();
        }
        if let Ok(mut cache) = self.menu_has_content.write() {
            cache.clear();
        }
    }
}

// ─── Bridge plugin declaration ────────────────────────────────────────────────

pub struct MenuBridgePlugin {
    state: RwLock<Arc<MenuSessionState>>,
}

impl Default for MenuBridgePlugin {
    fn default() -> Self {
        Self {
            state: RwLock::new(Arc::new(MenuSessionState::default())),
        }
    }
}

impl MenuBridgePlugin {
    pub fn new() -> Self {
        Self::default()
    }

    fn current_state(&self) -> Arc<MenuSessionState> {
        self.state
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }

    /// Replaces the session-scoped menu-click event sender (pass `None` to clear).
    pub fn set_click_sender(
        &self,
        sender: impl Into<Option<Sender<MenuClickEvent>>>,
    ) -> Result<()> {
        self.current_state().set_click_sender(sender.into())
    }

    /// Replaces the session-scoped menu-open event sender (pass `None` to clear).
    pub fn set_open_sender(&self, sender: impl Into<Option<Sender<MenuOpenEvent>>>) -> Result<()> {
        self.current_state().set_open_sender(sender.into())
    }
}

impl BridgePlugin for MenuBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.menu";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::UiContext];

    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        let state = self.current_state();
        match event.name() {
            "menu-click" => {
                let click: MenuClickEvent = event.decode()?;
                state.emit_click(click);
                event.respond(true)
            }
            "menu-open" => {
                let open: MenuOpenEvent = event.decode()?;
                state.emit_open(open);
                event.respond(true)
            }
            other => Err(Error::from_reason(format!(
                "Unsupported ohos.menu main-thread event '{other}'"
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
                std::mem::replace(&mut *guard, Arc::new(MenuSessionState::default()))
            };
            previous.clear();
        }
        Ok(())
    }
}

// ─── Bridge request/response NAPI types ──────────────────────────────────────

#[napi(object)]
struct MenuSetMenubarWireRequest {
    pub items: Vec<MenuItemWire>,
    pub window_id: String,
}

#[derive(Clone, Debug)]
pub struct MenuSetMenubarRequest {
    pub items: Vec<MenuItemData>,
    pub window_id: String,
}

impl BridgeNapiType for MenuSetMenubarRequest {
    const TYPE_NAME: &'static str = "ohos.menu.SetMenubarBytesRequest";

    fn into_bridge_value<'env>(self, env: &'env Env) -> Result<Unknown<'env>> {
        let wire = MenuSetMenubarWireRequest {
            items: self.items.into_iter().map(Into::into).collect(),
            window_id: self.window_id,
        };
        <MenuSetMenubarWireRequest as ToNapiValue>::into_unknown(wire, env)
    }

    fn from_bridge_value(value: Unknown<'_>) -> Result<Self> {
        let wire = <MenuSetMenubarWireRequest as FromNapiValue>::from_unknown(value)?;
        Ok(Self {
            items: wire.items.into_iter().map(Into::into).collect(),
            window_id: wire.window_id,
        })
    }
}

#[napi(object)]
struct MenuPopupWireRequest {
    pub items: Vec<MenuItemWire>,
    pub x: Option<f64>,
    pub y: Option<f64>,
    pub window_id: String,
}

#[derive(Clone, Debug)]
pub struct MenuPopupRequest {
    pub items: Vec<MenuItemData>,
    pub x: Option<f64>,
    pub y: Option<f64>,
    pub window_id: String,
}

impl BridgeNapiType for MenuPopupRequest {
    const TYPE_NAME: &'static str = "ohos.menu.PopupBytesRequest";

    fn into_bridge_value<'env>(self, env: &'env Env) -> Result<Unknown<'env>> {
        let wire = MenuPopupWireRequest {
            items: self.items.into_iter().map(Into::into).collect(),
            x: self.x,
            y: self.y,
            window_id: self.window_id,
        };
        <MenuPopupWireRequest as ToNapiValue>::into_unknown(wire, env)
    }

    fn from_bridge_value(value: Unknown<'_>) -> Result<Self> {
        let wire = <MenuPopupWireRequest as FromNapiValue>::from_unknown(value)?;
        Ok(Self {
            items: wire.items.into_iter().map(Into::into).collect(),
            x: wire.x,
            y: wire.y,
            window_id: wire.window_id,
        })
    }
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct MenuPopupMenubarRequest {
    pub window_id: String,
    pub menu_name: Option<String>,
    pub x: f64,
    pub y: f64,
    /// Inspector ID to restore synchronously when the native popup closes.
    pub restore_focus_id: Option<String>,
}

impl_bridge_napi_type!(MenuPopupMenubarRequest, "ohos.menu.PopupMenubarRequest");

impl MenuPopupMenubarRequest {
    fn validate(&self) -> Result<()> {
        if self.window_id.is_empty()
            || !self.x.is_finite()
            || !self.y.is_finite()
            || self
                .restore_focus_id
                .as_ref()
                .is_some_and(|identifier| identifier.trim().is_empty())
        {
            return Err(Error::from_reason(
                "Invalid application menu window, position or focus target",
            ));
        }
        Ok(())
    }
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct MenuCommandItem {
    pub id: String,
    pub text: String,
    pub enabled: bool,
}

impl_bridge_napi_type!(MenuCommandItem, "ohos.menu.CommandItem");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct MenuPopupCommandsRequest {
    pub window_id: String,
    pub items: Vec<MenuCommandItem>,
    /// Content-local logical coordinates in vp.
    pub x: f64,
    pub y: f64,
    /// Inspector ID to restore synchronously when the native popup closes.
    pub restore_focus_id: Option<String>,
}

impl_bridge_napi_type!(MenuPopupCommandsRequest, "ohos.menu.PopupCommandsRequest");

impl MenuPopupCommandsRequest {
    fn validate(&self) -> Result<()> {
        let mut identifiers = std::collections::HashSet::new();
        if self.window_id.is_empty()
            || !self.x.is_finite()
            || !self.y.is_finite()
            || self.x < 0.0
            || self.y < 0.0
            || self
                .restore_focus_id
                .as_ref()
                .is_some_and(|identifier| identifier.trim().is_empty())
            || self.items.is_empty()
            || self.items.len() > 128
            || self.items.iter().any(|item| {
                item.id.trim().is_empty()
                    || item.text.trim().is_empty()
                    || !identifiers.insert(&item.id)
            })
        {
            return Err(Error::from_reason(
                "Invalid command menu window, items or position",
            ));
        }
        Ok(())
    }
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct MenuSetVisibleRequest {
    pub visible: bool,
    pub window_id: String,
}

impl_bridge_napi_type!(MenuSetVisibleRequest, "ohos.menu.SetVisibleRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct MenuPredefinedRequest {
    pub action: String,
    pub window_id: Option<String>,
}

impl_bridge_napi_type!(MenuPredefinedRequest, "ohos.menu.PredefinedRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct MenuAcknowledgement {
    pub accepted: bool,
}

impl_bridge_napi_type!(MenuAcknowledgement, "ohos.menu.Acknowledgement");

impl MenuAcknowledgement {
    fn ensure(self) -> Result<()> {
        if self.accepted {
            Ok(())
        } else {
            Err(Error::from_reason(
                "Menu plugin rejected the requested operation",
            ))
        }
    }
}

// ─── Inbound event NAPI type ─────────────────────────────────────────────────

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MenuClickEvent {
    pub menu_id: String,
    pub window_id: Option<String>,
}

impl_bridge_napi_type!(MenuClickEvent, "ohos.menu.MenuClickEvent");

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MenuOpenEvent {
    pub window_id: String,
}

impl_bridge_napi_type!(MenuOpenEvent, "ohos.menu.MenuOpenEvent");

// ─── Worker-safe client facade ───────────────────────────────────────────────

/// Worker-safe facade for menu bar and popup menu operations.
///
/// # Thread safety
///
/// All methods are `async` and safe to call from any Rust worker thread or the
/// Chrome_IOThread. **Do not** call these methods (or `block_on` their futures)
/// from an ArkTS/NAPI main-thread callback — that will deadlock the bridge.
#[derive(Clone)]
pub struct MenuClient {
    bridge: BridgeRuntime,
    state: Arc<MenuSessionState>,
}

impl MenuClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        let plugin = app
            .registered_plugin::<MenuBridgePlugin>()?
            .ok_or_else(|| {
                Error::from_reason("MenuBridgePlugin is not registered on this OpenHarmonyApp")
            })?;
        app.with_active_bridge_session(|bridge| Self::from_plugin(bridge, &plugin))
    }

    pub fn from_plugin(bridge: BridgeRuntime, plugin: &MenuBridgePlugin) -> Result<Self> {
        if bridge.is_closed() {
            return Err(Error::from_reason("Menu bridge session has been closed"));
        }
        let state = plugin.current_state();
        state.bind_runtime(&bridge)?;
        Ok(Self { bridge, state })
    }

    /// Returns whether this client is still bound to an active bridge session.
    ///
    /// A client becomes inactive once its session is destroyed: `AbilityDestroyed`
    /// closes the runtime and retires the plugin state. Rebuild the client with
    /// [`MenuClient::new`] once the next Ability session is active.
    pub fn is_active(&self) -> bool {
        self.ensure_active().is_ok()
    }

    fn ensure_active(&self) -> Result<()> {
        if self.bridge.is_closed() {
            return Err(Error::from_reason("Menu bridge session has been closed"));
        }
        self.state.ensure_active()
    }

    /// Replaces the session-scoped menu-click event sender (pass `None` to clear).
    pub fn set_click_sender(
        &self,
        sender: impl Into<Option<Sender<MenuClickEvent>>>,
    ) -> Result<()> {
        self.ensure_active()?;
        self.state.set_click_sender(sender.into())
    }

    /// Replaces the session-scoped menu-open event sender (pass `None` to clear).
    pub fn set_open_sender(&self, sender: impl Into<Option<Sender<MenuOpenEvent>>>) -> Result<()> {
        self.ensure_active()?;
        self.state.set_open_sender(sender.into())
    }

    async fn call<Request, Response>(&self, action: &str, request: Request) -> Result<Response>
    where
        Request: BridgeNapiType,
        Response: BridgeNapiType,
    {
        self.ensure_active()?;
        self.bridge
            .call_async::<MenuBridgePlugin, Request, Response>(
                action,
                request,
                BridgeCallOptions::default(),
            )
            .await
    }

    /// Sets the structured menu bar items for a window.
    pub async fn set_menubar(&self, request: MenuSetMenubarRequest) -> Result<()> {
        let window_id = request.window_id.clone();
        let has_content = !request.items.is_empty();
        self.call::<MenuSetMenubarRequest, MenuAcknowledgement>("set-menubar-items", request)
            .await?
            .ensure()?;
        self.state.record_has_content(window_id, has_content);
        Ok(())
    }

    /// Convenience wrapper: sets structured menu bar items for a window.
    pub async fn set_menubar_items(
        &self,
        items: Vec<MenuItemData>,
        window_id: String,
    ) -> Result<()> {
        self.set_menubar(MenuSetMenubarRequest { items, window_id })
            .await
    }

    /// Pops up a structured context menu at the given coordinates.
    pub async fn popup(&self, request: MenuPopupRequest) -> Result<()> {
        self.call::<MenuPopupRequest, MenuAcknowledgement>("popup-items", request)
            .await?
            .ensure()
    }

    /// Opens native command items; selections use the existing menu-click event.
    pub async fn popup_commands(&self, request: MenuPopupCommandsRequest) -> Result<()> {
        request.validate()?;
        self.call::<MenuPopupCommandsRequest, MenuAcknowledgement>("popup-commands", request)
            .await?
            .ensure()
    }

    /// Opens the published application menu, or one named submenu, at content-local vp coordinates.
    pub async fn popup_menubar(&self, request: MenuPopupMenubarRequest) -> Result<()> {
        request.validate()?;
        self.call::<MenuPopupMenubarRequest, MenuAcknowledgement>("popup-menubar", request)
            .await?
            .ensure()
    }

    /// Sets the menu bar visibility for a window.
    pub async fn set_menubar_visible(&self, request: MenuSetVisibleRequest) -> Result<()> {
        let window_id = request.window_id.clone();
        let visible = request.visible;
        self.call::<MenuSetVisibleRequest, MenuAcknowledgement>("set-menubar-visible", request)
            .await?
            .ensure()?;
        self.state.record_visible(window_id, visible);
        Ok(())
    }

    /// Returns whether the menu bar is visible for a window.
    ///
    /// Synchronous: reads this session's per-window visibility and content caches.
    /// Defaults to `false` when unset and clears on `AbilityDestroyed`.
    pub fn is_menubar_visible(&self, window_id: &str) -> bool {
        if self.bridge.is_closed() {
            return false;
        }
        self.state.is_menubar_visible(window_id)
    }

    /// Executes a predefined action (copy/cut/paste/quit/minimize/...).
    pub async fn execute_predefined(&self, request: MenuPredefinedRequest) -> Result<()> {
        self.call::<MenuPredefinedRequest, MenuAcknowledgement>("execute-predefined", request)
            .await?
            .ensure()
    }
}

/// Extension trait providing the `menu()` client on `OpenHarmonyApp`.
pub trait MenuExt {
    fn menu(&self) -> Result<MenuClient>;
}

impl MenuExt for OpenHarmonyApp {
    fn menu(&self) -> Result<MenuClient> {
        MenuClient::new(self)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn command_menu_contract_and_validation() {
        assert_eq!(
            <MenuCommandItem as BridgeNapiType>::TYPE_NAME,
            "ohos.menu.CommandItem"
        );
        assert_eq!(
            <MenuPopupCommandsRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.menu.PopupCommandsRequest"
        );
        let mut request = MenuPopupCommandsRequest {
            window_id: "7".into(),
            items: vec![MenuCommandItem {
                id: "close".into(),
                text: "Close".into(),
                enabled: true,
            }],
            x: 10.0,
            y: 20.0,
            restore_focus_id: None,
        };
        assert!(request.validate().is_ok());
        request.restore_focus_id = Some("render-surface".into());
        assert!(request.validate().is_ok());
        request.restore_focus_id = Some(" ".into());
        assert!(request.validate().is_err());
        request.restore_focus_id = None;
        request.items.push(request.items[0].clone());
        assert!(request.validate().is_err());
        request.items.pop();
        request.x = f64::NAN;
        assert!(request.validate().is_err());
        request.x = -1.0;
        assert!(request.validate().is_err());
        request.x = 0.0;
        request.items[0].text = " ".into();
        assert!(request.validate().is_err());
        request.items.clear();
        assert!(request.validate().is_err());
    }

    #[test]
    fn application_menu_validates_optional_focus_target() {
        let mut request = MenuPopupMenubarRequest {
            window_id: "main".into(),
            menu_name: None,
            x: 10.0,
            y: 20.0,
            restore_focus_id: None,
        };
        assert!(request.validate().is_ok());
        request.restore_focus_id = Some("render-surface".into());
        assert!(request.validate().is_ok());
        request.restore_focus_id = Some(" ".into());
        assert!(request.validate().is_err());
        request.restore_focus_id = None;
        request.x = f64::NAN;
        assert!(request.validate().is_err());
    }

    #[test]
    fn menu_plugin_targets_ui_context() {
        assert_eq!(MenuBridgePlugin::ID, "ohos.menu");
        assert_eq!(
            MenuBridgePlugin::REQUIRED_CONTEXTS,
            &[BridgeContextRequirement::UiContext]
        );
    }

    #[test]
    fn request_type_names_are_stable() {
        assert_eq!(
            <MenuSetMenubarRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.menu.SetMenubarBytesRequest"
        );
        assert_eq!(
            <MenuPopupRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.menu.PopupBytesRequest"
        );
        assert_eq!(
            <MenuPopupMenubarRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.menu.PopupMenubarRequest"
        );
        assert_eq!(
            <MenuSetVisibleRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.menu.SetVisibleRequest"
        );
        assert_eq!(
            <MenuPredefinedRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.menu.PredefinedRequest"
        );
        assert_eq!(
            <MenuAcknowledgement as BridgeNapiType>::TYPE_NAME,
            "ohos.menu.Acknowledgement"
        );
        assert_eq!(
            <MenuClickEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.menu.MenuClickEvent"
        );
        assert_eq!(
            <MenuOpenEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.menu.MenuOpenEvent"
        );
    }

    #[test]
    fn instance_scoped_senders_and_visibility_clear_on_ability_destroy() {
        let plugin_a = MenuBridgePlugin::new();
        let plugin_b = MenuBridgePlugin::new();
        let session_a1 = plugin_a.current_state();

        // Visibility defaults to false when unset.
        assert!(!session_a1.is_menubar_visible("main"));

        let (click_tx_a, click_rx_a) = crossbeam_channel::unbounded::<MenuClickEvent>();
        let (open_tx_a, open_rx_a) = crossbeam_channel::unbounded::<MenuOpenEvent>();
        let (click_tx_b, click_rx_b) = crossbeam_channel::unbounded::<MenuClickEvent>();
        plugin_a.set_click_sender(click_tx_a).unwrap();
        plugin_a.set_open_sender(open_tx_a).unwrap();
        plugin_b.set_click_sender(click_tx_b).unwrap();

        let click = MenuClickEvent {
            menu_id: "file.open".to_string(),
            window_id: Some("2".to_string()),
        };
        session_a1.emit_click(click.clone());
        session_a1.emit_open(MenuOpenEvent {
            window_id: "2".to_string(),
        });
        assert_eq!(click_rx_a.try_recv().unwrap(), click);
        assert_eq!(
            open_rx_a.try_recv().unwrap(),
            MenuOpenEvent {
                window_id: "2".to_string()
            }
        );
        assert!(click_rx_b.try_recv().is_err());

        session_a1.record_has_content("main".to_string(), true);
        assert!(session_a1.is_menubar_visible("main"));
        session_a1.record_visible("main".to_string(), false);
        assert!(!session_a1.is_menubar_visible("main"));
        session_a1.record_visible("main".to_string(), true);
        assert!(session_a1.is_menubar_visible("main"));
        assert!(!plugin_b.current_state().is_menubar_visible("main"));

        plugin_a
            .on_lifecycle(&PluginLifecycleEvent::AbilityDestroyed)
            .unwrap();
        assert!(!session_a1.is_menubar_visible("main"));
        assert!(matches!(
            click_rx_a.try_recv(),
            Err(crossbeam_channel::TryRecvError::Disconnected)
        ));
        assert!(matches!(
            open_rx_a.try_recv(),
            Err(crossbeam_channel::TryRecvError::Disconnected)
        ));

        // Retained state from the destroyed session cannot overwrite the next Ability session.
        let session_a2 = plugin_a.current_state();
        assert!(!Arc::ptr_eq(&session_a1, &session_a2));
        let (tx_stale, _rx_stale) = crossbeam_channel::unbounded::<MenuClickEvent>();
        assert!(session_a1.set_click_sender(Some(tx_stale)).is_err());
        let (tx_new, rx_new) = crossbeam_channel::unbounded::<MenuClickEvent>();
        plugin_a.set_click_sender(tx_new).unwrap();
        assert!(session_a1.set_click_sender(None).is_err());
        session_a2.emit_click(click.clone());
        assert_eq!(rx_new.try_recv().unwrap(), click);
    }

    #[test]
    fn emit_is_nonblocking_when_bounded_channel_is_full() {
        let plugin = MenuBridgePlugin::new();
        let (click_tx, click_rx) = crossbeam_channel::bounded::<MenuClickEvent>(1);
        let (open_tx, open_rx) = crossbeam_channel::bounded::<MenuOpenEvent>(0);
        plugin.set_click_sender(click_tx).unwrap();
        plugin.set_open_sender(open_tx).unwrap();

        let state = plugin.current_state();
        state.emit_click(MenuClickEvent {
            menu_id: "first".to_string(),
            window_id: None,
        });
        state.emit_click(MenuClickEvent {
            menu_id: "dropped".to_string(),
            window_id: None,
        });
        state.emit_open(MenuOpenEvent {
            window_id: "0".to_string(),
        });

        assert_eq!(click_rx.try_recv().unwrap().menu_id, "first");
        assert!(click_rx.try_recv().is_err());
        assert!(open_rx.try_recv().is_err());
    }

    #[test]
    fn menu_item_requests_carry_typed_items() {
        let meta = AboutMetadataData {
            name: Some("App".to_string()),
            version: Some("2.0".to_string()),
            short_version: Some("2".to_string()),
            authors: Some(vec!["A".to_string(), "B".to_string()]),
            comments: Some("test".to_string()),
            copyright: Some("C".to_string()),
            license: Some("MIT".to_string()),
            website: Some("https://example.com".to_string()),
        };
        let item = MenuItemData {
            id: "item1".to_string(),
            item_type: "item".to_string(),
            text: Some("Open".to_string()),
            enabled: Some(true),
            accelerator: Some("Ctrl+O".to_string()),
            accelerator_display_only: Some(true),
            predefined_type: None,
            checked: None,
            icon: Some(vec![0x89, b'P', b'N', b'G']),
            native_icon: None,
            submenu_items: None,
            about_metadata: Some(meta.clone()),
        };
        let menubar_req = MenuSetMenubarRequest {
            items: vec![item.clone()],
            window_id: "main".to_string(),
        };
        assert_eq!(menubar_req.items.len(), 1);
        assert_eq!(menubar_req.items[0], item);
        assert_eq!(menubar_req.items[0].about_metadata, Some(meta));

        let popup_req = MenuPopupRequest {
            items: vec![item],
            x: Some(12.0),
            y: Some(24.0),
            window_id: "main".to_string(),
        };
        assert_eq!(popup_req.items.len(), 1);
        assert_eq!(popup_req.x, Some(12.0));
        assert_eq!(popup_req.y, Some(24.0));
    }

    #[test]
    fn session_state_enforces_single_bridge_generation() {
        let plugin = MenuBridgePlugin::new();
        let state_1 = plugin.current_state();
        assert!(state_1.bind_generation(0).is_err());
        assert!(state_1.bind_generation(7).is_ok());
        assert!(state_1.bind_generation(7).is_ok());
        assert!(state_1.bind_generation(8).is_err());

        plugin
            .on_lifecycle(&PluginLifecycleEvent::AbilityDestroyed)
            .unwrap();
        assert!(state_1.bind_generation(7).is_err());
        let state_2 = plugin.current_state();
        assert!(state_2.bind_generation(8).is_ok());
        assert!(state_2.bind_generation(7).is_err());
    }
}
