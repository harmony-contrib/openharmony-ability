//! Status bar (tray icon) bridge plugin facade for openharmony-ability.
//!
//! Provides `StatusBarBridgePlugin` (ID = `ohos.statusbar`, Mode = `AsyncBridge`,
//! REQUIRED_CONTEXTS = `[Ability]`) and the `StatusBarClient` worker-safe facade.
//!
//! Inbound icon/menu click senders are instance-scoped on [`StatusBarBridgePlugin`]
//! and cleared on `AbilityDestroyed`.

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, RwLock};

use crossbeam_channel::{unbounded, Receiver, Sender, TrySendError};
use napi_derive_ohos::napi;
use napi_ohos::bindgen_prelude::{FromNapiValue, ToNapiValue, Uint8Array, Unknown};
use napi_ohos::{Env, Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement,
    BridgeMainThreadEvent, BridgeNapiType, BridgePlugin, BridgeRuntime, OpenHarmonyApp,
    PluginLifecycleEvent,
};
pub use openharmony_ability_plugin_menu::AboutMetadataData;

// ─── Builder & Named N-API wire types (Send + Sync, zero JSON) ──────────────

#[derive(Default, Clone, Debug, PartialEq, Eq)]
pub struct StatusBarItem {
    pub icons: StatusBarIcon,
    pub quick_operation: QuickOperation,
    pub status_bar_group_menu: Option<Vec<Vec<StatusBarMenuItem>>>,
    pub hover_tips: Option<String>,
}

#[derive(Default, Clone, Debug, PartialEq, Eq)]
pub struct StatusBarIcon {
    pub white: Option<Vec<u8>>,
    pub black: Option<Vec<u8>>,
    pub size: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct QuickOperation {
    pub ability_name: String,
    pub title: String,
    pub height: u32,
    pub module_name: Option<String>,
    pub loading_status: Option<bool>,
}

impl Default for QuickOperation {
    fn default() -> Self {
        Self {
            ability_name: "EntryAbility".to_string(),
            title: "App".to_string(),
            height: 200,
            module_name: Some("entry".to_string()),
            loading_status: None,
        }
    }
}

#[napi(object)]
#[derive(Default, Clone, Debug, PartialEq, Eq)]
pub struct StatusBarMenuAction {
    pub ability_name: String,
    pub module_name: Option<String>,
    pub menu_code: Option<String>,
    pub notify_only: Option<bool>,
}

#[derive(Default, Clone, Debug, PartialEq, Eq)]
pub struct StatusBarMenuItemOptions {
    pub selected: Option<bool>,
    pub icon_rgba: Option<Vec<u8>>,
    pub icon_width: Option<u32>,
    pub icon_height: Option<u32>,
}

#[derive(Default, Clone, Debug, PartialEq, Eq)]
pub struct StatusBarSubMenuItem {
    pub sub_title: String,
    pub menu_code: Option<String>,
    pub menu_action: StatusBarMenuAction,
    pub options: Option<StatusBarMenuItemOptions>,
}

#[derive(Default, Clone, Debug, PartialEq, Eq)]
pub struct StatusBarMenuItem {
    pub title: String,
    pub menu_code: Option<String>,
    pub sub_menu: Option<Vec<StatusBarSubMenuItem>>,
    pub menu_action: Option<StatusBarMenuAction>,
    pub options: Option<StatusBarMenuItemOptions>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StatusBarClickEvent {
    IconClick { click_type: String },
    MenuClick { menu_code: String },
}

// ─── Instance-scoped session state ───────────────────────────────────────────

#[derive(Default)]
struct StatusBarSessionState {
    retired: AtomicBool,
    session_generation: AtomicU64,
    event_sender: RwLock<Option<Sender<StatusBarClickEvent>>>,
}

impl StatusBarSessionState {
    fn is_retired(&self) -> bool {
        self.retired.load(Ordering::Acquire)
    }

    fn mark_retired(&self) {
        self.retired.store(true, Ordering::Release);
    }

    fn ensure_active(&self) -> Result<()> {
        if self.is_retired() {
            return Err(Error::from_reason("StatusBar session has been destroyed"));
        }
        Ok(())
    }

    fn bind_generation(&self, generation: u64) -> Result<()> {
        if generation == 0 {
            return Err(Error::from_reason(
                "StatusBar bridge session generation is invalid",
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
                "StatusBar bridge runtime and plugin state belong to different Ability sessions",
            )),
        }
    }

