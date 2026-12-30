pub mod accessibility_demo;
pub mod coverage_demo;
mod login_bridge;
mod main_thread_bridge;
pub mod native_webview;
mod raw_bridge;
mod tsfn_sync_bridge;

use std::{
    borrow::Cow,
    collections::BTreeSet,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex, RwLock,
    },
};

use futures_channel::oneshot;
use napi_derive_ohos::napi;
use napi_ohos::{Either, Env, Error, Result};
use ohos_hilog_binding::hilog_info;
use openharmony_ability::{
    ArkUiInputEvent, Event, InputEvent, NodeExt, OpenHarmonyApp, TouchInputDelivery,
    XComponentInputEvent,
};
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_app_control::AppControlBridgePlugin;
use openharmony_ability_plugin_autostart::AutostartBridgePlugin;
use openharmony_ability_plugin_certificate_manager::CertificateManagerBridgePlugin;
use openharmony_ability_plugin_clipboard::ClipboardBridgePlugin;
use openharmony_ability_plugin_deep_link::DeepLinkBridgePlugin;
use openharmony_ability_plugin_fault_injection::{
    FaultInjectionBridgePlugin, FaultInjectionExt, FaultOutcomeWire, FaultRuleWire,
};
use openharmony_ability_plugin_files::{
    dialog_type, FileDialogFilter, FileDialogOptions, FilesExt,
};
use openharmony_ability_plugin_navigation::NavigationBridgePlugin;
use openharmony_ability_plugin_notification::NotificationBridgePlugin;
use openharmony_ability_plugin_permission::{PermissionBridgePlugin, PermissionExt};
use openharmony_ability_plugin_resource::{ResourceBridgePlugin, ResourceExt};
use openharmony_ability_plugin_system_state::SystemStateBridgePlugin;
use openharmony_ability_plugin_url::UrlExt;
use openharmony_ability_plugin_webview::{
    fetch_cookies_sync, WebviewBridgePlugin, WebviewCallbacksBuilder, WebviewClient,
    WebviewCreateRequest, WebviewDownloadStartResponse, WebviewExt, WebviewJavascriptProxyBuilder,
    WebviewProtocol, WebviewProtocolOptions, WebviewStyle, WebviewSyncBridgePlugin, WebviewSyncExt,
};
use openharmony_ability_plugin_window::{WindowBridgePlugin, WindowClient, WindowStatusBarRequest};

struct DemoSession {
    app: OpenHarmonyApp,
    bound_webviews: Mutex<BTreeSet<&'static str>>,
    composed_container: napi_ohos::tokio::sync::Mutex<Option<u32>>,
    location: coverage_demo::DemoLocationState,
}

static SESSION: RwLock<Option<Arc<DemoSession>>> = RwLock::new(None);
static MAIN_THREAD_DEMO_REQUESTED: AtomicBool = AtomicBool::new(false);
static BACK_PRESS_INTERCEPT_ENABLED: AtomicBool = AtomicBool::new(true);

const WEB_TAG: &str = "demo_webview";
const COMPOSED_WEB_TAG: &str = "demo_composed_webview";
const BOTTOM_WEB_TAG: &str = "demo_bottom_webview";
const WEB_SCHEME: &str = "demoweb";
const WEB_URL: &str = "demoweb://index";
const INDEX: &str = include_str!("index.html");

fn current_session() -> Result<Arc<DemoSession>> {
    SESSION
        .read()
        .unwrap()
        .as_ref()
        .cloned()
        .ok_or_else(|| Error::from_reason("OpenHarmony app not initialized"))
}

fn current_app() -> Result<OpenHarmonyApp> {
    Ok(current_session()?.app.clone())
}

#[napi]
pub async fn demo_set_status_bar(request: WindowStatusBarRequest) -> Result<()> {
    WindowClient::new(&current_app()?)?
        .set_status_bar(request)
        .await
}

