//! Demo-only read paths for registered plugins that do not need a dedicated demo shim yet.
use napi_derive_ohos::napi;
use napi_ohos::bindgen_prelude::{Function, JsObjectValue, Object};
use napi_ohos::{Error, Result};
use ohos_huks_binding as huks;
use ohos_huks_binding::{
    HuksAlias, HuksKeyAlg, HuksKeyDigest, HuksKeyPadding, HuksKeyPurpose, ParamSet,
};
use ohos_location_binding as location;
use openharmony_ability::{AvoidAreaType, OpenHarmonyApp};
use openharmony_ability_plugin_app_control::AppControlExt;
use openharmony_ability_plugin_autostart::AutostartExt;
use openharmony_ability_plugin_certificate_manager::CertificateManagerExt;
use openharmony_ability_plugin_clipboard::ClipboardExt;
use openharmony_ability_plugin_deep_link::DeepLinkExt;
use openharmony_ability_plugin_navigation::{
    NavigationExt, NavigationSetTabsRequest, NavigationTabItem,
};
use openharmony_ability_plugin_notification::{NotificationClient, ShowNotificationRequest};
use openharmony_ability_plugin_permission::PermissionExt;
use openharmony_ability_plugin_system_state::SystemStateExt;
use openharmony_ability_plugin_url::UrlExt;
use openharmony_ability_plugin_window::{WindowExt, WindowPromptRequest};

const HUKS_DEMO_ALIAS: &str = "ohos-ability-demo-huks-lifecycle";

fn huks_error(error: huks::HuksError) -> Error {
    Error::from_reason(error.to_string())
}

/// Generates, exports, and deletes an RSA-2048 sign/verify key directly with ohos-huks-binding.
#[napi]
pub async fn demo_huks_key_lifecycle() -> Result<String> {
    let alias = HuksAlias::new(HUKS_DEMO_ALIAS.as_bytes()).map_err(huks_error)?;
    let existed_before = alias.exists().map_err(huks_error)?;
    if existed_before {
        alias.delete().map_err(huks_error)?;
    }

    let params = ParamSet::builder()
        .algorithm(HuksKeyAlg::Rsa)
        .purposes(&[HuksKeyPurpose::Sign, HuksKeyPurpose::Verify])
        .key_size(2048)
        .digest(HuksKeyDigest::Sha256)
        .padding(HuksKeyPadding::Pss)
        .build()
        .map_err(huks_error)?;
    alias.generate(&params).map_err(huks_error)?;
    let existed_after_generate = alias.exists().map_err(huks_error)?;
    let public_key = alias
        .export_public_key(&ParamSet::empty().map_err(huks_error)?)
        .map_err(huks_error)?;
    alias.delete().map_err(huks_error)?;
    let existed_after_delete = alias.exists().map_err(huks_error)?;

    Ok(format!(
        "before(existing_cleaned)={existed_before}; after_generate={existed_after_generate}; public_key_bytes={}; after_delete={existed_after_delete}",
        public_key.len()
    ))
}

fn location_error(error: location::LocationError) -> Error {
    Error::from_reason(error.to_string())
}

const APPROXIMATE_LOCATION_PERMISSION: &str = "ohos.permission.APPROXIMATELY_LOCATION";

struct LocationSnapshot {
    source: String,
    accuracy_m: f64,
    captured_at: std::time::Instant,
}

#[derive(Default)]
struct LocationSnapshotSlot {
    generation: u64,
    snapshot: Option<LocationSnapshot>,
}

#[derive(Default)]
pub(crate) struct DemoLocationState {
    subscription: std::sync::Mutex<Option<location::LocationSubscription>>,
    latest: std::sync::Arc<std::sync::Mutex<LocationSnapshotSlot>>,
}

/// Reads the system location switch without changing it or requesting a permission.
#[napi]
pub async fn demo_location_switch_status() -> Result<String> {
    let enabled = location::is_locating_enabled().map_err(location_error)?;
    Ok(format!("location_enabled={enabled}"))
}

async fn approximate_location_permission(app: &OpenHarmonyApp) -> Result<i32> {
    let status = app
        .permission()?
        .check_status(APPROXIMATE_LOCATION_PERMISSION)
        .await?
        .into_iter()
        .next()
        .ok_or_else(|| Error::from_reason("location permission status result was empty"))?;
    Ok(status.code)
}

/// Requests only approximate location permission for PLATFORM-27.
#[napi]
pub async fn demo_location_request_permission() -> Result<Vec<i32>> {
    let results = super::current_app()?
        .permission()?
        .request_permission(APPROXIMATE_LOCATION_PERMISSION)
        .await?;
    Ok(results.into_iter().map(|item| item.code).collect())
}