    fn bind_runtime(&self, bridge: &BridgeRuntime) -> Result<()> {
        if bridge.is_closed() {
            return Err(Error::from_reason(
                "StatusBar bridge session has been closed",
            ));
        }
        self.bind_generation(bridge.session_generation())?;
        if bridge.is_closed() {
            return Err(Error::from_reason(
                "StatusBar bridge session has been closed",
            ));
        }
        Ok(())
    }

    fn set_event_sender(&self, sender: Option<Sender<StatusBarClickEvent>>) -> Result<()> {
        let mut slot = self
            .event_sender
            .write()
            .map_err(|_| Error::from_reason("StatusBar event sender lock poisoned"))?;
        self.ensure_active()?;
        *slot = sender;
        Ok(())
    }

    fn subscribe_events(&self) -> Result<Receiver<StatusBarClickEvent>> {
        let (tx, rx) = unbounded();
        self.set_event_sender(Some(tx))?;
        Ok(rx)
    }

    fn emit(&self, event: StatusBarClickEvent) {
        let sender = self
            .event_sender
            .read()
            .ok()
            .and_then(|guard| guard.as_ref().cloned());
        if let Some(sender) = sender {
            if let Err(TrySendError::Full(_)) = sender.try_send(event) {
                openharmony_ability::warn!(
                    "[ohos.statusbar] dropping statusbar click event: channel full"
                );
            }
        }
    }

    fn clear(&self) {
        if let Ok(mut slot) = self.event_sender.write() {
            *slot = None;
        }
    }
}

// ─── Bridge plugin declaration ────────────────────────────────────────────────

pub struct StatusBarBridgePlugin {
    state: RwLock<Arc<StatusBarSessionState>>,
}

impl Default for StatusBarBridgePlugin {
    fn default() -> Self {
        Self {
            state: RwLock::new(Arc::new(StatusBarSessionState::default())),
        }
    }
}

impl StatusBarBridgePlugin {
    pub fn new() -> Self {
        Self::default()
    }

    fn current_state(&self) -> Arc<StatusBarSessionState> {
        self.state
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }

    /// Replaces the session-scoped icon/menu click event sender (pass `None` to clear).
    pub fn set_event_sender(
        &self,
        sender: impl Into<Option<Sender<StatusBarClickEvent>>>,
    ) -> Result<()> {
        self.current_state().set_event_sender(sender.into())
    }