impl DemoSession {
    fn webview(&self, tag: &'static str) -> Result<WebviewClient> {
        let client = self.app.webview()?;
        let mut bound = self
            .bound_webviews
            .lock()
            .map_err(|_| Error::from_reason("Failed to lock demo WebView binding state"))?;
        if bound.contains(tag) {
            return Ok(client);
        }
        if tag == WEB_TAG {
            WebviewCallbacksBuilder::new(WEB_TAG)
                .on_navigation_request(|request| {
                    hilog_info!(format!("WebView navigation request => {}", request.url).as_str());
                    false
                })
                .on_download_start(|request| {
                    hilog_info!(format!(
                        "WebView download start => url={}, temp_path={:?}",
                        request.url, request.temp_path
                    )
                    .as_str());
                    WebviewDownloadStartResponse::allow(request.temp_path)
                })
                .on_download_end(|event| {
                    hilog_info!(format!(
                        "WebView download end => url={}, temp_path={:?}, success={}",
                        event.url, event.temp_path, event.success
                    )
                    .as_str());
                })
                .on_title_change(|event| {
                    hilog_info!(format!("WebView title => {}", event.title).as_str());
                })
                .build(&client)?;
        }
        client.custom_protocol(tag, WEB_SCHEME, |_url, _request, _is_main_frame| {
            let body: Cow<'static, [u8]> = Cow::Borrowed(INDEX.as_bytes());
            http::Response::builder()
                .status(200)
                .header("content-type", "text/html; charset=utf-8")
                .body(body)
                .ok()
        })?;
        // Proxies append declarations. Add the proxy last so retrying a failed
        // protocol binding never queues a second copy for this controller.
        WebviewJavascriptProxyBuilder::new(tag, "test")
            .add_method("test", |_tag, arguments| {
                hilog_info!(format!("WebView window.test.test => {arguments:?}").as_str());
            })
            .build(&client)?;
        bound.insert(tag);
        Ok(client)
    }
}

/// Demo: reports whether the `ohos.resource` wrapper has pushed the native resource manager
/// (it is installed from the Ability-scoped ArkTS `onInstall`, before UI rendering is required).
#[napi]
pub fn demo_resource_manager_ready() -> bool {
    current_app()
        .map(|app| app.resource_manager().is_some())
        .unwrap_or(false)
}

/// Demo: reads the top-level raw file directory through the native resource manager. Returns
/// the number of entries, or -1 when the `ohos.resource` plugin has not installed yet.
#[napi]
pub fn demo_resource_raw_dir_count() -> i32 {
    match current_app().ok().and_then(|app| app.resource_manager()) {
        Some(manager) => manager
            .with(|rm| rm.open_dir("", false))
            .map(|dir| dir.files.len() as i32)
            .unwrap_or(-1),
        None => -1,
    }
}

#[napi]
pub async fn demo_request_permission_from_main_thread() -> Result<Vec<i32>> {
    if MAIN_THREAD_DEMO_REQUESTED.swap(true, Ordering::SeqCst) {
        hilog_info!("main-thread demo request already triggered");
        return Ok(vec![]);
    }

    let results = current_app()?
        .request_permission("ohos.permission.MICROPHONE")
        .await?;
    let mut codes = Vec::with_capacity(results.len());
    for item in results {
        hilog_info!(format!(
            "main-thread demo permission result => permission: {}, code: {}",
            item.permission, item.code
        )
        .as_str());
        codes.push(item.code);
    }
    Ok(codes)
}

/// Worker -> TSFN -> ArkTS async plugin -> Rust future.
#[napi]
pub async fn demo_plugin_login() -> Result<String> {
    let bridge = current_app()?.bridge()?;
    let (sender, receiver) = oneshot::channel::<std::result::Result<String, String>>();

    std::thread::Builder::new()
        .name("bridge-login-worker".to_owned())
        .spawn(move || {
            let result = futures_executor::block_on(login_bridge::login_from_worker(bridge))
                .map_err(|error| error.to_string());
            let _ = sender.send(result);
        })
        .map_err(|error| Error::from_reason(format!("Failed to start login worker: {error}")))?;

    receiver
        .await
        .map_err(|_| Error::from_reason("Login worker stopped before returning a result"))?
        .map_err(Error::from_reason)
}