/// Reports the current approximate-location grant status.
#[napi]
pub async fn demo_location_permission_status() -> Result<i32> {
    approximate_location_permission(&super::current_app()?).await
}

/// Starts a 2-second LocationKit subscription if permission and the switch allow it.
#[napi]
pub async fn demo_location_start_subscription() -> Result<String> {
    let app = super::current_app()?;
    let permission = approximate_location_permission(&app).await?;
    if permission != 0 {
        return Err(Error::from_reason(format!(
            "Location permission is not granted (status={permission}); request it first"
        )));
    }
    if !location::is_locating_enabled().map_err(location_error)? {
        return Err(Error::from_reason(
            "Location switch is off; enable it in system settings",
        ));
    }

    let session = super::current_session()?;
    let state = &session.location;
    {
        let running = state
            .subscription
            .lock()
            .map_err(|_| Error::from_reason("Location subscription state is poisoned"))?;
        if running.is_some() {
            return Err(Error::from_reason(
                "Location subscription is already running",
            ));
        }
    }

    let mut config = location::LocationRequestConfig::new().map_err(location_error)?;
    config.set_use_scene(location::UseScene::Navigation);
    config.set_interval(2).map_err(location_error)?;
    let generation = {
        let mut latest = state
            .latest
            .lock()
            .map_err(|_| Error::from_reason("Location snapshot state is poisoned"))?;
        latest.generation = latest.generation.wrapping_add(1);
        latest.snapshot = None;
        latest.generation
    };
    let latest = state.latest.clone();
    let subscription = config
        .start(move |info| {
            let basic = info.basic_info();
            let snapshot = LocationSnapshot {
                source: format!("{:?}", basic.source_type),
                accuracy_m: basic.accuracy,
                captured_at: std::time::Instant::now(),
            };
            if let Ok(mut slot) = latest.lock() {
                if slot.generation == generation {
                    slot.snapshot = Some(snapshot);
                }
            }
        })
        .map_err(location_error)?;

    let mut running = state
        .subscription
        .lock()
        .map_err(|_| Error::from_reason("Location subscription state is poisoned"))?;
    if running.is_some() {
        return Err(Error::from_reason(
            "Location subscription is already running",
        ));
    }
    *running = Some(subscription);
    Ok("subscription started (interval=2s); waiting for fix".into())
}

/// Returns a sanitized snapshot: source, accuracy, and age only; no coordinates.
#[napi]
pub async fn demo_location_latest_snapshot() -> Result<String> {
    let session = super::current_session()?;
    let latest = session
        .location
        .latest
        .lock()
        .map_err(|_| Error::from_reason("Location snapshot state is poisoned"))?;
    let Some(snapshot) = latest.snapshot.as_ref() else {
        return Ok("waiting for fix".into());
    };
    Ok(format!(
        "source={}; accuracy_m={:.0}; age_ms={}; coordinates=redacted",
        snapshot.source,
        snapshot.accuracy_m,
        snapshot.captured_at.elapsed().as_millis()
    ))
}

/// Stops and releases the PLATFORM-27 subscription.
#[napi]
pub async fn demo_location_stop_subscription() -> Result<String> {
    let session = super::current_session()?;
    let mut running = session
        .location
        .subscription
        .lock()
        .map_err(|_| Error::from_reason("Location subscription state is poisoned"))?;
    let subscription = running
        .as_mut()
        .ok_or_else(|| Error::from_reason("Location subscription is not running"))?;
    subscription.try_stop().map_err(location_error)?;
    *running = None;
    if let Ok(mut latest) = session.location.latest.lock() {
        latest.generation = latest.generation.wrapping_add(1);
        latest.snapshot = None;
    }
    Ok("subscription stopped".into())
}