    /// Installs a fresh session-scoped event channel and returns its receiver.
    pub fn subscribe_events(&self) -> Result<Receiver<StatusBarClickEvent>> {
        self.current_state().subscribe_events()
    }
}

impl BridgePlugin for StatusBarBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.statusbar";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::Ability];

    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        let state = self.current_state();
        match event.name() {
            "icon-click" => {
                let click: StatusBarIconClickEvent = event.decode()?;
                state.emit(StatusBarClickEvent::IconClick {
                    click_type: click.click_type,
                });
                event.respond(true)
            }
            "menu-click" => {
                let click: StatusBarMenuClickEvent = event.decode()?;
                state.emit(StatusBarClickEvent::MenuClick {
                    menu_code: click.menu_code,
                });
                event.respond(true)
            }
            other => Err(Error::from_reason(format!(
                "Unsupported ohos.statusbar main-thread event '{other}'"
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
                std::mem::replace(&mut *guard, Arc::new(StatusBarSessionState::default()))
            };
            previous.clear();
        }
        Ok(())
    }
}

// ─── Bridge request/response NAPI types ──────────────────────────────────────

#[napi(object)]
struct StatusBarMenuItemOptionsWire {
    pub selected: Option<bool>,
    pub icon_rgba: Option<Uint8Array>,
    pub icon_width: Option<u32>,
    pub icon_height: Option<u32>,
}

#[napi(object)]
struct StatusBarSubMenuItemWire {
    pub sub_title: String,
    pub menu_code: Option<String>,
    pub menu_action: StatusBarMenuAction,
    pub options: Option<StatusBarMenuItemOptionsWire>,
}

#[napi(object)]
struct StatusBarMenuItemWire {
    pub title: String,
    pub menu_code: Option<String>,
    pub sub_menu: Option<Vec<StatusBarSubMenuItemWire>>,
    pub menu_action: Option<StatusBarMenuAction>,
    pub options: Option<StatusBarMenuItemOptionsWire>,
}

impl From<StatusBarMenuItemOptions> for StatusBarMenuItemOptionsWire {
    fn from(options: StatusBarMenuItemOptions) -> Self {
        Self {
            selected: options.selected,
            icon_rgba: options.icon_rgba.map(Uint8Array::new),
            icon_width: options.icon_width,
            icon_height: options.icon_height,
        }
    }
}

impl From<StatusBarMenuItemOptionsWire> for StatusBarMenuItemOptions {
    fn from(wire: StatusBarMenuItemOptionsWire) -> Self {
        Self {
            selected: wire.selected,
            icon_rgba: wire.icon_rgba.map(|bytes| bytes.as_ref().to_vec()),
            icon_width: wire.icon_width,
            icon_height: wire.icon_height,
        }
    }
}

impl From<StatusBarSubMenuItem> for StatusBarSubMenuItemWire {
    fn from(sub: StatusBarSubMenuItem) -> Self {
        Self {
            sub_title: sub.sub_title,
            menu_code: sub.menu_code,
            menu_action: sub.menu_action,
            options: sub.options.map(Into::into),
        }
    }
}

impl From<StatusBarSubMenuItemWire> for StatusBarSubMenuItem {
    fn from(wire: StatusBarSubMenuItemWire) -> Self {
        Self {
            sub_title: wire.sub_title,
            menu_code: wire.menu_code,
            menu_action: wire.menu_action,
            options: wire.options.map(Into::into),
        }
    }
}

impl From<StatusBarMenuItem> for StatusBarMenuItemWire {
    fn from(item: StatusBarMenuItem) -> Self {
        Self {
            title: item.title,
            menu_code: item.menu_code,
            sub_menu: item
                .sub_menu
                .map(|items| items.into_iter().map(Into::into).collect()),
            menu_action: item.menu_action,
            options: item.options.map(Into::into),
        }
    }
}

impl From<StatusBarMenuItemWire> for StatusBarMenuItem {
    fn from(wire: StatusBarMenuItemWire) -> Self {
        Self {
            title: wire.title,
            menu_code: wire.menu_code,
            sub_menu: wire
                .sub_menu
                .map(|items| items.into_iter().map(Into::into).collect()),
            menu_action: wire.menu_action,
            options: wire.options.map(Into::into),
        }
    }
}

#[napi(object)]
struct StatusBarAddWireRequest {
    pub white_icon: Option<Uint8Array>,
    pub black_icon: Option<Uint8Array>,
    pub icon_size: u32,
    pub ability_name: String,
    pub title: String,
    pub height: u32,
    pub module_name: Option<String>,
    pub loading_status: Option<bool>,
    pub menu_groups: Option<Vec<Vec<StatusBarMenuItemWire>>>,
    pub hover_tips: Option<String>,
}

#[derive(Clone, Debug)]
pub struct StatusBarAddRequest {
    /// RGBA pixels for the white (light-background) icon. When only one of
    /// `white_icon` / `black_icon` is provided, the other variant is filled
    /// with the same pixels (the ArkTS plugin falls back to the provided
    /// variant). At least one variant is required.
    pub white_icon: Option<Vec<u8>>,
    /// RGBA pixels for the black (template/dark-background) icon. When only
    /// one of `white_icon` / `black_icon` is provided, the other variant is
    /// filled with the same pixels. At least one variant is required.
    pub black_icon: Option<Vec<u8>>,
    pub icon_size: u32,
    pub ability_name: String,
    pub title: String,
    pub height: u32,
    pub module_name: Option<String>,
    pub loading_status: Option<bool>,
    /// Structured grouped context menu items. None = no menu.
    pub menu_groups: Option<Vec<Vec<StatusBarMenuItem>>>,
    pub hover_tips: Option<String>,
}

impl BridgeNapiType for StatusBarAddRequest {
    const TYPE_NAME: &'static str = "ohos.statusbar.AddMenuItemsRequest";

    fn into_bridge_value<'env>(self, env: &'env Env) -> Result<Unknown<'env>> {
        let wire = StatusBarAddWireRequest {
            white_icon: self.white_icon.map(Uint8Array::new),
            black_icon: self.black_icon.map(Uint8Array::new),
            icon_size: self.icon_size,
            ability_name: self.ability_name,
            title: self.title,
            height: self.height,
            module_name: self.module_name,
            loading_status: self.loading_status,
            menu_groups: self.menu_groups.map(|groups| {
                groups
                    .into_iter()
                    .map(|group| group.into_iter().map(Into::into).collect())
                    .collect()
            }),
            hover_tips: self.hover_tips,
        };
        <StatusBarAddWireRequest as ToNapiValue>::into_unknown(wire, env)
    }

