//! Demo-only read paths for registered plugins that do not need a dedicated demo shim yet.
use napi_derive_ohos::napi;
use napi_ohos::{Error, Result};
use openharmony_ability::AvoidAreaType;
use openharmony_ability_plugin_app_control::AppControlExt;
use openharmony_ability_plugin_autostart::AutostartExt;
use openharmony_ability_plugin_clipboard::ClipboardExt;
use openharmony_ability_plugin_deep_link::DeepLinkExt;
use openharmony_ability_plugin_navigation::{
    NavigationExt, NavigationSetTabsRequest, NavigationTabItem,
};
use openharmony_ability_plugin_notification::{NotificationClient, ShowNotificationRequest};
use openharmony_ability_plugin_permission::PermissionExt;
use openharmony_ability_plugin_preferences::{PreferencesClient, PreferencesExt};
use openharmony_ability_plugin_system_state::SystemStateExt;
use openharmony_ability_plugin_url::UrlExt;
use openharmony_ability_plugin_window::{WindowExt, WindowPromptRequest};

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

/// Reads the current platform thermal level.
#[napi]
pub async fn demo_system_thermal_level() -> Result<i32> {
    super::current_app()?.system_state()?.thermal_level().await
}

/// Formats the current display snapshots as a plain diagnostic string.
#[napi]
pub async fn demo_system_displays() -> Result<String> {
    let displays = super::current_app()?.system_state()?.displays().await?;
    Ok(displays
        .iter()
        .map(|display| {
            let area = display
                .available_area
                .as_ref()
                .map(|area| format!("{}x{}+{}+{}", area.width, area.height, area.left, area.top))
                .unwrap_or_else(|| "none".into());
            format!(
                "#{} {}x{} density={} refresh={:?} default={} area={}",
                display.id,
                display.width,
                display.height,
                display.density_pixels,
                display.refresh_rate,
                display.is_default,
                area
            )
        })
        .collect::<Vec<_>>()
        .join("; "))
}

/// Reads the default display available area as a plain diagnostic string.
#[napi]
pub async fn demo_system_available_area() -> Result<String> {
    let area = super::current_app()?
        .system_state()?
        .available_area()
        .await?;
    Ok(format!(
        "left={} top={} width={} height={}",
        area.left, area.top, area.width, area.height
    ))
}

/// Reads the bundle's code directory path.
#[napi]
pub async fn demo_system_bundle_code_dir() -> Result<String> {
    super::current_app()?
        .system_state()?
        .bundle_code_dir()
        .await
}

/// Reads whether the device network is online and metered.
#[napi]
pub async fn demo_system_network_status() -> Result<String> {
    let status = super::current_app()?
        .system_state()?
        .network_status()
        .await?;
    Ok(format!(
        "online={}; metered={}",
        status.online, status.metered
    ))
}

/// Reads whether the device has a battery and is currently running on it.
#[napi]
pub async fn demo_system_power_status() -> Result<String> {
    let status = super::current_app()?.system_state()?.power_status().await?;
    Ok(format!(
        "hasBattery={}; onBattery={}",
        status.has_battery, status.on_battery
    ))
}

/// Writes a fixed demo string to the system clipboard.
#[napi]
pub async fn demo_clipboard_write() -> Result<()> {
    super::current_app()?
        .clipboard()?
        .write_text("Native Bridge Lab clipboard demo")
        .await
        .map_err(|error| Error::from_reason(error.to_string()))
}

/// Reads the current clipboard text; this may require paste authorization.
#[napi]
pub async fn demo_clipboard_read() -> Result<String> {
    let text = super::current_app()?
        .clipboard()?
        .read_text()
        .await
        .map_err(|error| Error::from_reason(error.to_string()))?;
    Ok(text.unwrap_or_default())
}

/// Clears the system clipboard.
#[napi]
pub async fn demo_clipboard_clear() -> Result<()> {
    super::current_app()?
        .clipboard()?
        .clear()
        .await
        .map_err(|error| Error::from_reason(error.to_string()))
}

/// Publishes a tagged demo notification; the platform may ask for notification permission.
#[napi]
pub async fn demo_notification_show() -> Result<bool> {
    NotificationClient::new(&super::current_app()?)?
        .show(ShowNotificationRequest {
            tag: "bridge-lab-demo".into(),
            title: "Native Bridge Lab".into(),
            body: "A notification published through ohos.notification.".into(),
            actions: vec![],
            silent: None,
            group: None,
            sender_name: None,
            image: None,
            avatar: None,
            slot: None,
        })
        .await
}

