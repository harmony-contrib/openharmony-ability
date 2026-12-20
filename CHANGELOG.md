# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

- Allow `native_ability` (and its local unit tests) to compile against pre-API-26 SDK declarations
  (such as HarmonyOS 6.1.1 / API 24) by typing the guarded `zLevelAboveParentLoosened` assignment
  through a local `SubWindowOptions` extension. Runtime behavior is unchanged: the field is still
  only set when `deviceInfo.sdkApiVersion >= 26` (#167).
- **Breaking (behavioral)**: a failed window-creation settlement (`registered = false`) is now
  terminal. `OpenHarmonyApp::is_window_ready` returns `false` and `is_window_failed` returns `true`
  for a failed window until the same id settles successfully or the session resets;
  `take_window_failed` and `take_failed_window_ids` report each failure once without clearing the
  terminal failed state. A synchronous `create_os_window` TSFN dispatch failure no longer leaves a
  failed marker for an id the caller never received.
- Add `MenuClient::is_active()` and `StatusBarClient::is_active()` so downstream menu and tray
  adapters (such as `muda` and `tray-icon`) can detect retired session clients and rebuild them when
  an Ability session is recreated.
- `NativeAbility.onPrepareToTerminate` / `onPrepareToTerminateAsync` (invoked by the system for
  Ability pre-termination when the host declares `ohos.permission.PREPARE_APP_TERMINATE`, such as
  Dock/system close on API 15+ or Ability close on API 12–14; API 15+ title-bar close buttons
  continue to route through per-window `windowWillClose`) run the lifecycle `onPrepareToTerminate`
  probes before calling `requestWindowClose`, so an app-level probe veto stops termination before
  `CloseRequested` is dispatched. Independent windows (`NativeWindowAbility`) keep the per-window
  close flow only.
- `reveal-in-dir` uses the implicit vendor-neutral `ohos.want.action.viewData` Want targeting
  `uri: "filemanager://openDirectory"` (`parameters.fileUri` + `external_storage_uuid: "LOCAL"`),
  with explicit error mapping for unsupported and invalid-context results.
- **Breaking**: `StageEventType` no longer implements `From<i32>`; use `TryFrom<i32>` instead.
  Unknown stage-event codes now return the raw value so the lifecycle dispatcher can log and
  drop the event instead of panicking.
- **Breaking (behavioral)**: `ohos.app-control` `terminate` returns `accepted` before requesting
  `terminateSelf()`; the exit code is no longer delivered to the system (the synchronous process
  exit was treated as SIGABRT/cppcrash by appspawn). See the plugin package changelogs.
- **Removed** the global-shortcut plugin pair (`openharmony-ability-plugin-global-shortcut` and
  `@ohos-rs/ability-plugin-global-shortcut`). The facade had no UIAbility/window/UIContext or
  N-API `Env` dependency and only wrapped the system hotkey API; Rust callers can use
  `ohos-multi-modal-input-binding`'s `HotkeySpec` / `HotkeyMonitor` / `system_hotkeys()` directly
  (enable its `api-14` feature only in builds whose minimum API is 14 or higher), and ArkTS
  callers can use `inputConsumer` from `@kit.InputKit` directly. The `ohos.global-shortcut`
  bridge protocol, including its operation-generation wire fields, is gone.
- **Removed** the `ohos.process` plugin pair (`openharmony-ability-plugin-process` and
  `@ohos-rs/ability-plugin-process`). Worker-thread restarts are available through
  `AppControlClient::restart` in `ohos.app-control`; the `Env`-based app-control methods are
  unchanged. `restart` keeps the platform preconditions: the Ability must be in the foreground
  (on top of the UI, otherwise the call fails with 16000053), and back-to-back restarts within
  3 seconds fail with 16000064. The app-control README documents the `Result<i32>` →
  `Result<()>` migration and the removal of the `recoverable`/`enableAppRecovery` setup.
- Add the `ohos.audio` plugin pair (`openharmony-ability-plugin-audio` and `@ohos-rs/ability-plugin-audio`) for reusable `AVPlayer` media-file playback with borrowed file-descriptor duplication.
- Add WebView `scale-change` and `fullscreen-change` events (page zoom and element fullscreen
  requests) and document both named events in the contract table.
- Query the ArkWeb engine version (`arkweb_engine_version`) through
  `ohos-web-binding`'s `WebEngine` API behind the opt-in `api-20` / `api-23`
  crate features. Builds without the feature never reference the symbol and
  return an error. The feature is the only gate: the symbol is a direct
  `libohweb` extern and OpenHarmony's musl loader resolves it eagerly, so
  enable `api-20` only for API 20+ targets; an older system fails at load
  time. The API 23+ evergreen flag only appends an informational suffix.
- Clear native scheme handlers when a WebView controller is retired or removed, so a recycled
  native tag cannot inherit another controller's protocols.
- Route key events forwarded from ArkTS `onKeyPreIme` through the main-thread input queue: the
  entry requires the NAPI main thread and keeps queue ordering instead of re-entering the
  event handler directly. The forward travels over
  `ApplicationLifecycle.keyboardEventCallback.onKeyEvent` (optional on the ArkTS side for older
  `.so` builds) instead of a dedicated macro-generated `notify_key_event` free function, so
  `#[ability]` modules gain no extra top-level N-API export.
- Route https interception natively: protocols assigned to a WebView (create-time
  `https_intercept_protocol_list` or late `register_https_intercept`) are served by an ArkWeb
  `https` scheme handler installed per controller, so `https://<protocol>.localhost[:port]`
  requests reach the Rust callback synchronously without an ArkTS bridge round trip; all other
  requests fall through to the network stack. The callback receives the request method and the
  request headers ArkWeb reports, and can return extra response headers to ArkWeb. Late
  registration from a worker is routed to the N-API main thread before an attached controller is
  reconfigured.
- **Breaking**: `WebviewCallbackOptions` gains `scale_change` / `full_screen_change`.
  Struct literals that enumerate every field must add them; the `Default` impl only covers
  `..Default::default()` construction.
- Fix WebView layout and lifecycle edge cases: keep the builder wrapper hit-test-transparent and
  visibility-synced, keep viewport-managed webviews positioned by their viewport, ignore
  non-finite bounds, serialize `print-pdf` per webview and scope its task table per surface,
  and key the focus / blur-refresh registries by window with per-controller ownership checks.
- Match native styling for sub-window title bars, with system theme colors, focus feedback
  and decoration-button availability.
- Fix the Float-window restore button for apps targeting API 12/13.
- Move WebView cookie reads, writes and clearing to the native ArkWeb `CookieManager` through
  `ohos-web-binding`; ArkTS retains only the API 23+ structured cookie listings and `get-url`. The
  `cookies-with-url`, `set-cookie`, `default-set-cookie`, `clear-cookies` and
  `default-clear-cookies` bridge actions are removed.
- Add multi-display enumeration (`display_layout`), per-window `drawableRect` geometry and native
  window/pointer fast paths (`api-14`..`api-22`), creation-settlement gating for `create_os_window`
  (covering sub-windows and `NativeWindowAbility`), PC/2in1 `Event::PrepareToTerminate`, and
  request-correlated `AppControlClient::set_color_mode`.
- **Breaking**: `Event::{WindowDestroy, GainedFocus, LostFocus}` carry `window_id` (`0` = primary),
  `OpenHarmonyApp::cursor_position` returns `Result<(f64, f64), CursorUntracked>` (using
  `virtual_pixel_ratio`), and `set_window_rect` / `decor_height*` are replaced by
  `set_window_rects(window_id, outer, drawable)`. See the
  [ability crate changelog](crates/ability/CHANGELOG.md).
- Tighten the native module N-API ABI (#144) by removing all remaining top-level free-function
  exports (`update_cursor_position`, `notify_window_close`, `notify_window_status`,
  `read_continue_snapshot`, `is_desktop_device`, `register_create_sub_window_tsfn`, and
  `#[ability]`'s `notify_native_window_close`) and their module-level global statics in favor of
  session-scoped `ApplicationLifecycle` callbacks, `BridgeBindings.createSubWindow`, and
  first-class `Event::{WindowCloseRequested, WindowStatusChanged}` variants.
- Optimize `OpenHarmonyApp::cursor_position()` across API tiers (#144): API 12 routes `vp` samples
  into per-session `CursorTracker`; `api-15` observes native window mouse events directly in Rust
  via `ohos-window-manager-binding` 0.2 `Window::on_mouse_event` (suppressing `.onMouse` N-API
  calls); `api-20` queries `ohos_multi_modal_input_binding::pointer_location` on demand with
  multi-display origin offset and unfocused cache fallback.
- **Breaking**: `drain_pending_window_closes` / `drain_pending_window_status` are replaced by
  `Event::WindowCloseRequested { window_id }` / `Event::WindowStatusChanged { window_id, status }`,
  and continuation snapshot data is stored directly on `OpenHarmonyApp`
  (`is_continuation_restore`, `take_continuation_data`, `set_continue_snapshot`); the separate
  continuation facade crate was removed.

### Added

- Add stable check IDs (`BRIDGE-01` through `RESOURCE-01`) and action IDs to the demo cards,
  document them in the demo README test map, and add configurable JSON click scenarios under
  `demo/scenarios/` with a local runner (`pnpm run demo:smoke`). The default scenario covers
  launch, async login, WebView mount, JavaScript evaluation, dynamic Hide/Show labels, and tab
  persistence; a second example drives the Bridge safe suite and result reset.
- Add `Run safe bridge suite` and `Clear results` to the Bridge tab, sequencing six
  non-destructive checks and resetting only their in-memory UI results.
- Surface Deep Link initial/latest URI reads and the Autostart status query with demo-only native
  wrappers and Platform cards; record the full registered/not-registered plugin coverage map and
  leave AppControl's destructive actions out of automated checks.
- Add a dark color resource set, bilingual `demo_*` string resources and localized tab/card copy.
  Runtime result strings from Rust and platform errors remain verbatim.
- Add the safe PLATFORM-09 color-mode card and demo-only `AppControlClient::set_color_mode`
  wrapper for dark, light, and follow-system modes with an explicit restore of the mode captured
  before the first change. Terminate, restart, and hide remain outside automation.
- Add `platform-safe.json` and `platform-color-mode.json` scenarios for announcement delivery,
  both Deep Link reads, Autostart, theme switching, and mode restoration.
- Add PLATFORM-10 accessibility-state reads, PLATFORM-11 window avoid-area queries, and
  pause/resume/release controls on the audio card, with a `platform-diagnostics` scenario.
- Register `SystemStatePlugin` in the demo, add demo-only read wrappers and PLATFORM-12 for
  thermal, display, available-area, code-directory, network, and power snapshots, and add the
  `platform-system-state` scenario. Declare the `GET_NETWORK_INFO` permission used by the
  network query.
- Register `ClipboardPlugin` and `NotificationPlugin` in the demo and add PLATFORM-13/14 for
  clipboard write/read/clear and notification show/dismiss. These permission- or
  side-effect-gated paths stay manual and are documented in the verification matrix.
- Add the PLATFORM-15 window-rectangle query through the existing Window plugin, with the
  `platform-window` scenario. Files `file_icon` and sandbox `trash_item` returned platform errors
  on the test device, so they are documented as limitations rather than shipped as failing cards.
- Add PLATFORM-16 capability probes for conditional menu, navigation, statusbar, account, and
  updater surfaces using syscap, API level, and device type, with the `platform-capabilities`
  scenario. The probes do not register those plugins or open external service UI.
- Register `NavigationPlugin` and add PLATFORM-17 tabs show/select/close, PLATFORM-18 Window
  prompt with Cancel dismissal, and PLATFORM-19 URL scheme declaration check with a viewData
  skill for `ohos-ability-demo`. Add `platform-navigation` and `platform-interactions` scenarios.
- Add [demo/DEVICE-VERIFICATION.md](demo/DEVICE-VERIFICATION.md) with the complete MatePad Pro
  12-inch tablet baseline (13/13 scenarios, 180/180 steps) and a pending phone section for the
  next device.

### Changed

- Redesign the unified demo as `Native Bridge Lab`: regroup checks into Bridge, WebView, Platform,
  and Resource tabs; give every card an explicit mechanism, pass condition, status badge, and raw
  result; keep the main-window native surface alive across tab changes; and make the sub-window
  layout usable on phone and tablet screens.
- Split the demo page shell, headers, native surface, and each tab into dedicated ArkTS
  components with a typed demo-only run-state model; async results now persist across tab changes
  without changing any library contract.
- Increase interactive targets to at least 44vp, subscribe to system avoid-area changes, center
  content at a 1100vp maximum width, and switch Bridge/Platform cards to two columns on wide
  screens. All light/dark text and status color pairs used by the demo meet 4.5:1 contrast.
- Give every card a localized Reference footer naming the plugin, method, and API or capability
  that it exercises.
- Refresh the embedded WebView page with a compact status card, clear action hierarchy,
  responsive spacing, and light/dark color-scheme support while preserving the existing
  JavaScript hooks and page title.
- Add a shared Hide details / Show details toggle that hides card verification and reference
  blocks for a compact view, and replace the large hero with a compact title header that stays
  pinned above the tab bar while the tab content scrolls underneath.
- Add per-tab instant search over check IDs, eyebrows, localized copy, verify conditions, and
  References, with a shared query and explicit clear button. Add an `inputText` scenario action
  and a `search-filter` scenario.

### Fixed

- Refresh dynamic demo action labels (Hide/Show WebView, Back Press toggle, ContentSlot
  mount/release) after state changes, and keep the Bridge suite controls disabled while another
  check is running.
- Make the demo audio card report the accepted update separately from scheduled playback, use a
  longer 1.2-second tone at 90% volume, and append a ringer-mode hint when the notification stream
  may be muted. The accessibility announcement card now notes when its service is disabled.
- Respect ancestor scroll clipping when the device smoke locates a button, and add a `scroll`
  scenario action so expanded card results can be brought into view before assertions.

### Docs

- Add `demo/README.md` and `demo/README.zh-CN.md` with a quick-start guide, a card-by-card test
  map, device run instructions, signing guidance, plugin coverage matrix, scenario schema and
  actions, an automated-versus-manual verification matrix, troubleshooting for audio ringer/notification
  volume and accessibility announcements, and rules for adding checks; link them from the matching
  English and Chinese root READMEs.

### Tests

- Add `pnpm run test:demo` host tests for check-ID/document synchronization, light/dark contrast
  and color-key parity, localized resource coverage, 44vp targets, scenario validation, and the
  device layout-parser fixtures, and run it in the PR lint workflow.
- Add a repeatable `pnpm run demo:smoke` device runner for ordered JSON scenarios. It locates
  controls by stable action ID or rendered text, scrolls inside the active list, waits for
  dynamic labels, never grants OS permission prompts, and can capture milestone screenshots.
  The runner rejects unknown flags, supports `--validate`, `--list`, and `--help` without a device,
  and `waitForText` accepts candidate lists plus optional automatic scrolling.

## [1.0.0-beta.3]

All 24 Rust crates and 21 ArkTS HAR packages now share `1.0.0-beta.3`.
Package changelogs below contain capability-specific notes and existing release history.

### Runtime and platform integration

- Add desktop/mobile multi-window support, native Float-window pages, display selection and
  window attachment tracking. Route native surfaces, input, redraw, resize, focus and close
  events by window ID, with per-window geometry, avoid areas and IME state.
- **Breaking**: Rust `Event::WindowResize` changes to `{ window_id, size }`. Update event matches
  and handle the new sub-window event variants when integrating an application event loop.
- Extend `#[ability]` with sub-window rendering/close exports and initialize SDK/distribution API
  versions before application setup. Add a process initializer shared by Rust and C/SDL modules.
- Add opt-in ArkUI keyboard snapshots/key consumption, mouse cancellation, stylus and native
  file drag/drop features. Add cursor-grab helpers and improve IME, wake and frame delivery.
- Deliver launch URIs, Want parameters and continuation state through the app session; support
  source-side continuation snapshots and target-side cold/warm window-stage restoration.
- Add generic host dispatch hooks for optional interception plugins. Interactive bridge calls
  can opt into a five-minute timeout; ordinary calls retain the 15-second default.

### Plugins

- Add accessibility, Huawei Account, startup settings, clipboard, deep-link, fault-injection,
  menu, notification, status-bar, system-state and AppGallery updater
  packages, plus Rust continuation and screenshot facades.
- Expand WebView support with DOM storage, initialization scripts, URL/header/HTML loading,
  controller settings, HTTPS interception, async custom protocols, page/drag/window callbacks,
  PDF generation/printing, snapshots, viewport capture and pixel-color queries.
- Expand window control with decorations, transparency, focus/fullscreen, geometry/limits,
  state/title/topmost/attention, IME and cursor operations, anchored prompts, stacking queries
  and RGBA custom cursors/window icons.
- Add Ability hide/show and application color-mode control, suggested save-file names, installed
  URL-scheme checks, file opening and directory reveal.
- **Configuration**: clipboard factories require an application-specific `metadataMimeType`;
  notification factories require the application's response `scheme`. Keep these values in
  the application's factory configuration.
- Startup enable/disable requests open system settings for user choice. Screenshot delegates
  to the WebView plugin; continuation uses core lifecycle state and needs no separate HAR.

### Fixes

- Release render callbacks and gestures before disposing ArkUI roots, including sub-window roots.
- Resolve the event-loop waker at wake time so proxies created before lifecycle initialization
  can deliver worker-thread events once setup completes.
- Preserve menu dropdown state and refresh menus on opening; render separators/shortcut labels
  and match accelerators with the correct modifiers.
- Allow folder selection on capable devices without a 2-in-1 allowlist, retain API guards for
  selected-filter queries and include platform details in file-dialog errors.
- Defer platform color-mode changes to avoid reentrant configuration-update deadlocks.
- Harden WebView controller readiness, callback identity checks and cleanup across failed
  creation, replacement and plugin disposal; release temporary snapshot image resources.
- Use the consistent `ohos.system-state` plugin ID/type-name namespace and clean up platform
  event subscriptions with their owning session.

### Workspace and development commands

- Centralize Rust package version, edition `2021` and license `MIT OR Apache-2.0` in
  `workspace.package`; use workspace-managed versions for internal Cargo dependencies.
- Align ArkTS package versions and switch internal HAR dependencies to `workspace:*` through
  `ohpm-workspace.yaml`, including the demo's source-package dependencies.
- Use `ohpm-rs pack --workspace --output dist` through `npm run pack`; remove the duplicate
  shell, batch and PowerShell packaging wrappers.
- Install `ohpm-cli` 0.3.0 during dependency setup and use the Node `install:ohpm` wrapper for
  workspace/demo dependency installation.
- Keep `npm run format` for manual formatting and prek for hooks/checks; remove the separate
  format-check and runtime-regression scripts. CI invokes `npm run prek -- --all-files` and
  `npm run lint:rs` for the supported OHOS targets.

### Package changelogs

| Component | Rust | ArkTS |
| --- | --- | --- |
| Core runtime | [crate](crates/ability/CHANGELOG.md) | [@ohos-rs/ability](native_ability/CHANGELOG.md) |
| Entry macro | [crate](crates/derive/CHANGELOG.md) | — |
| accessibility | [crate](crates/plugin-accessibility/CHANGELOG.md) | [HAR](plugins/accessibility/CHANGELOG.md) |
| account | [crate](crates/plugin-account/CHANGELOG.md) | [HAR](plugins/account/CHANGELOG.md) |
| app-control | [crate](crates/plugin-app-control/CHANGELOG.md) | [HAR](plugins/app-control/CHANGELOG.md) |
| audio | [crate](crates/plugin-audio/CHANGELOG.md) | [HAR](plugins/audio/CHANGELOG.md) |
| autostart | [crate](crates/plugin-autostart/CHANGELOG.md) | [HAR](plugins/autostart/CHANGELOG.md) |
| clipboard | [crate](crates/plugin-clipboard/CHANGELOG.md) | [HAR](plugins/clipboard/CHANGELOG.md) |
| deep-link | [crate](crates/plugin-deep-link/CHANGELOG.md) | [HAR](plugins/deep-link/CHANGELOG.md) |
| fault-injection | [crate](crates/plugin-fault-injection/CHANGELOG.md) | [HAR](plugins/fault-injection/CHANGELOG.md) |
| files | [crate](crates/plugin-files/CHANGELOG.md) | [HAR](plugins/files/CHANGELOG.md) |
| menu | [crate](crates/plugin-menu/CHANGELOG.md) | [HAR](plugins/menu/CHANGELOG.md) |
| navigation | [crate](crates/plugin-navigation/CHANGELOG.md) | [HAR](plugins/navigation/CHANGELOG.md) |
| notification | [crate](crates/plugin-notification/CHANGELOG.md) | [HAR](plugins/notification/CHANGELOG.md) |
| permission | [crate](crates/plugin-permission/CHANGELOG.md) | [HAR](plugins/permission/CHANGELOG.md) |
| resource | [crate](crates/plugin-resource/CHANGELOG.md) | [HAR](plugins/resource/CHANGELOG.md) |
| statusbar | [crate](crates/plugin-statusbar/CHANGELOG.md) | [HAR](plugins/statusbar/CHANGELOG.md) |
| system-state | [crate](crates/plugin-system-state/CHANGELOG.md) | [HAR](plugins/system-state/CHANGELOG.md) |
| updater | [crate](crates/plugin-updater/CHANGELOG.md) | [HAR](plugins/updater/CHANGELOG.md) |
| url | [crate](crates/plugin-url/CHANGELOG.md) | [HAR](plugins/url/CHANGELOG.md) |
| webview | [crate](crates/plugin-webview/CHANGELOG.md) | [HAR](plugins/webview/CHANGELOG.md) |
| window | [crate](crates/plugin-window/CHANGELOG.md) | [HAR](plugins/window/CHANGELOG.md) |
