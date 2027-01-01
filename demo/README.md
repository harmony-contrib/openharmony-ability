# Native Bridge Lab (demo)

English | [简体中文](README.zh-CN.md)

`demo` is the unified, runnable showcase for `openharmony-ability`. It is not a product UI:
each card isolates one path across the `demo_native` or `demo_sub_native` module, states what it
verifies, and reports the actual result of the latest run.

The app is organized as four tabs: **Bridge**, **WebView**, **Platform**, and **Resource**. The
`demo_native` component root stays in the tree so it is not torn down when switching tabs. It is
kept at a minimal size on other tabs and expands into a live preview on the WebView tab.

## Quick start

Prerequisites: DevEco Studio and its HarmonyOS SDK, pnpm, an unlocked arm64 device connected over
USB, and `ohrs` available after installing the workspace dependencies. The commands below use
Windows paths; substitute your DevEco Studio/SDK locations on other hosts.

1. Install workspace dependencies and build/copy both native modules:

```powershell
pnpm install --frozen-lockfile

Push-Location rust_example\demo_native
ohrs build --arch arm64
Pop-Location
Copy-Item rust_example\demo_native\dist\arm64-v8a\libdemo_native.so demo\entry\libs\arm64-v8a\

Push-Location rust_example\demo_sub_native
ohrs build --arch arm64
Pop-Location
Copy-Item rust_example\demo_sub_native\dist\arm64-v8a\libdemo_sub_native.so demo\entry\libs\arm64-v8a\
```

2. Open `demo` in DevEco Studio and enable **File > Project Structure > Signing Configs >
   Automatically generate signature**. This writes machine-local signing data into
   `demo/build-profile.json5`; do not commit it.

3. Build the signed HAP, install it, and start the demo:

```powershell
$env:DEVECO_SDK_HOME = 'C:\Program Files\Huawei\DevEco Studio\sdk'
Push-Location demo
& 'C:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.bat' assembleHap --mode module -p product=default -p module=entry@default -p buildMode=debug --no-daemon
Pop-Location

hdc install -r demo\entry\build\default\outputs\default\entry-default-signed.hap
hdc shell "aa start -a EntryAbility -b com.ohos.ability_demo -m entry"
```

