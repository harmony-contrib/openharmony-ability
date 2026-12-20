//! Demo-only read paths for registered plugins that do not need a dedicated demo shim yet.
use napi_derive_ohos::napi;
use napi_ohos::Result;
use openharmony_ability_plugin_app_control::AppControlExt;
use openharmony_ability_plugin_autostart::AutostartExt;
use openharmony_ability_plugin_deep_link::DeepLinkExt;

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
