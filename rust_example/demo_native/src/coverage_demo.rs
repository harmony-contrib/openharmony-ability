//! Demo-only read paths for registered plugins that do not need a dedicated demo shim yet.
use napi_derive_ohos::napi;
use napi_ohos::Result;
use openharmony_ability::AvoidAreaType;
use openharmony_ability_plugin_app_control::AppControlExt;
use openharmony_ability_plugin_autostart::AutostartExt;
use openharmony_ability_plugin_deep_link::DeepLinkExt;
use openharmony_ability_plugin_window::WindowExt;

/// Reads the delivery-time `want.uri` without consuming it. An empty string means no URI was delivered.
#[napi]
pub async fn demo_deep_link_initial_uri() -> Result<String> {
    Ok(super::current_app()?
        .deep_link()?
        .get_initial_uri()
        .await?
        .unwrap_or_default())
}

/// Reads the latest `want.uri` without consuming it. An empty string means no URI was delivered.
#[napi]
pub async fn demo_deep_link_latest_uri() -> Result<String> {
    Ok(super::current_app()?
        .deep_link()?
        .get_latest_uri()
        .await?
        .unwrap_or_default())
}

/// Returns false below API 21, on unsupported device types, and when autostart is disabled.
#[napi]
pub async fn demo_autostart_enabled() -> Result<bool> {
    super::current_app()?.autostart()?.is_enabled().await
}

/// Changes only the application's color mode: 0 = dark, 1 = light, 2 = follow system.
#[napi]
pub async fn demo_set_color_mode(color_mode: i32) -> Result<()> {
    super::current_app()?
        .app_control()?
        .set_color_mode(color_mode)
        .await
}

/// Queries the component window avoid area: 0 = system, 1 = keyboard, 2 = navigation indicator.
#[napi]
pub async fn demo_window_avoid_area(kind: i32) -> Result<String> {
    let area_type = match kind {
        0 => AvoidAreaType::System,
        1 => AvoidAreaType::Keyboard,
        2 => AvoidAreaType::NavigationIndicator,
        _ => AvoidAreaType::Cutout,
    };
    let area = super::current_app()?
        .window()?
        .query_avoid_area(area_type)
        .await?;
    Ok(format!(
        "visible={}; top={}px bottom={}px left={}px right={}px",
        area.visible,
        area.top_rect.height,
        area.bottom_rect.height,
        area.left_rect.width,
        area.right_rect.width
    ))
}