/// Synchronous plugins remain scoped to the N-API main-thread `Env`.
#[napi]
pub fn demo_plugin_sync_context(env: &Env) -> Result<String> {
    main_thread_bridge::inspect_from_napi_main_thread(&current_app()?, env)
}

/// Demo: native synchronous cookie read (`WebCookieManager.fetchCookieSync`
/// through `ohos-web-binding`). No ArkTS bridge round trip and no `Env` needed.
#[napi]
pub fn demo_webview_sync_cookies(url: String, incognito: bool) -> Result<String> {
    fetch_cookies_sync(&url, incognito, false)
}

/// Demo: main-thread synchronous URL read through the `ohos.webview-sync` sync
/// facade (`WebviewController.getUrl()`).
#[napi]
pub fn demo_webview_sync_url(env: &Env, id: String) -> Result<String> {
    current_app()?.get_url_sync(env, &id)
}

/// Worker -> TSFN -> ArkTS sync plugin -> Rust future. The same `demo.main-thread` plugin is
/// invoked from a Rust worker; execution still happens on the ArkTS main thread and the named
/// response is marshalled back over TSFN.
#[napi]
pub async fn demo_plugin_sync_from_worker() -> Result<String> {
    let bridge = current_app()?.bridge()?;
    let (sender, receiver) = oneshot::channel::<std::result::Result<String, String>>();

    std::thread::Builder::new()
        .name("bridge-sync-worker".to_owned())
        .spawn(move || {
            let result = futures_executor::block_on(tsfn_sync_bridge::inspect_from_worker(&bridge))
                .map_err(|error| error.to_string());
            let _ = sender.send(result);
        })
        .map_err(|error| Error::from_reason(format!("Failed to start sync worker: {error}")))?;

    receiver
        .await
        .map_err(|_| Error::from_reason("Sync worker stopped before returning a result"))?
        .map_err(Error::from_reason)
}

/// End-to-end self-check for the fault-injection plugin (migrated from the
/// former BridgeHost built-in): arms an error rule on `demo.login/authorize`
/// and expects the injected marker on the async dispatch path, does the same
/// for `demo.main-thread/inspect` through the sync-from-worker path, then
/// verifies clean retries after clearing the registry.
#[napi]
pub async fn demo_fault_injection_check() -> Result<String> {
    let app = current_app()?;
    let bridge = app.bridge()?;
    let fault = app.fault_injection()?;
    let error_rule = |plugin: &str, action: &str| FaultRuleWire {
        plugin_id: plugin.to_owned(),
        action: Some(action.to_owned()),
        outcome: FaultOutcomeWire {
            kind: "error".to_owned(),
            code: Some(77),
            message: Some("demo-fault-check".to_owned()),
            ms: None,
        },
        hits: Some(1),
    };

    // Async dispatch path: demo.login/authorize must fail with the marker.
    fault
        .set_fault_rule(error_rule("demo.login", "authorize"))
        .await?;
    let async_marker = match login_bridge::login_from_worker(bridge.clone()).await {
        Ok(token) => {
            return Err(Error::from_reason(format!(
                "async hook did not intercept: demo.login authorize succeeded ({token})"
            )))
        }
        Err(error) => error.to_string(),
    };
    if !async_marker.contains("77:demo-fault-check") {
        return Err(Error::from_reason(format!(
            "async hook failed with unexpected error: {async_marker}"
        )));
    }

    // Sync dispatch path (worker -> TSFN -> main thread): demo.main-thread/inspect.
    fault
        .set_fault_rule(error_rule("demo.main-thread", "inspect"))
        .await?;
    let sync_marker = match tsfn_sync_bridge::inspect_from_worker(&bridge).await {
        Ok(report) => {
            return Err(Error::from_reason(format!(
                "sync hook did not intercept: demo.main-thread inspect succeeded ({report})"
            )))
        }
        Err(error) => error.to_string(),
    };
    if !sync_marker.contains("77:demo-fault-check") {
        return Err(Error::from_reason(format!(
            "sync hook failed with unexpected error: {sync_marker}"
        )));
    }

    // Clear and retry both paths — no rule applies anymore.
    fault.clear_fault_rules().await?;
    let token = login_bridge::login_from_worker(bridge.clone())
        .await
        .map_err(|error| Error::from_reason(format!("async retry after clear failed: {error}")))?;
    let report = tsfn_sync_bridge::inspect_from_worker(&bridge)
        .await
        .map_err(|error| Error::from_reason(format!("sync retry after clear failed: {error}")))?;

    Ok(format!(
        "PASS async='{async_marker}' sync='{sync_marker}' retry=ok token={token} {report}"
    ))
}