/// Dismisses the tagged demo notification if it exists.
#[napi]
pub async fn demo_notification_dismiss() -> Result<bool> {
    NotificationClient::new(&super::current_app()?)?
        .dismiss("bridge-lab-demo".into())
        .await
}

/// Reads the main window and drawable rectangles without changing window state.
#[napi]
pub async fn demo_window_rects() -> Result<String> {
    let (window_rect, drawable_rect) = super::current_app()?.window()?.get_window_rects(0).await?;
    Ok(format!(
        "window={}x{}+{}+{}; drawable={}x{}+{}+{}",
        window_rect.width,
        window_rect.height,
        window_rect.left,
        window_rect.top,
        drawable_rect.width,
        drawable_rect.height,
        drawable_rect.left,
        drawable_rect.top
    ))
}

/// Reads the current grant status for the microphone permission.
#[napi]
pub async fn demo_permission_status() -> Result<i32> {
    let status = super::current_app()?
        .permission()?
        .check_status("ohos.permission.MICROPHONE")
        .await?
        .into_iter()
        .next()
        .ok_or_else(|| Error::from_reason("permission status result was empty"))?;
    Ok(status.code)
}

/// Requests the microphone permission without the legacy once-only demo guard.
#[napi]
pub async fn demo_permission_request() -> Result<Vec<i32>> {
    let results = super::current_app()?
        .permission()?
        .request_permission("ohos.permission.MICROPHONE")
        .await?;
    Ok(results.into_iter().map(|item| item.code).collect())
}

/// Uses the API 12+ permission settings request path for the microphone.
#[napi]
pub async fn demo_permission_request_in_settings() -> Result<Vec<i32>> {
    let results = super::current_app()?
        .permission()?
        .request_permission_in_settings("ohos.permission.MICROPHONE")
        .await?;
    Ok(results.into_iter().map(|item| item.code).collect())
}

/// Shows a small two-tab bottom bar owned by the navigation plugin.
#[napi]
pub async fn demo_navigation_show_tabs() -> Result<()> {
    super::current_app()?
        .navigation()?
        .set_tabs(NavigationSetTabsRequest {
            window_id: 0,
            tabs: vec![
                NavigationTabItem {
                    title: "Overview".into(),
                    symbol: None,
                    icon_png: None,
                    badge: None,
                    window_id: 0,
                },
                NavigationTabItem {
                    title: "Checks".into(),
                    symbol: None,
                    icon_png: None,
                    badge: Some("2".into()),
                    window_id: 0,
                },
            ],
            selected: 0,
        })
        .await
}

/// Selects the second demo tab through the navigation plugin.
#[napi]
pub async fn demo_navigation_select_tab() -> Result<()> {
    super::current_app()?.navigation()?.select_tab(0, 1).await
}

/// Removes the demo bottom bar and restores the normal page chrome.
#[napi]
pub async fn demo_navigation_close_tabs() -> Result<()> {
    super::current_app()?.navigation()?.close_tabs(0).await
}

/// Shows a two-button system prompt; the caller must dismiss it by tapping a button.
#[napi]
pub async fn demo_window_prompt() -> Result<u32> {
    super::current_app()?
        .window()?
        .show_prompt(WindowPromptRequest {
            window_id: 0,
            message: "Native Bridge Lab prompt".into(),
            detail: Some("Choose OK or Cancel to return the selected button index.".into()),
            buttons: vec!["OK".into(), "Cancel".into()],
            cancel_index: Some(1),
            cancel_on_touch_outside: true,
            x: None,
            y: None,
        })
        .await
}

/// Verifies the viewData skill declared in this demo Ability's manifest.
#[napi]
pub async fn demo_url_check_scheme() -> Result<String> {
    let scheme = "ohos-ability-demo";
    super::current_app()?
        .url()?
        .check_url_scheme(scheme)
        .await?;
    Ok(scheme.into())
}

fn battery_charge_label(value: i32) -> &'static str {
    match value {
        0 => "unknown",
        1 => "charging",
        2 => "not-charging",
        3 => "full",
        _ => "unrecognized",
    }
}