    fn from_bridge_value(value: Unknown<'_>) -> Result<Self> {
        let wire = <StatusBarAddWireRequest as FromNapiValue>::from_unknown(value)?;
        Ok(Self {
            white_icon: wire.white_icon.map(|bytes| bytes.as_ref().to_vec()),
            black_icon: wire.black_icon.map(|bytes| bytes.as_ref().to_vec()),
            icon_size: wire.icon_size,
            ability_name: wire.ability_name,
            title: wire.title,
            height: wire.height,
            module_name: wire.module_name,
            loading_status: wire.loading_status,
            menu_groups: wire.menu_groups.map(|groups| {
                groups
                    .into_iter()
                    .map(|group| group.into_iter().map(Into::into).collect())
                    .collect()
            }),
            hover_tips: wire.hover_tips,
        })
    }
}

impl From<&StatusBarItem> for StatusBarAddRequest {
    fn from(item: &StatusBarItem) -> Self {
        Self {
            white_icon: item.icons.white.clone(),
            black_icon: item.icons.black.clone(),
            icon_size: item.icons.size,
            ability_name: item.quick_operation.ability_name.clone(),
            title: item.quick_operation.title.clone(),
            height: item.quick_operation.height,
            module_name: item.quick_operation.module_name.clone(),
            loading_status: item.quick_operation.loading_status,
            menu_groups: item.status_bar_group_menu.clone(),
            hover_tips: item.hover_tips.clone(),
        }
    }
}

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct StatusBarRemoveRequest {}

impl_bridge_napi_type!(StatusBarRemoveRequest, "ohos.statusbar.RemoveRequest");

#[napi(object)]
struct StatusBarUpdateIconWireRequest {
    pub white_icon: Option<Uint8Array>,
    pub black_icon: Option<Uint8Array>,
    pub icon_size: u32,
}

#[derive(Clone, Debug)]
pub struct StatusBarUpdateIconRequest {
    /// RGBA pixels for the white (light-background) icon. When only one of
    /// `white_icon` / `black_icon` is provided, the other variant is filled
    /// with the same pixels. At least one variant is required.
    pub white_icon: Option<Vec<u8>>,
    /// RGBA pixels for the black (template/dark-background) icon. When only
    /// one of `white_icon` / `black_icon` is provided, the other variant is
    /// filled with the same pixels. At least one variant is required.
    pub black_icon: Option<Vec<u8>>,
    pub icon_size: u32,
}

impl BridgeNapiType for StatusBarUpdateIconRequest {
    const TYPE_NAME: &'static str = "ohos.statusbar.UpdateIconBytesRequest";

    fn into_bridge_value<'env>(self, env: &'env Env) -> Result<Unknown<'env>> {
        let wire = StatusBarUpdateIconWireRequest {
            white_icon: self.white_icon.map(Uint8Array::new),
            black_icon: self.black_icon.map(Uint8Array::new),
            icon_size: self.icon_size,
        };
        <StatusBarUpdateIconWireRequest as ToNapiValue>::into_unknown(wire, env)
    }

    fn from_bridge_value(value: Unknown<'_>) -> Result<Self> {
        let wire = <StatusBarUpdateIconWireRequest as FromNapiValue>::from_unknown(value)?;
        Ok(Self {
            white_icon: wire.white_icon.map(|bytes| bytes.as_ref().to_vec()),
            black_icon: wire.black_icon.map(|bytes| bytes.as_ref().to_vec()),
            icon_size: wire.icon_size,
        })
    }
}

impl From<StatusBarIcon> for StatusBarUpdateIconRequest {
    fn from(icon: StatusBarIcon) -> Self {
        Self {
            white_icon: icon.white,
            black_icon: icon.black,
            icon_size: icon.size,
        }
    }
}

#[napi(object)]
struct StatusBarUpdateMenuWireRequest {
    pub menu_groups: Vec<Vec<StatusBarMenuItemWire>>,
}

#[derive(Clone, Debug)]
pub struct StatusBarUpdateMenuRequest {
    /// Structured grouped context menu items. Empty clears the menu.
    pub menu_groups: Vec<Vec<StatusBarMenuItem>>,
}