/// `String` travels as the named `std.string` N-API type, without JSON serialization.
#[napi]
pub async fn demo_plugin_string() -> Result<String> {
    raw_bridge::echo_string(current_app()?.bridge()?, "hello from Rust").await
}

/// Bytes travel through the bridge as a Uint8Array, not a JSON number array or Base64 string.
#[napi]
pub async fn demo_plugin_bytes() -> Result<Vec<u8>> {
    raw_bridge::reverse_bytes(current_app()?.bridge()?, vec![1, 2, 3, 4]).await
}

/// A `#[napi(object)]` value crosses the bridge directly and keeps its explicit `demo.Profile`
/// type identity at the ArkTS plugin boundary.
#[napi]
pub async fn demo_plugin_profile() -> Result<raw_bridge::DemoProfile> {
    raw_bridge::bump_profile(
        current_app()?.bridge()?,
        raw_bridge::DemoProfile {
            user_id: "demo-user-1001".to_owned(),
            visit_count: 41,
        },
    )
    .await
}

#[napi]
pub fn toggle_back_press_intercept() -> bool {
    let current = BACK_PRESS_INTERCEPT_ENABLED.load(Ordering::SeqCst);
    let next = !current;
    BACK_PRESS_INTERCEPT_ENABLED.store(next, Ordering::SeqCst);
    hilog_info!(format!("back press intercept set to: {next}").as_str());
    next
}

/// Creates a WebView through the WebView plugin. Without a parent container handle the ArkTS
/// host mounts the WebView FrameNode into this module's component root (full-bleed default); it never touches
/// DefaultXComponent internals.
#[napi]
pub async fn create_demo_webview() -> Result<()> {
    let client = current_session()?.webview(WEB_TAG)?;
    client
        .create(
            WebviewCreateRequest::new(WEB_TAG)
                .transparent(true)
                .url(WEB_URL),
        )
        .await?;
    Ok(())
}

/// Demonstrates the normalized composition model: an RS-layer container node is created through
/// the built-in ohos.node plugin, the WebView FrameNode is attached under it via
/// `parent_node(...)`, and the whole tree is mounted into the module/component root.
#[napi]
pub async fn create_composed_demo_webview() -> Result<()> {
    let session = current_session()?;
    let mut previous = session.composed_container.lock().await;
    let client = session.webview(COMPOSED_WEB_TAG)?;
    let nodes = session.app.node()?;
    let container = nodes.create_container().await?;
    let mounted = async {
        client
            .create(
                WebviewCreateRequest::new(COMPOSED_WEB_TAG)
                    .parent_node(container)
                    .transparent(true)
                    .url(WEB_URL),
            )
            .await?;
        // Replacing a controller removes its WebView, not its caller-owned parent.
        if let Some(old) = *previous {
            nodes.dispose(old).await?;
        }
        nodes.mount_into_root(container).await
    }
    .await;
    if let Err(error) = mounted {
        let _ = nodes.dispose(container).await;
        return Err(error);
    }
    *previous = Some(container);
    hilog_info!(format!(
        "composed WebView mounted: container handle {container}, tag {COMPOSED_WEB_TAG}"
    )
    .as_str());
    Ok(())
}

