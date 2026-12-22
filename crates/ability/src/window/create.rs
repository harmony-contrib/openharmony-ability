//! Initial window parameters and their ArkTS `SubWindowOptions` representation.

use napi_ohos::{bindgen_prelude::Object, Env, Error, Result};

use super::MAX_WINDOW_ID;
use crate::Size;

/// Requested window origin in physical pixels. Desktop coordinates may be negative.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct WindowPosition {
    pub x: i32,
    pub y: i32,
}

/// Parameters for creating a new OS-level window on OpenHarmony.
///
/// Size and position are independent. By default the OS chooses both.
/// This example requests the former fixed bounds explicitly.
///
/// ```
/// use openharmony_ability::{Size, WindowCreateParams, WindowPosition};
///
/// let params = WindowCreateParams {
///     name: "preview".into(),
///     size: Some(Size { width: 800, height: 600 }),
///     position: Some(WindowPosition { x: 100, y: 100 }),
///     ..Default::default()
/// };
/// ```
///
/// `windowId` is auto-generated internally by [`crate::OpenHarmonyApp::create_os_window`]
/// from the module session's process-unique `windowIdBase` range.
pub struct WindowCreateParams {
    /// Window label/name, used as the ArkTS sub-window name.
    pub name: String,
    /// Native module to render into this window. Empty keeps the WebView-only path.
    /// Required when `independent` is `true` so `NativeWindowAbility` resolves the module.
    pub native_module_name: Option<String>,
    /// OHOS window type enum value (0=App, 8=Float, etc.)
    pub window_type: i32,
    /// Outer size in physical pixels. Both dimensions must be positive.
    /// Leave unset to let the system choose the size.
    pub size: Option<Size>,
    /// Initial position in physical pixels. Leave unset for system placement.
    /// An explicit display target still moves the window to that display.
    pub position: Option<WindowPosition>,
    /// Target display for window placement. None uses the current display.
    pub display_id: Option<i64>,
    /// Whether to show window decorations (title bar, drag area, close button).
    pub decorations: bool,
    /// When `true` on supported desktop/tablet hosts with a configured
    /// `independentWindowAbility` (`NativeWindowAbility`), spawns an independent
    /// OS-level UIAbility window instead of a child sub-window.
    pub independent: bool,
    pub show: bool,
    pub focus: bool,
    pub modal: bool,
    /// Whether the window background should be fully transparent.
    pub transparent: bool,
    /// Window background color in `0xAARRGGBB` format (ignored when `transparent` is `true`).
    pub background_color: Option<u32>,
    /// Optional parent window ID (`None` or `Some(0)` targets the calling module's main
    /// `WindowStage`; `Some(id)` with `id > 0` targets a managed Ability stage or floating
    /// sub-window). Cannot be combined with `independent: true`.
    pub parent_window_id: Option<i64>,
}

impl Default for WindowCreateParams {
    fn default() -> Self {
        Self {
            name: String::new(),
            native_module_name: None,
            window_type: 0,
            size: None,
            position: None,
            display_id: None,
            decorations: true,
            independent: false,
            show: true,
            focus: true,
            modal: false,
            transparent: false,
            background_color: None,
            parent_window_id: None,
        }
    }
}

impl WindowCreateParams {
    pub(super) fn validate(&self) -> Result<()> {
        if let Some(size) = &self.size {
            if size.width <= 0 || size.height <= 0 {
                return Err(Error::from_reason(
                    "Window width and height must be positive",
                ));
            }
        }
        if let Some(parent_id) = self.parent_window_id {
            if !(0..=MAX_WINDOW_ID).contains(&parent_id) {
                return Err(Error::from_reason(
                    "parent_window_id must be in 0..=i32::MAX",
                ));
            }
            if self.independent {
                return Err(Error::from_reason(
                    "Independent Ability windows cannot specify a parent_window_id",
                ));
            }
        }
        Ok(())
    }

    pub(super) fn into_options(self, env: Env, window_id: i64) -> Result<Object<'static>> {
        let mut config = Object::new(&env)?;
        config.set("name", self.name)?;
        if let Some(module_name) = self.native_module_name {
            config.set("nativeModuleName", module_name)?;
        }
        let arkts_window_id = u32::try_from(window_id)
            .map_err(|_| Error::from_reason("Sub-window ID exceeds ArkTS window ID range"))?;
        config.set("windowId", arkts_window_id)?;
        if let Some(size) = self.size {
            config.set("width", size.width)?;
            config.set("height", size.height)?;
        }
        if let Some(position) = self.position {
            config.set("x", position.x)?;
            config.set("y", position.y)?;
        }
        if let Some(display_id) = self.display_id {
            config.set("displayId", display_id)?;
        }
        config.set("decorations", self.decorations)?;
        config.set("independent", self.independent)?;
        config.set("show", self.show)?;
        config.set("focus", self.focus)?;
        config.set("modal", self.modal)?;
        config.set("transparent", self.transparent)?;
        if let Some(color) = self.background_color {
            config.set("backgroundColor", color)?;
        }
        if let Some(parent_id) = self.parent_window_id {
            let arkts_parent_id = u32::try_from(parent_id)
                .map_err(|_| Error::from_reason("parent_window_id must be in 0..=i32::MAX"))?;
            config.set("parentWindowId", arkts_parent_id)?;
        }
        Ok(config)
    }
}