fn battery_plugged_label(value: i32) -> &'static str {
    match value {
        0 => "none",
        1 => "ac",
        2 => "usb",
        3 => "wireless",
        _ => "unrecognized",
    }
}

/// Reads the current battery percentage, charge state, and charger type.
#[napi]
pub async fn demo_battery_status() -> Result<String> {
    let status = super::current_app()?
        .system_state()?
        .battery_status()
        .await?;
    Ok(format!(
        "battery={}%, charging={}({}), plugged={}({})",
        status.battery_percent,
        battery_charge_label(status.charging_state),
        status.charging_state,
        battery_plugged_label(status.plugged_type),
        status.plugged_type
    ))
}

const PREFERENCES_DEMO_FILE: &str = "bridge-lab-demo";
const PREFERENCES_LAUNCH_KEY: &str = "launch_count";
const PREFERENCES_LAST_TAB_KEY: &str = "last_tab";
const PREFERENCES_REMEMBER_KEY: &str = "remember_option";

async fn preferences_snapshot(client: &PreferencesClient) -> Result<String> {
    let launches = client
        .get_number(PREFERENCES_DEMO_FILE, PREFERENCES_LAUNCH_KEY, 0.0)
        .await?;
    let last_tab = client
        .get_string(PREFERENCES_DEMO_FILE, PREFERENCES_LAST_TAB_KEY, "bridge")
        .await?;
    let remembered = client
        .get_bool(PREFERENCES_DEMO_FILE, PREFERENCES_REMEMBER_KEY, false)
        .await?;
    Ok(format!(
        "launch={}; lastTab={}; remembered={}",
        launches as i64, last_tab, remembered
    ))
}

/// Records one demo launch and returns the persisted values.
#[napi]
pub async fn demo_preferences_record_launch() -> Result<String> {
    let client = super::current_app()?.preferences()?;
    let launches = client
        .get_number(PREFERENCES_DEMO_FILE, PREFERENCES_LAUNCH_KEY, 0.0)
        .await?;
    client
        .put_number(
            PREFERENCES_DEMO_FILE,
            PREFERENCES_LAUNCH_KEY,
            launches + 1.0,
        )
        .await?;
    client.flush(PREFERENCES_DEMO_FILE).await?;
    preferences_snapshot(&client).await
}

/// Persists the active demo tab name.
#[napi]
pub async fn demo_preferences_remember_tab(tab: String) -> Result<()> {
    let tab = match tab.as_str() {
        "bridge" => "bridge",
        "webview" => "webview",
        "platform" => "platform",
        "resource" => "resource",
        _ => return Err(Error::from_reason("Unknown demo tab name")),
    };
    let client = super::current_app()?.preferences()?;
    client
        .put_string(PREFERENCES_DEMO_FILE, PREFERENCES_LAST_TAB_KEY, tab)
        .await?;
    client.flush(PREFERENCES_DEMO_FILE).await
}

/// Reads the current demo preferences without changing them.
#[napi]
pub async fn demo_preferences_snapshot() -> Result<String> {
    preferences_snapshot(&super::current_app()?.preferences()?).await
}

/// Toggles the remembered option, flushes it, and returns the persisted values.
#[napi]
pub async fn demo_preferences_toggle_option() -> Result<String> {
    let client = super::current_app()?.preferences()?;
    let remembered = client
        .get_bool(PREFERENCES_DEMO_FILE, PREFERENCES_REMEMBER_KEY, false)
        .await?;
    client
        .put_bool(PREFERENCES_DEMO_FILE, PREFERENCES_REMEMBER_KEY, !remembered)
        .await?;
    client.flush(PREFERENCES_DEMO_FILE).await?;
    preferences_snapshot(&client).await
}

/// Clears only the keys owned by the demo preferences file.
#[napi]
pub async fn demo_preferences_reset() -> Result<String> {
    let client = super::current_app()?.preferences()?;
    for key in [
        PREFERENCES_LAUNCH_KEY,
        PREFERENCES_LAST_TAB_KEY,
        PREFERENCES_REMEMBER_KEY,
    ] {
        client.delete(PREFERENCES_DEMO_FILE, key).await?;
    }
    client.flush(PREFERENCES_DEMO_FILE).await?;
    preferences_snapshot(&client).await
}