/// Renders a WebView pinned to the bottom edge of the session surface instead of full-screen:
/// `y = "70%"` + `height = "30%"` keeps the full-bleed default intact for WebViews without an
/// explicit style. This proves the normalized model gives the caller full layout control.
#[napi]
pub async fn create_bottom_demo_webview() -> Result<()> {
    let client = current_session()?.webview(BOTTOM_WEB_TAG)?;
    client
        .create(
            WebviewCreateRequest::new(BOTTOM_WEB_TAG)
                .style(WebviewStyle {
                    x: None,
                    y: Some(Either::B("70%".to_owned())),
                    width: None,
                    height: Some(Either::B("30%".to_owned())),
                    visible: None,
                    background_color: Some("#00000000".to_owned()),
                })
                .url(WEB_URL),
        )
        .await?;
    Ok(())
}

/// Proves the Rust → WebView JavaScript path. The bridge waits for `onControllerAttached` before
/// calling ArkTS `WebviewController.runJavaScript`.
#[napi]
pub async fn evaluate_demo_webview_script(tag: Option<String>) -> Result<String> {
    let target = tag.as_deref().unwrap_or(WEB_TAG);
    current_app()?
        .webview()?
        .handle(target)
        .evaluate_script("document.title")
        .await?
        .ok_or_else(|| Error::from_reason("WebView JavaScript returned no value"))
}

#[napi]
pub async fn set_background_color(color: String, tag: Option<String>) -> Result<()> {
    let target = tag.as_deref().unwrap_or(WEB_TAG);
    current_app()?
        .webview()?
        .handle(target)
        .set_background_color(color)
        .await
}

#[napi]
pub async fn set_visible(visible: bool, tag: Option<String>) -> Result<()> {
    let target = tag.as_deref().unwrap_or(WEB_TAG);
    current_app()?
        .webview()?
        .handle(target)
        .set_visible(visible)
        .await
}