impl BridgeNapiType for StatusBarUpdateMenuRequest {
    const TYPE_NAME: &'static str = "ohos.statusbar.UpdateMenuGroupsRequest";

    fn into_bridge_value<'env>(self, env: &'env Env) -> Result<Unknown<'env>> {
        let wire = StatusBarUpdateMenuWireRequest {
            menu_groups: self
                .menu_groups
                .into_iter()
                .map(|group| group.into_iter().map(Into::into).collect())
                .collect(),
        };
        <StatusBarUpdateMenuWireRequest as ToNapiValue>::into_unknown(wire, env)
    }

    fn from_bridge_value(value: Unknown<'_>) -> Result<Self> {
        let wire = <StatusBarUpdateMenuWireRequest as FromNapiValue>::from_unknown(value)?;
        Ok(Self {
            menu_groups: wire
                .menu_groups
                .into_iter()
                .map(|group| group.into_iter().map(Into::into).collect())
                .collect(),
        })
    }
}

impl From<&Vec<Vec<StatusBarMenuItem>>> for StatusBarUpdateMenuRequest {
    fn from(menus: &Vec<Vec<StatusBarMenuItem>>) -> Self {
        Self {
            menu_groups: menus.clone(),
        }
    }
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct StatusBarUpdateTipsRequest {
    pub tips: String,
}

impl_bridge_napi_type!(
    StatusBarUpdateTipsRequest,
    "ohos.statusbar.UpdateTipsRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct StatusBarPredefinedRequest {
    pub action: String,
    /// Metadata for the `about` action; ignored by every other action.
    #[napi(js_name = "aboutMetadata")]
    pub about_metadata: Option<AboutMetadataData>,
}

impl_bridge_napi_type!(
    StatusBarPredefinedRequest,
    "ohos.statusbar.PredefinedRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct StatusBarAcknowledgement {
    pub accepted: bool,
}

impl_bridge_napi_type!(StatusBarAcknowledgement, "ohos.statusbar.Acknowledgement");

impl StatusBarAcknowledgement {
    fn ensure(self) -> Result<()> {
        if self.accepted {
            Ok(())
        } else {
            Err(Error::from_reason(
                "StatusBar plugin rejected the requested operation",
            ))
        }
    }
}

// ─── Inbound event NAPI types ────────────────────────────────────────────────

#[napi(object)]
#[derive(Clone, Debug)]
pub struct StatusBarIconClickEvent {
    /// "leftClick" or "rightClick"
    pub click_type: String,
}

impl_bridge_napi_type!(StatusBarIconClickEvent, "ohos.statusbar.IconClickEvent");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct StatusBarMenuClickEvent {
    pub menu_code: String,
}

impl_bridge_napi_type!(StatusBarMenuClickEvent, "ohos.statusbar.MenuClickEvent");

// ─── Worker-safe client facade ───────────────────────────────────────────────

/// Worker-safe facade for status bar (tray icon) operations.
///
/// # Thread safety
///
/// All methods are `async` and safe to call from any Rust worker thread or the
/// Chrome_IOThread. **Do not** call these methods (or `block_on` their futures)
/// from an ArkTS/NAPI main-thread callback — that will deadlock the bridge.
#[derive(Clone)]
pub struct StatusBarClient {
    bridge: BridgeRuntime,
    state: Arc<StatusBarSessionState>,
}

impl StatusBarClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        let plugin = app
            .registered_plugin::<StatusBarBridgePlugin>()?
            .ok_or_else(|| {
                Error::from_reason("StatusBarBridgePlugin is not registered on this OpenHarmonyApp")
            })?;
        app.with_active_bridge_session(|bridge| Self::from_plugin(bridge, &plugin))
    }

    pub fn from_plugin(bridge: BridgeRuntime, plugin: &StatusBarBridgePlugin) -> Result<Self> {
        if bridge.is_closed() {
            return Err(Error::from_reason(
                "StatusBar bridge session has been closed",
            ));
        }
        let state = plugin.current_state();
        state.bind_runtime(&bridge)?;
        Ok(Self { bridge, state })
    }

    /// Returns whether this client is still bound to an active bridge session.
    ///
    /// A client becomes inactive once its session is destroyed: `AbilityDestroyed`
    /// closes the runtime and retires the plugin state. Rebuild the client with
    /// [`StatusBarClient::new`] once the next Ability session is active.
    pub fn is_active(&self) -> bool {
        self.ensure_active().is_ok()
    }

    fn ensure_active(&self) -> Result<()> {
        if self.bridge.is_closed() {
            return Err(Error::from_reason(
                "StatusBar bridge session has been closed",
            ));
        }
        self.state.ensure_active()
    }

    /// Replaces the session-scoped icon/menu click event sender (pass `None` to clear).
    pub fn set_event_sender(
        &self,
        sender: impl Into<Option<Sender<StatusBarClickEvent>>>,
    ) -> Result<()> {
        self.ensure_active()?;
        self.state.set_event_sender(sender.into())
    }

    /// Installs a fresh session-scoped event channel and returns its receiver.
    pub fn subscribe_events(&self) -> Result<Receiver<StatusBarClickEvent>> {
        self.ensure_active()?;
        self.state.subscribe_events()
    }

    async fn call<Request, Response>(&self, action: &str, request: Request) -> Result<Response>
    where
        Request: BridgeNapiType,
        Response: BridgeNapiType,
    {
        self.ensure_active()?;
        self.bridge
            .call_async::<StatusBarBridgePlugin, Request, Response>(
                action,
                request,
                BridgeCallOptions::default(),
            )
            .await
    }

    /// Creates the tray icon (icon RGBA + quick operation + structured menu + hover tips).
    pub async fn add(&self, request: StatusBarAddRequest) -> Result<()> {
        self.call::<StatusBarAddRequest, StatusBarAcknowledgement>("add-items", request)
            .await?
            .ensure()
    }

    /// Removes the tray icon.
    pub async fn remove(&self, request: StatusBarRemoveRequest) -> Result<()> {
        self.call::<StatusBarRemoveRequest, StatusBarAcknowledgement>("remove", request)
            .await?
            .ensure()
    }

    /// Updates the tray icon RGBA pixels.
    pub async fn update_icon(&self, request: StatusBarUpdateIconRequest) -> Result<()> {
        self.call::<StatusBarUpdateIconRequest, StatusBarAcknowledgement>("update-icon", request)
            .await?
            .ensure()
    }

    /// Updates the structured tray menu groups.
    pub async fn update_menu(&self, request: StatusBarUpdateMenuRequest) -> Result<()> {
        self.call::<StatusBarUpdateMenuRequest, StatusBarAcknowledgement>(
            "update-menu-items",
            request,
        )
        .await?
        .ensure()
    }

    /// Updates the hover tips text.
    pub async fn update_tips(&self, request: StatusBarUpdateTipsRequest) -> Result<()> {
        self.call::<StatusBarUpdateTipsRequest, StatusBarAcknowledgement>("update-tips", request)
            .await?
            .ensure()
    }

    /// Executes a predefined action (copy/cut/paste/quit/minimize/...).
    pub async fn execute_predefined(&self, request: StatusBarPredefinedRequest) -> Result<()> {
        self.call::<StatusBarPredefinedRequest, StatusBarAcknowledgement>(
            "execute-predefined",
            request,
        )
        .await?
        .ensure()
    }
}