See [Run on a device](#run-on-a-device) for detailed setup, signing, and troubleshooting.

## Reading a card

Every `DemoCard` uses the same structure:

- **Eyebrow** — the bridge path or platform API being exercised, such as `ASYNC PLUGIN` or
  `NODE CONTENT SLOT · API 20`.
- **Title and description** — the user-visible operation and the mechanism behind it.
- **What this verifies** — the concrete pass condition for the card.
- **Reference** — the plugin, method, and API/capability exercised by the card, so a result can be
  traced back to the library surface.
- **Actions** — one or more buttons that trigger the check. Controls that need a mounted WebView
  stay disabled until a mount succeeds, with a short explanation.
- **Status and result** — most badges show `Not run`, `Running`, `Passed`, or `Failed`.
  PLATFORM-20 reports `Granted` or `Not granted` and uses `Failed` for errors and unknown statuses.
  Results are kept in memory for the current page instance.

The compact title header and the tab bar stay pinned above the scrolling content. Use the
header's **Hide details / Show details** button to hide the What this verifies and Reference blocks
for a compact view. The setting is shared by all cards and survives tab switches for the current
app session.

## Search and sort

Each tab has a search field above its section intro. Typing filters that tab's cards immediately by
Check ID, eyebrow, localized title, description, verify condition, and Reference. Multiple words
are ANDed. The query is shared by all tabs, so switching tabs keeps the filter; the Clear button
restores the full tab. Filtering only changes visibility and never resets check results or state.

Use **↑ Ascending** or **↓ Descending** beside the search field to order matching cards by the
number in their ID. All tabs share the direction until the app restarts. BRIDGE-08 stays above
the grid when it matches the search. The WEBVIEW-03 preview moves and hides with its card.

`Passed` means the Rust call and its ArkTS acceptance checks returned without throwing. System
dialogs, notification permissions, and external app switches still need to be observed on the
device; the card is not a replacement for the device logs.

## Test map

### Bridge

| ID | Card | Path under test | Pass signal |
| --- | --- | --- | --- |
| BRIDGE-01 | Worker login round-trip | Rust worker → TSFN → `DemoLoginPlugin` Promise → Rust future | The named `demo.login` provider result returns to Rust. |
| BRIDGE-02 | Main-thread inspection | `with_main_thread_bridge(...).call_sync` → `DemoMainThreadPlugin` | The response reports an active UI context and `sync-main-thread`. |
| BRIDGE-03 | Worker-originated sync call | Rust worker → TSFN → main-thread sync plugin → worker | The worker receives the result while execution stays on the main thread. |
| BRIDGE-04 | String and byte-array round-trip | `std.string` and `std.bytes` through `DemoTypedPlugin` | The string is echoed and the reversed bytes match the expected order. |
| BRIDGE-05 | Custom `demo.Profile` round-trip | Application-defined `#[napi(object)]` request and response | `visitCount` increments and the named object returns intact. |
| BRIDGE-06 | Dispatch-hook self-check | `ohos.fault-injection` async and sync dispatch hooks | Injected failures are observed, rules are cleared, and retries succeed. |
| BRIDGE-07 | Native interceptor state | `toggleBackPressIntercept` and ArkUI `onBackPress()` | The toggle flips the Rust flag and the next back press uses that state. |
| BRIDGE-08 | Run the Bridge checks in order | `Run safe bridge suite` composes BRIDGE-01 through BRIDGE-06 | The summary reports 6/6 passed; `Clear results` returns every card to Not run without toggling the back interceptor. |

### WebView

| ID | Card | Path under test | Pass signal |
| --- | --- | --- | --- |
| WEBVIEW-01 | Mount a native WebView | `createDemoWebview`, composed node-tree, and bottom-pinned variants | The surface header says `WebView mounted` and the `demoweb://index` page renders. |
| WEBVIEW-02 | Style, script, and sync queries | Background change, JavaScript evaluation, sync cookie and URL reads, visibility | Each action updates the live WebView or returns a sync query result. |
| WEBVIEW-03 | Host a native NodeContent | API 20 `demoNativeWebview()` plus ArkUI `ContentSlot` mount/release | The ContentSlot surface appears below the card and disappears after release. |
| WEBVIEW-04 | Open a second native session | `demo_sub_window` → `pages/SubWindowPage` → `demo_sub_native` | A second window opens with an independent DefaultXComponent and runtime. |

The WebView runtime card stays disabled until a lifecycle card reports a successful mount.
`demo_sub_window` has its own controls for mounting a WebView, querying its keyboard inset, and
closing the window.

### Platform

| ID | Card | Path under test | Pass signal |
| --- | --- | --- | --- |
| PLATFORM-01 | Status bar appearance | `ohos.window` status-bar request through `WindowBridgePlugin` | Requested status colors match while navigation-bar properties stay unchanged. |
| PLATFORM-02 | Microphone request | Async `ohos.permission.MICROPHONE` request from Rust | The system prompt runs once and returned result codes appear in the card. |
| PLATFORM-03 | Announcement and reduced motion | `ohos.accessibility` announcement and API 23 motion observation | The announcement call resolves, observation starts, and stopping it retires the observation. The announcement is only spoken while a screen reader/accessibility service is active; the card appends a hint when it is off. |
| PLATFORM-04 | Open an external link | `ohos.url` / `context.openLink` | The system browser handoff resolves without a plugin error. |
| PLATFORM-05 | Play the bundled demo tone | `ohos.audio` AVPlayer update with a 1.2s bundled WAV at 90% volume | The update is accepted and playback is scheduled. Pause, Replay (restarts a paused or completed session from 0ms without a new source), and Release update the same named session; the card warns when the ringer is silent/vibrate because the plugin uses `STREAM_USAGE_NOTIFICATION`. |
| PLATFORM-06 | Structured open and save dialogs | `ohos.files` picker options | Selected or saved paths, or cancellation, return to the card. |
| PLATFORM-07 | Read session want URIs | `DeepLinkClient::get_initial_uri` / `get_latest_uri` without consuming | Both calls resolve; an empty URI is a valid "no URI delivered" result. |
| PLATFORM-08 | Query autostart status | `AutostartClient::is_enabled` | The query resolves; `false` is accepted when the device or API level is unsupported. |
| PLATFORM-09 | Safe color mode | AppControl `set_color_mode` through `AppControlClient` | The requested dark/light/follow-system mode applies; Restore previous returns to the mode captured before the first change. Terminate/restart/hide are never used. |
| PLATFORM-10 | Accessibility state | `AccessibilityClient::get_font_scale`, `is_open_accessibility`, `is_touch_explore_enabled` | Each read-only query resolves and reports the current value; a system-permission rejection is shown as an error. |
| PLATFORM-11 | Avoid-area query | `WindowClient::query_avoid_area` for system, keyboard, and navigation indicators | Each query returns visibility and edge sizes; values are platform pixels and may be zero when hidden. |
| PLATFORM-12 | System state snapshot | `SystemStateClient::thermal_level`, `displays`, `available_area`, `bundle_code_dir`, `network_status`, `power_status` | Each read-only query returns its snapshot; `network_status` requires the declared `GET_NETWORK_INFO` permission. |
| PLATFORM-13 | Clipboard round-trip | `ClipboardClient::write_text`, `read_text`, `clear` through the clipboard facade | Write/clear update the system clipboard; read returns text or surfaces the platform authorization error. Writes overwrite the clipboard. |
| PLATFORM-14 | Notification show and dismiss | `NotificationClient::show`, `dismiss` | The platform returns an accepted boolean; display and tap routing depend on notification permission and runtime settings. |
| PLATFORM-15 | Window geometry | `WindowClient::get_window_rects` | Main window and drawable rectangles report width, height, left, and top without changing window state. |
| PLATFORM-16 | Conditional capability gate | `canIUse`, `deviceInfo.sdkApiVersion`, and `deviceInfo.deviceType` for menu/navigation/statusbar/account/updater | Each probe reports `supported=true/false` and its basis without invoking unregistered plugins or opening account/update UI. |
| PLATFORM-17 | Navigation tabs | `NavigationClient::set_tabs`, `select_tab`, `close_tabs` | The two-tab bottom bar appears, selects the second tab, and is removed again; use Close tabs to restore the page. |
| PLATFORM-18 | Window prompt | `WindowClient::show_prompt` with OK/Cancel (API 19+) | On API 19+, the result is button index 0 or 1 and tapping Cancel or outside dismisses the prompt; older SDKs report the API 19+ guard. |
| PLATFORM-19 | URL scheme declaration | `UrlClient::check_url_scheme("ohos-ability-demo")` | The viewData scheme declared by EntryAbility resolves; undeclared schemes return an error. |
| PLATFORM-20 | Permission lifecycle | `PermissionClient::check_status`, `request_permission`, `request_permission_in_settings` | Request the microphone first. After denial or revocation, retry through settings (API 12+). Both actions refresh the status and skip prompts when already granted. |
| PLATFORM-21 | Battery level and charging | `SystemStateClient::battery_status` from `batteryInfo` | Battery is 0–100; charging state and plugged type report the platform enum values and refresh after a charger change. |
| PLATFORM-23 | Toast feedback | Demo-local `show_toast` using `app.with_ui_context_for(0, ...)` and `UIContext.getPromptAction().showToast` | Two buttons call with the platform default duration and 2000 ms. Message must be non-blank; explicit duration must be 1500–10000 ms. The card only says the platform call returned; visually confirm the toast. |
| PLATFORM-24 | User trusted CA certificates | `CertificateManagerClient::list_user_trusted_certificates` through `certificateManager.getAllUserTrustedCertificates` | `count=0` is valid when the user has no trusted CA certificates (`undefined` platform result maps to an empty list); non-empty results show count and each alias/subject. Requires `ACCESS_CERT_MANAGER`; no certificate bodies, management, or system root CA listing. |
| PLATFORM-25 | HUKS key lifecycle | `ohos-huks-binding 0.1.4` directly from `demo_native`: `HuksAlias::generate`, `exists`, `export_public_key`, `delete` | Generates an RSA-2048 Sign/Verify key with the typed `ParamSet::builder()` setters, checks existence, exports the public key, and deletes the alias. No plugin registration or permission; no private key material is returned. |
| PLATFORM-26 | Location switch | `ohos-location-binding 0.1.0` directly from `demo_native`: `is_locating_enabled()` | Read-only query of the system location switch; `true` and `false` are both valid results. API 13+; no permission, location coordinates, subscription, or setting change. |
| PLATFORM-27 | Approximate location subscription | `ohos-location-binding 0.1.0`: `LocationRequestConfig`, `UseScene::Navigation`, `LocationSubscription` | Requests only `APPROXIMATELY_LOCATION` (normal, user_grant), checks the switch, uses a 2-second interval, and keeps the subscription in `DemoSession`. Shows source type, accuracy, and age only (coordinates redacted), with permission/start/snapshot/stop actions. No plugin/HAR or precise `LOCATION` permission. |
| PLATFORM-28 | Location lifecycle probe | Demo-local `demo_location_lifecycle_probe` over `LocationSubscription::try_stop` and generated snapshot slots | Requires approximate-location permission and the switch on. Checks idle snapshot, stop while idle, start, duplicate start, snapshot, stop, cleared snapshot, and a 2.6-second delayed quiet check. `try_stop` retains the subscription on native failure; a generation rejects in-flight callbacks after Stop. No new permission/plugin/coordinates; system settings are not changed automatically. |

### Resource

| ID | Card | Path under test | Pass signal |
| --- | --- | --- | --- |
| RESOURCE-01 | Native resource injection | Ability-scoped `ohos.resource` pushes `resourceManager` into Rust | Injection reports installed and the raw-directory count is non-negative. |

### Sub-window

| ID | Card | Path under test | Pass signal |
| --- | --- | --- | --- |
| SUBWINDOW-01 | Sub-window controls | `demo_sub_window` owns its own `demo_sub_native` DefaultXComponent | WebView mount, keyboard inset query, and close all respond in this window. |

## Plugin coverage map

The demo registers these plugins in `EntryAbility.ets`:

| Area | Plugin | UI |
| --- | --- | --- |
| Bridge | `DemoLoginPlugin`, `DemoMainThreadPlugin`, `DemoTypedPlugin` | Bridge tab |
| Web | `WebviewPlugin`, `WebviewSyncPlugin` | WebView tab |
| Platform | `WindowPlugin`, `PermissionPlugin`, `AccessibilityPlugin`, `UrlPlugin`, `AudioPlugin`, `FilesPlugin`, `DeepLinkPlugin`, `AutostartPlugin` | Platform tab |
| System state | `SystemStatePlugin` | Platform tab, PLATFORM-12, PLATFORM-21 |
| Certificate manager | `CertificateManagerPlugin` | Platform tab, PLATFORM-24; read-only user trusted CA list, requires `ACCESS_CERT_MANAGER` |
| Clipboard | `ClipboardPlugin` | Platform tab, PLATFORM-13; read is authorization-gated and writes overwrite the system clipboard |
| Notification | `NotificationPlugin` | Platform tab, PLATFORM-14; show may request notification permission |
| Navigation | `NavigationPlugin` | Platform tab, PLATFORM-17; mobile navigation surface, use Close tabs to restore |
| Conditional surfaces | Capability probe only (`canIUse` / `deviceInfo`); no plugin registered yet | Platform tab, PLATFORM-16 |
| Diagnostics | `FaultInjectionPlugin` | Bridge tab |
| Resources | `ResourcePlugin` | Resource tab |
| App lifecycle | `AppControlPlugin` | Registered; PLATFORM-09 exercises only `set-color-mode`. terminate/restart/hide are omitted because they have side effects. |

Plugins that are not registered in this unified demo include account, menu, statusbar, and updater.
PLATFORM-16 gates their device/service prerequisites; they require extra platform, device, or
account setup and should be added in separate feature-focused PRs.

PLATFORM-23 is implemented by a demo-local `show_toast` helper, not a bridge plugin
or HAR. Call it after the component attaches, using Rust and HAR versions that both
contain #191. `Ok(())` means `showToast` returned successfully, not that the toast
was visible.

PLATFORM-25 is a deliberate direct-binding demo: `demo_native` calls
`ohos-huks-binding` directly and does not register a bridge plugin or HAR.

### Location demo coverage

PLATFORM-26 (read-only switch), PLATFORM-27 (approximate subscription), and PLATFORM-28
(lifecycle probe) are demo-local direct calls, not plugins or HAR. PLATFORM-27 declares and requests only
`ohos.permission.APPROXIMATELY_LOCATION` (normal, user_grant), checks the switch before
`LocationRequestConfig::start`, uses `UseScene::Navigation` and a 2-second interval, and
keeps `LocationSubscription` in `DemoSession`. Its snapshot shows only source type,
accuracy, and age; coordinates stay hidden. Stop releases the subscription.

PLATFORM-28 runs a deterministic probe over the shared demo subscription. `Stop` now uses
`try_stop` and clears the slot only after success, so a native failure preserves the
subscription for retry. The snapshot slot has a generation; callbacks from an older
generation cannot write before/after Stop or a newer start. The probe checks idle snapshot,
stop-while-idle, start, duplicate start, snapshot, stop, cleared snapshot, a 2.6-second
delayed quiet check, and second stop.

Permission denial/revocation, switch off, and service unavailable require changing device
state and are not toggled automatically. PLATFORM-27 reports permission/switch errors; no
fix remains the visible `waiting for fix` state. A native stop failure cannot be
deterministically injected; `try_stop` keeps the subscription alive for a later Stop retry.

Precise `ohos.permission.LOCATION`, background locating, geofencing, reverse geocoding,
and history are not planned here.

## Run on a device

`pnpm install --frozen-lockfile` installs the workspace packages and `ohpm-rs`. Build both native
modules for the connected arm64 device and copy their `.so` files into `demo/entry/libs/arm64-v8a/`:

```powershell
Push-Location rust_example\demo_native
ohrs build --arch arm64
Pop-Location
Copy-Item rust_example\demo_native\dist\arm64-v8a\libdemo_native.so demo\entry\libs\arm64-v8a\

Push-Location rust_example\demo_sub_native
ohrs build --arch arm64
Pop-Location
Copy-Item rust_example\demo_sub_native\dist\arm64-v8a\libdemo_sub_native.so demo\entry\libs\arm64-v8a\
```

Use a local HarmonyOS debug signature. In DevEco Studio, open `demo`, go to **File > Project
Structure > Signing Configs**, and enable **Automatically generate signature**. It writes
machine-local certificate paths and encrypted signing material into `demo/build-profile.json5`.
Do not commit that local signing configuration.

Build, install, and launch from the repository root:

```powershell
$env:DEVECO_SDK_HOME = 'C:\Program Files\Huawei\DevEco Studio\sdk'
Push-Location demo
& 'C:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.bat' assembleHap --mode module -p product=default -p module=entry@default -p buildMode=debug --no-daemon
Pop-Location

hdc install -r demo\entry\build\default\outputs\default\entry-default-signed.hap
hdc shell "aa start -a EntryAbility -b com.ohos.ability_demo -m entry"
```

Verify the foreground Ability with `hdc shell "aa dump -l"`, then capture the screen with
`snapshot_display -f /data/local/tmp/openharmony-demo.jpeg` and `hdc file recv`.

## Troubleshooting

| Symptom | Cause and action |
| --- | --- |
| Hvigor reports `00303217` for `DEVECO_SDK_HOME` | Point `DEVECO_SDK_HOME` at the DevEco Studio SDK root, for example `C:\Program Files\Huawei\DevEco Studio\sdk`. |
| `SignHap` reports an invalid `storeFile` | The signing paths belong to another machine. Enable **Automatically generate signature** in DevEco Studio for this checkout and do not commit the result. |
| `aa start` returns `10106102` / "device screen is locked" | Unlock the phone or tablet and keep it awake; developer mode deliberately cannot unlock it for you. |
| `snapshot_display` says the suffix must be `.jpeg` | Save the device screenshot with a `.jpeg` suffix before using `hdc file recv`. |
| `hdc install` returns `9568320` / "no signature file" | The HAP is unsigned. Build the signed output (`entry-default-signed.hap`) through a configured signing config. |
| `hdc install` returns `9568257` / "fail to verify pkcs7 file" | The device rejected the certificate chain. Use a debug profile generated for this device by DevEco Studio instead of a generic OpenHarmony chain. |
| `hdc install` returns `9568423` / device UDID not in profile | The debug profile was issued for another device. Re-enable automatic signing in DevEco Studio with this device connected, then rebuild. |
| The audio card passes but the tone is inaudible | `ohos.audio` renders with `STREAM_USAGE_NOTIFICATION`. If the device is in silent/vibrate mode or notification volume is muted, the AVPlayer still completes but produces no audible sound. Switch the ringer to normal or raise notification volume, then tap Play demo tone again; the card also shows a silent/vibrate hint when it can read the ringer mode. |
| The announcement card passes but nothing is read aloud | `announceForAccessibility` delivers an event to the active accessibility service; it does not synthesize audio by itself. Enable a screen reader (for example TalkBack), then tap Announce again. The card appends an accessibility-service-off hint when it can read the state. |

## Adding or changing a check

1. Keep one bridge path or one plugin capability per card. Split a card when its actions need
   different prerequisites.
2. Fill `eyebrow`, `title`, `description`, `verify`, and `reference`; list the actual plugin,
   method, and API/capability in the reference instead of relying on an action label.
3. Every handler must set a distinct busy key, clear it in `finally`, and write either `✓ ...` or
   `✗ ...` into its own result state. Do not reuse another card's status for unrelated work.
4. Keep user-facing actions imperative and specific: `Run login`, `Mount WebView`, `Count raw
   entries`. Put API-level variants in the eyebrow or description.
5. If a control depends on a prior state, disable it and say what to do first instead of letting
   it fail. Keep the status reset local to the check.
6. Add the card to the test map in both this file and [README.zh-CN.md](README.zh-CN.md) in the
   same change.