#[ability]
fn openharmony_app(app: OpenHarmonyApp) {
    if let Err(error) = app.set_touch_input_delivery(TouchInputDelivery::Both) {
        hilog_info!(format!("failed to configure demo touch input: {error}").as_str());
    }
    WebviewProtocol::register(
        WEB_SCHEME,
        WebviewProtocolOptions::Standard
            | WebviewProtocolOptions::CorsEnabled
            | WebviewProtocolOptions::CspBypassing
            | WebviewProtocolOptions::FetchEnabled
            | WebviewProtocolOptions::CodeCacheEnabled,
    )
    .expect("demo WebView scheme declaration must precede engine initialization");
    if let Err(error) = app.register_plugin(login_bridge::DemoLoginPlugin) {
        hilog_info!(format!("failed to register demo.login facade: {error}").as_str());
    }
    if let Err(error) = app.register_plugin(main_thread_bridge::DemoMainThreadPlugin) {
        hilog_info!(format!("failed to register demo.main-thread facade: {error}").as_str());
    }
    if let Err(error) = app.register_plugin(raw_bridge::DemoTypedPlugin) {
        hilog_info!(format!("failed to register demo.raw facade: {error}").as_str());
    }
    app.register_plugin(openharmony_ability_plugin_audio::AudioBridgePlugin)
        .expect("demo audio facade must be registered");
    app.register_plugin(
        openharmony_ability_plugin_accessibility::AccessibilityBridgePlugin::new(&app),
    )
    .expect("demo Accessibility facade must be registered");
    app.register_plugin(PermissionBridgePlugin)
        .expect("demo permission facade must be registered");
    app.register_plugin(AppControlBridgePlugin::new())
        .expect("demo app-control facade must be registered");
    app.register_plugin(WebviewBridgePlugin::new())
        .expect("demo WebView facade must be registered");
    // Register the main-thread-sync WebView facade the same way an embedding
    // runtime does. The demo ability lists the matching `WebviewSyncPlugin`
    // ArkTS factory; cookie reads use the native `ohos-web-binding` API and
    // need no bridge plugin at all.
    app.register_plugin(WebviewSyncBridgePlugin)
        .expect("demo WebView sync facade must be registered");
    app.register_plugin(WindowBridgePlugin)
        .expect("demo Window facade must be registered");
    if let Err(error) = app.register_plugin(DeepLinkBridgePlugin) {
        hilog_info!(format!("failed to register deep-link facade: {error}").as_str());
    }
    if let Err(error) = app.register_plugin(FaultInjectionBridgePlugin) {
        hilog_info!(format!("failed to register fault-injection facade: {error}").as_str());
    }
    if let Err(error) = app.register_plugin(AutostartBridgePlugin) {
        hilog_info!(format!("failed to register autostart facade: {error}").as_str());
    }
    if let Err(error) = app.register_plugin(openharmony_ability_plugin_url::UrlBridgePlugin) {
        hilog_info!(format!("failed to register url facade: {error}").as_str());
    }
    if let Err(error) = app.register_plugin(openharmony_ability_plugin_files::FilesBridgePlugin) {
        hilog_info!(format!("failed to register files facade: {error}").as_str());
    }
    if let Err(error) = app.register_plugin(ResourceBridgePlugin::new()) {
        hilog_info!(format!("failed to register resource facade: {error}").as_str());
    }
    app.register_plugin(SystemStateBridgePlugin::new())
        .expect("demo system-state facade must be registered");
    app.register_plugin(ClipboardBridgePlugin)
        .expect("demo clipboard facade must be registered");
    app.register_plugin(CertificateManagerBridgePlugin)
        .expect("demo certificate-manager facade must be registered");
    app.register_plugin(NotificationBridgePlugin)
        .expect("demo notification facade must be registered");
    app.register_plugin(NavigationBridgePlugin::new())
        .expect("demo navigation facade must be registered");
    hilog_info!(format!(
        "init context => module={:?}, base={:?}, cache={:?}, temp={:?}, pref={:?}, locales={:?}",
        app.module_name(),
        app.base_path(),
        app.cache_path(),
        app.temp_path(),
        app.pref_path(),
        app.preferred_locales()
    )
    .as_str());

    app.on_back_press_intercept(|| {
        let intercept = BACK_PRESS_INTERCEPT_ENABLED.load(Ordering::SeqCst);
        hilog_info!(format!("on_back_press_intercept => {intercept}").as_str());
        intercept
    });

    let permission_requested = AtomicBool::new(false);
    app.clone().run_loop(move |event| match event {
        Event::Create => {
            *SESSION.write().unwrap() = Some(Arc::new(DemoSession {
                app: app.clone(),
                bound_webviews: Mutex::default(),
                composed_container: Default::default(),
                location: Default::default(),
            }));
        }
        Event::SurfaceCreate => {
            hilog_info!("ohos-rs surface_create");
            if !permission_requested.swap(true, Ordering::SeqCst) {
                let app_for_permission = app.clone();
                std::thread::spawn(move || {
                    let result = futures_executor::block_on(
                        app_for_permission.request_permission(vec!["ohos.permission.CAMERA"]),
                    );
                    match result {
                        Ok(results) => {
                            for item in results {
                                hilog_info!(format!(
                                    "permission request result => permission: {}, code: {}",
                                    item.permission, item.code
                                )
                                .as_str());
                            }
                        }
                        Err(error) => {
                            hilog_info!(format!("permission request failed: {error}").as_str());
                        }
                    }
                });
            }
        }
        Event::Input(input) => match input {
            InputEvent::Ime(text) => {
                hilog_info!(format!("ohos-rs input_text: {text:?}").as_str());
            }
            InputEvent::XComponent(XComponentInputEvent::Mouse(mouse)) => {
                hilog_info!(format!("ohos-rs mouse: {mouse:?}").as_str());
            }
            InputEvent::ArkUi(ArkUiInputEvent::Axis(axis)) => {
                hilog_info!(format!("ohos-rs axis scroll: {axis:?}").as_str());
            }
            InputEvent::ArkUi(ArkUiInputEvent::Gesture(gesture)) => {
                hilog_info!(format!("ohos-rs system gesture: {gesture:?}").as_str());
            }
            _ => {
                hilog_info!("ohos-rs input");
            }
        },
        Event::WindowRedraw(_) => {
            hilog_info!("ohos-rs window_redraw");
        }
        Event::Destroy => {
            hilog_info!("ohos-rs: destroy");
            *SESSION.write().unwrap() = None;
        }
        event => {
            hilog_info!(format!("ohos-rs: {}", event.as_str()).as_str());
        }
    });
}