/// Extension trait providing the `statusbar()` client on `OpenHarmonyApp`.
pub trait StatusBarExt {
    fn statusbar(&self) -> Result<StatusBarClient>;
}

impl StatusBarExt for OpenHarmonyApp {
    fn statusbar(&self) -> Result<StatusBarClient> {
        StatusBarClient::new(self)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn statusbar_types_are_send_and_sync() {
        fn assert_send_sync<T: Send + Sync>() {}
        assert_send_sync::<StatusBarItem>();
        assert_send_sync::<StatusBarIcon>();
        assert_send_sync::<StatusBarMenuItem>();
        assert_send_sync::<StatusBarSubMenuItem>();
        assert_send_sync::<StatusBarMenuItemOptions>();
        assert_send_sync::<StatusBarBridgePlugin>();
        assert_send_sync::<StatusBarClient>();
    }

    #[test]
    fn statusbar_plugin_targets_ability_context() {
        assert_eq!(StatusBarBridgePlugin::ID, "ohos.statusbar");
        assert_eq!(
            StatusBarBridgePlugin::REQUIRED_CONTEXTS,
            &[BridgeContextRequirement::Ability]
        );
    }

    #[test]
    fn add_request_type_name_is_stable() {
        assert_eq!(
            <StatusBarAddRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.statusbar.AddMenuItemsRequest"
        );
        assert_eq!(
            <StatusBarRemoveRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.statusbar.RemoveRequest"
        );
        assert_eq!(
            <StatusBarUpdateIconRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.statusbar.UpdateIconBytesRequest"
        );
        assert_eq!(
            <StatusBarUpdateMenuRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.statusbar.UpdateMenuGroupsRequest"
        );
        assert_eq!(
            <StatusBarUpdateTipsRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.statusbar.UpdateTipsRequest"
        );
        assert_eq!(
            <StatusBarPredefinedRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.statusbar.PredefinedRequest"
        );
        assert_eq!(
            <StatusBarAcknowledgement as BridgeNapiType>::TYPE_NAME,
            "ohos.statusbar.Acknowledgement"
        );
    }

    #[test]
    fn event_type_names_are_stable() {
        assert_eq!(
            <StatusBarIconClickEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.statusbar.IconClickEvent"
        );
        assert_eq!(
            <StatusBarMenuClickEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.statusbar.MenuClickEvent"
        );
    }

    #[test]
    fn add_request_from_status_bar_item() {
        let item = StatusBarItem {
            icons: StatusBarIcon {
                white: Some(vec![1, 2, 3, 4]),
                black: Some(vec![5, 6, 7, 8]),
                size: 16,
            },
            quick_operation: QuickOperation {
                ability_name: "MainAbility".to_string(),
                title: "Test".to_string(),
                height: 300,
                module_name: Some("entry".to_string()),
                loading_status: Some(true),
            },
            status_bar_group_menu: Some(vec![vec![StatusBarMenuItem {
                title: "Item".to_string(),
                menu_code: Some("0".to_string()),
                sub_menu: None,
                menu_action: None,
                options: None,
            }]]),
            hover_tips: Some("hello".to_string()),
        };
        let req: StatusBarAddRequest = (&item).into();
        assert_eq!(req.white_icon, Some(vec![1, 2, 3, 4]));
        assert_eq!(req.black_icon, Some(vec![5, 6, 7, 8]));
        assert_eq!(req.icon_size, 16);
        assert_eq!(req.ability_name, "MainAbility");
        assert_eq!(req.title, "Test");
        assert_eq!(req.height, 300);
        assert_eq!(req.module_name, Some("entry".to_string()));
        assert_eq!(req.loading_status, Some(true));
        let groups = req.menu_groups.expect("structured menu groups present");
        assert_eq!(groups.len(), 1);
        assert_eq!(groups[0].len(), 1);
        assert_eq!(groups[0][0].title, "Item");
        assert_eq!(groups[0][0].menu_code.as_deref(), Some("0"));
        assert_eq!(req.hover_tips, Some("hello".to_string()));
    }

    #[test]
    fn update_icon_request_from_status_bar_icon() {
        let icon = StatusBarIcon {
            white: Some(vec![255; 64]),
            black: None,
            size: 4,
        };
        let req: StatusBarUpdateIconRequest = icon.into();
        assert_eq!(req.white_icon, Some(vec![255; 64]));
        assert_eq!(req.black_icon, None);
        assert_eq!(req.icon_size, 4);
    }

    #[test]
    fn update_menu_request_from_groups() {
        let groups: Vec<Vec<StatusBarMenuItem>> = vec![vec![StatusBarMenuItem {
            title: "Quit".to_string(),
            menu_code: Some("0".to_string()),
            sub_menu: Some(vec![StatusBarSubMenuItem {
                sub_title: "Force Quit".to_string(),
                menu_code: Some("1".to_string()),
                menu_action: StatusBarMenuAction {
                    ability_name: "EntryAbility".to_string(),
                    module_name: Some("entry".to_string()),
                    menu_code: Some("1".to_string()),
                    notify_only: Some(true),
                },
                options: Some(StatusBarMenuItemOptions {
                    selected: Some(true),
                    icon_rgba: Some(vec![255, 0, 0, 255]),
                    icon_width: Some(1),
                    icon_height: Some(1),
                }),
            }]),
            menu_action: None,
            options: None,
        }]];
        let req: StatusBarUpdateMenuRequest = (&groups).into();
        assert_eq!(req.menu_groups.len(), 1);
        assert_eq!(req.menu_groups[0][0].title, "Quit");
        let sub = &req.menu_groups[0][0].sub_menu.as_ref().unwrap()[0];
        assert_eq!(sub.sub_title, "Force Quit");
        assert_eq!(sub.menu_action.notify_only, Some(true));
        let opts = sub.options.as_ref().unwrap();
        assert_eq!(opts.selected, Some(true));
        assert_eq!(opts.icon_rgba, Some(vec![255, 0, 0, 255]));
        assert_eq!(opts.icon_width, Some(1));
        assert_eq!(opts.icon_height, Some(1));
    }

    #[test]
    fn acknowledgement_ensure_rejects_false() {
        let ack = StatusBarAcknowledgement { accepted: false };
        assert!(ack.ensure().is_err());

        let ack = StatusBarAcknowledgement { accepted: true };
        assert!(ack.ensure().is_ok());
    }

    #[test]
    fn event_sender_is_instance_scoped_and_clears_on_ability_destroy() {
        let plugin_a = StatusBarBridgePlugin::new();
        let plugin_b = StatusBarBridgePlugin::new();
        let session_a1 = plugin_a.current_state();

        let (tx_a, rx_a) = unbounded();
        let rx_b = plugin_b.subscribe_events().unwrap();
        plugin_a.set_event_sender(tx_a).unwrap();

        session_a1.emit(StatusBarClickEvent::IconClick {
            click_type: "leftClick".to_string(),
        });
        plugin_b
            .current_state()
            .emit(StatusBarClickEvent::MenuClick {
                menu_code: "quit".to_string(),
            });

        assert_eq!(
            rx_a.try_recv().unwrap(),
            StatusBarClickEvent::IconClick {
                click_type: "leftClick".to_string()
            }
        );
        assert!(rx_a.try_recv().is_err());
        assert_eq!(
            rx_b.try_recv().unwrap(),
            StatusBarClickEvent::MenuClick {
                menu_code: "quit".to_string()
            }
        );
        assert!(rx_b.try_recv().is_err());

        plugin_a
            .on_lifecycle(&PluginLifecycleEvent::AbilityDestroyed)
            .unwrap();
        assert!(matches!(
            rx_a.try_recv(),
            Err(crossbeam_channel::TryRecvError::Disconnected)
        ));

        // Retained session state from the destroyed Ability cannot mutate the next session.
        let session_a2 = plugin_a.current_state();
        assert!(!Arc::ptr_eq(&session_a1, &session_a2));
        assert!(session_a1.subscribe_events().is_err());
        let rx_a2 = plugin_a.subscribe_events().unwrap();
        assert!(session_a1.set_event_sender(None).is_err());
        session_a2.emit(StatusBarClickEvent::MenuClick {
            menu_code: "open".to_string(),
        });
        assert_eq!(
            rx_a2.try_recv().unwrap(),
            StatusBarClickEvent::MenuClick {
                menu_code: "open".to_string()
            }
        );
    }

    #[test]
    fn emit_is_nonblocking_when_bounded_channel_is_full() {
        let plugin = StatusBarBridgePlugin::new();
        let (tx, rx) = crossbeam_channel::bounded::<StatusBarClickEvent>(1);
        plugin.set_event_sender(tx).unwrap();
        let state = plugin.current_state();

        state.emit(StatusBarClickEvent::MenuClick {
            menu_code: "first".to_string(),
        });
        state.emit(StatusBarClickEvent::MenuClick {
            menu_code: "dropped".to_string(),
        });

        assert_eq!(
            rx.try_recv().unwrap(),
            StatusBarClickEvent::MenuClick {
                menu_code: "first".to_string()
            }
        );
        assert!(rx.try_recv().is_err());
    }

    #[test]
    fn session_state_enforces_single_bridge_generation() {
        let plugin = StatusBarBridgePlugin::new();
        let state_1 = plugin.current_state();
        assert!(state_1.bind_generation(0).is_err());
        assert!(state_1.bind_generation(11).is_ok());
        assert!(state_1.bind_generation(11).is_ok());
        assert!(state_1.bind_generation(12).is_err());

        plugin
            .on_lifecycle(&PluginLifecycleEvent::AbilityDestroyed)
            .unwrap();
        assert!(state_1.bind_generation(11).is_err());
        let state_2 = plugin.current_state();
        assert!(state_2.bind_generation(12).is_ok());
        assert!(state_2.bind_generation(11).is_err());
    }
}