/// Runs deterministic start/stop/snapshot guards against the shared demo subscription.
#[napi]
pub async fn demo_location_lifecycle_probe() -> Result<String> {
    let app = super::current_app()?;
    let permission = approximate_location_permission(&app).await?;
    if permission != 0 {
        return Err(Error::from_reason(format!(
            "Lifecycle probe requires approximate location permission (status={permission}); request it from PLATFORM-27 first"
        )));
    }
    if !location::is_locating_enabled().map_err(location_error)? {
        return Err(Error::from_reason(
            "Lifecycle probe requires the location switch to be on",
        ));
    }

    let session = super::current_session()?;
    {
        let running = session
            .location
            .subscription
            .lock()
            .map_err(|_| Error::from_reason("Location subscription state is poisoned"))?;
        if running.is_some() {
            return Err(Error::from_reason(
                "Location subscription is already running; stop it before running the lifecycle probe",
            ));
        }
    }

    let idle_snapshot = demo_location_latest_snapshot().await?;
    if idle_snapshot != "waiting for fix" {
        return Err(Error::from_reason(format!(
            "Lifecycle probe expected an idle snapshot, got: {idle_snapshot}"
        )));
    }
    let stop_idle = match demo_location_stop_subscription().await {
        Ok(value) => {
            return Err(Error::from_reason(format!(
                "Lifecycle probe: stop while idle unexpectedly succeeded: {value}"
            )));
        }
        Err(error) => error.to_string(),
    };
    if !stop_idle.contains("not running") {
        return Err(Error::from_reason(format!(
            "Lifecycle probe expected stop-while-idle rejection, got: {stop_idle}"
        )));
    }

    let started = demo_location_start_subscription().await?;
    if !started.contains("subscription started") {
        return Err(Error::from_reason(format!(
            "Lifecycle probe expected start success, got: {started}"
        )));
    }
    let duplicate = match demo_location_start_subscription().await {
        Ok(value) => {
            return Err(Error::from_reason(format!(
                "Lifecycle probe: duplicate start unexpectedly succeeded: {value}"
            )));
        }
        Err(error) => error.to_string(),
    };
    if !duplicate.contains("already running") {
        return Err(Error::from_reason(format!(
            "Lifecycle probe expected duplicate-start rejection, got: {duplicate}"
        )));
    }
    let snapshot = demo_location_latest_snapshot().await?;
    let snapshot_state = if snapshot == "waiting for fix" {
        "waiting"
    } else {
        "sanitized-fix"
    };
    let stopped = demo_location_stop_subscription().await?;
    if stopped != "subscription stopped" {
        return Err(Error::from_reason(format!(
            "Lifecycle probe expected stop success, got: {stopped}"
        )));
    }
    let after_stop = demo_location_latest_snapshot().await?;
    if after_stop != "waiting for fix" {
        return Err(Error::from_reason(format!(
            "Lifecycle probe expected cleared post-stop snapshot, got: {after_stop}"
        )));
    }
    let stop_again = match demo_location_stop_subscription().await {
        Ok(value) => {
            return Err(Error::from_reason(format!(
                "Lifecycle probe: second stop unexpectedly succeeded: {value}"
            )));
        }
        Err(error) => error.to_string(),
    };
    if !stop_again.contains("not running") {
        return Err(Error::from_reason(format!(
            "Lifecycle probe expected second-stop rejection, got: {stop_again}"
        )));
    }

    Ok(format!(
        "passed: idle_snapshot=waiting; stop_when_idle=not_running; start=ok; duplicate_start=already_running; snapshot={snapshot_state}; stop=ok; after_stop=waiting; second_stop=not_running"
    ))
}

/// Shows a plain-string toast in a mounted component/window through its UIContext.
///
/// Call after the target component attaches. `window_id = 0` selects the demo's
/// component; a logical ID from `create_os_window` or `SubWindowSurfaceCreate`
/// targets another managed window. `Ok(())` means the native call returned.
async fn show_toast(
    app: &OpenHarmonyApp,
    window_id: i64,
    message: &str,
    duration_ms: Option<u32>,
) -> Result<()> {
    if message.trim().is_empty() {
        return Err(Error::from_reason("Toast message cannot be blank"));
    }
    if let Some(ms) = duration_ms {
        if !(1500..=10000).contains(&ms) {
            return Err(Error::from_reason("Expected 1500–10000 ms"));
        }
    }

    let message = message.to_owned();
    app.with_ui_context_for(window_id, move |env, ui| {
        let get_prompt: Function<'_, (), Object<'_>> = ui.get_named_property("getPromptAction")?;
        let prompt = get_prompt.apply(ui, ())?;
        let show: Function<'_, Object<'_>, ()> = prompt.get_named_property("showToast")?;

        let mut options = Object::new(env)?;
        options.set_named_property("message", message)?;
        if let Some(ms) = duration_ms {
            options.set_named_property("duration", ms)?;
        }
        show.apply(prompt, options)
    })
    .await
}

/// Demo entry point: shows a toast in this module's component (window_id 0).
#[napi]
pub async fn demo_show_toast(message: String, duration_ms: Option<u32>) -> Result<()> {
    let app = super::current_app()?;
    show_toast(&app, 0, &message, duration_ms).await
}

/// Lists user-installed trusted CA certificates; count=0 is a valid successful result.
#[napi]
pub async fn demo_user_trusted_certificates() -> Result<String> {
    let certificates = super::current_app()?
        .certificate_manager()?
        .list_user_trusted_certificates()
        .await?;
    let mut lines = Vec::with_capacity(certificates.len() + 1);
    lines.push(format!("count={}", certificates.len()));
    for certificate in certificates {
        lines.push(format!(
            "{} | {} | {}",
            certificate.cert_alias, certificate.subject_name, certificate.state
        ));
    }
    Ok(lines.join("\n"))
}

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