/// PR #65 capability demo: open an external URL through `ohos.url`.
#[napi]
pub async fn demo_open_url() -> Result<()> {
    current_app()?.open_url("https://www.openharmony.cn").await
}

/// PR #65 capability demo: open-file dialog through `ohos.files`.
#[napi]
pub async fn demo_file_dialog_open() -> Result<Vec<String>> {
    let options = FileDialogOptions::new(dialog_type::OPEN_FILE)
        .allow_many(true)
        .filters(vec![
            FileDialogFilter::new().name("Text").pattern("txt;md"),
            FileDialogFilter::new().name("Images").pattern("png;jpg"),
        ]);
    let response = current_app()?.show_file_dialog(options).await?;
    Ok(response.files)
}

/// PR #65 capability demo: save-file dialog through `ohos.files`.
#[napi]
pub async fn demo_file_dialog_save() -> Result<Vec<String>> {
    let options = FileDialogOptions::new(dialog_type::SAVE_FILE)
        .default_location("file://docs")
        .filters(vec![FileDialogFilter::new().name("PDF").pattern("pdf")]);
    let response = current_app()?.show_file_dialog(options).await?;
    Ok(response.files)
}

/// Repeated calls reuse one native player. The file stays borrowed until duplication completes.
#[napi]
pub async fn play_audio_demo() -> Result<()> {
    use openharmony_ability_plugin_audio::{AudioClient, AudioUpdateRequest};
    use std::{io::Write, os::fd::AsFd, path::PathBuf};
    let app = current_app()?;
    let directory = app
        .base_path()
        .ok_or_else(|| Error::from_reason("Ability files unavailable"))?;
    let path = PathBuf::from(directory).join("audio-demo.wav");
    let mut output =
        std::fs::File::create(&path).map_err(|error| Error::from_reason(error.to_string()))?;
    output
        .write_all(include_bytes!("../../../fixtures/audio/tone.wav"))
        .map_err(|error| Error::from_reason(error.to_string()))?;
    drop(output);
    let file = std::fs::File::open(path).map_err(|error| Error::from_reason(error.to_string()))?;
    AudioClient::new(&app)?
        .update(
            AudioUpdateRequest {
                player: "demo".into(),
                replace: true,
                release: false,
                play: true,
                volume: 0.9,
                report_errors: true,
                label: "Demo tone".into(),
            },
            Some(file.as_fd()),
        )
        .await
}

async fn update_audio_demo(play: bool, release: bool) -> Result<()> {
    use openharmony_ability_plugin_audio::{AudioClient, AudioUpdateRequest};
    let app = current_app()?;
    AudioClient::new(&app)?
        .update(
            AudioUpdateRequest {
                player: "demo".into(),
                replace: false,
                release,
                play,
                volume: 0.9,
                report_errors: true,
                label: "Demo tone".into(),
            },
            None,
        )
        .await
}

#[napi]
pub async fn pause_audio_demo() -> Result<()> {
    update_audio_demo(false, false).await
}

#[napi]
pub async fn resume_audio_demo() -> Result<()> {
    update_audio_demo(true, false).await
}

#[napi]
pub async fn release_audio_demo() -> Result<()> {
    update_audio_demo(false, true).await
}
