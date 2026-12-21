# Native Bridge Lab (demo)

English | [简体中文](README.zh-CN.md)

Per-device results are tracked in [DEVICE-VERIFICATION.md](DEVICE-VERIFICATION.md): both the MatePad
Pro 12-inch tablet and HUAWEI nova 13 phone baselines are complete.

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

4. Optional verification: `pnpm run test:demo` runs the host contract tests, and
   `pnpm run demo:smoke -- --skip-install` drives the default device scenario. Use
   `pnpm run demo:smoke -- --build` to rebuild first. See [Run on a device](#run-on-a-device) for
   detailed setup, signing, and troubleshooting.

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
- **Status and result** — the badge is `Not run`, `Running`, `Passed`, or `Failed`; a non-idle
state also shows the raw result or error text returned to the page. Results are in memory for
  the current page instance and are not persisted across app restarts.

The compact title header and the tab bar stay pinned above the scrolling content. Use the
header's **Hide details / Show details** button to hide the What this verifies and Reference blocks
for a compact view. The setting is shared by all cards and survives tab switches for the current
app session.

## Search and filter

Each tab has a search field above its section intro. Typing filters that tab's cards immediately by
Check ID, eyebrow, localized title, description, verify condition, and Reference. Multiple words
are ANDed. The query is shared by all tabs, so switching tabs keeps the filter; the Clear button
restores the full tab. Filtering only changes visibility and never resets check results or state.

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

### Resource

| ID | Card | Path under test | Pass signal |
| --- | --- | --- | --- |
| RESOURCE-01 | Native resource injection | Ability-scoped `ohos.resource` pushes `resourceManager` into Rust | Injection reports installed and the raw-directory count is non-negative. |

### Sub-window

| ID | Card | Path under test | Pass signal |
| --- | --- | --- | --- |
| SUBWINDOW-01 | Sub-window controls | `demo_sub_window` owns its own `demo_sub_native` DefaultXComponent | WebView mount, keyboard inset query, and close all respond in this window. |

## Automated vs manual verification

`demo:smoke` is intentionally explicit about what it proves. All checked-in scenarios are in
`demo/scenarios/`; manual items still require observing a system surface or the actual device
output.

| Area | Automated coverage | Manual/device observation still needed |
| --- | --- | --- |
| Default flow | `bridge-lab-smoke`: BRIDGE-01, WEBVIEW-01, WEBVIEW-02 JavaScript + Hide/Show label, tab persistence | — |
| Bridge safety | `bridge-safe-suite`: BRIDGE-01 through BRIDGE-06, BRIDGE-08 result reset | BRIDGE-07 needs the system back gesture to prove the interceptor's next use. |
| Platform safe reads | `platform-safe`: PLATFORM-03 announcement delivery, PLATFORM-07 both URI reads, PLATFORM-08 autostart query | PLATFORM-03 is only spoken while a screen reader/accessibility service is active. |
| Audio | `platform-audio`: PLATFORM-05 play, pause, replay, release updates accepted | Audibility depends on ringer/notification volume. |
| Platform diagnostics | `platform-diagnostics`: PLATFORM-10 font scale/screen reader/touch exploration and PLATFORM-11 three avoid-area queries | Permission-dependent accessibility state is surfaced explicitly. |
| System state | `platform-system-state`: PLATFORM-12 thermal, displays, available area, code directory, network, and power reads | Network availability and values depend on the device and declared permission. |
| Clipboard / Notification | Manual buttons on PLATFORM-13/14 because they change system state or may show an authorization prompt | Clipboard read needs paste authorization; writes overwrite the clipboard; notification display needs permission. |
| Window geometry | `platform-window`: PLATFORM-15 main-window/client rectangles | `file_icon` and sandbox `trash_item` returned platform errors on this device; Files open/reveal and Window prompt/cursor/fullscreen remain manual or conditional. |
| Conditional capability gate | `platform-capabilities`: PLATFORM-16 posts syscap/device gates for menu, navigation, statusbar, account, and updater | A `supported=true` result is a prerequisite only; real plugin integration and service configuration remain manual. |
| Navigation tabs | `platform-navigation`: show, select, and close the two-tab bottom bar | Verify the native bar visually on a supported mobile surface and always finish with Close tabs. |
| Window prompt / URL scheme | `platform-interactions` (API 19+): dismiss the system prompt with Cancel and check the declared URL scheme | The prompt requires API 19+ (`AlertDialog.onDidDisappear`) and a visible system dialog; URL check verifies manifest declaration, not link opening. |
| Color mode | `platform-color-mode`: PLATFORM-09 dark → light → restore captured mode | Review the dark-mode screenshots for final visual judgement. |
| Layout preferences | `layout-options`: hide verification/reference blocks, verify the slim header stays pinned while content scrolls, and restore details | Visually confirm the preferred density on the target screen. |
| Search and filter | `search-filter`: `clipboard` narrows to PLATFORM-13; Clear then `thermal` narrows to PLATFORM-12 | Confirm filtered card position, IME/Chinese input, and keyboard behavior on the target screen. |
| Other system surfaces | — | PLATFORM-01 status bar, PLATFORM-02 interruption permission prompt, PLATFORM-04 external browser, PLATFORM-06 file picker, WEBVIEW-03 ContentSlot, WEBVIEW-04/SUBWINDOW-01 second window, RESOURCE-01 resource injection. |

## Plugin coverage map

The demo registers these plugins in `EntryAbility.ets`:

| Area | Plugin | UI |
| --- | --- | --- |
| Bridge | `DemoLoginPlugin`, `DemoMainThreadPlugin`, `DemoTypedPlugin` | Bridge tab |
| Web | `WebviewPlugin`, `WebviewSyncPlugin` | WebView tab |
| Platform | `WindowPlugin`, `PermissionPlugin`, `AccessibilityPlugin`, `UrlPlugin`, `AudioPlugin`, `FilesPlugin`, `DeepLinkPlugin`, `AutostartPlugin` | Platform tab |
| System state | `SystemStatePlugin` | Platform tab, PLATFORM-12 |
| Clipboard | `ClipboardPlugin` | Platform tab, PLATFORM-13; read is authorization-gated and writes overwrite the system clipboard |
| Notification | `NotificationPlugin` | Platform tab, PLATFORM-14; show may request notification permission |
| Navigation | `NavigationPlugin` | Platform tab, PLATFORM-17; mobile navigation surface, use Close tabs to restore |
| Conditional surfaces | Capability probe only (`canIUse` / `deviceInfo`); no plugin registered yet | Platform tab, PLATFORM-16 |
| Diagnostics | `FaultInjectionPlugin` | Bridge tab |
| Resources | `ResourcePlugin` | Resource tab |
| App lifecycle | `AppControlPlugin` | Registered; PLATFORM-09 automates only `set-color-mode`. terminate/restart/hide stay manual because they have side effects. |

Plugins that are not registered in this unified demo include account, menu, statusbar, and updater.
PLATFORM-16 gates their device/service prerequisites; they still need extra platform,
device, or account
setup and should be added in separate feature-focused PRs rather than expanding every run of the
phone smoke suite.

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

## Configurable device scenarios

The contract tests are host-only and run in CI:

```powershell
pnpm run test:demo
```

They check the demo check IDs against this test map, validate light/dark contrast and color-key
parity, exercise the layout parser, and validate the JSON scenarios under `demo/scenarios/`.
Clickable controls have stable IDs: tabs use `tab-bridge`, `tab-webview`, `tab-platform`, and
`tab-resource`; card actions use `<CHECK-ID>-action-<index>`, for example
`BRIDGE-01-action-0` or `WEBVIEW-02-action-4`.

Checked-in scenarios:

- `bridge-lab-smoke.json` (default): launch, login, WebView mount, JavaScript, dynamic Hide/Show
  label, and tab persistence.
- `bridge-safe-suite.json`: Bridge safe suite and result reset.
- `platform-safe.json`: announcement delivery, both Deep Link reads, and Autostart status.
- `platform-audio.json`: accepted audio update and scheduled playback.
- `platform-color-mode.json`: dark/light color mode through AppControl and restore of the
  originally captured mode.
- `platform-diagnostics.json`: accessibility state reads and system/keyboard/navigation avoid areas.
- `platform-system-state.json`: thermal, display, available-area, code-directory, network, and
  power snapshots.
- `platform-window.json`: main-window/client rectangle snapshot.
- `platform-capabilities.json`: syscap/device-type gates for menu, navigation, statusbar,
  account, and updater.
- `platform-navigation.json`: show, select, and close the navigation plugin's bottom bar.
- `platform-interactions.json` (API 19+): dismiss the Window prompt and verify the declared URL scheme.
- `layout-options.json`: compact detail toggle, pinned slim header while scrolling, and restore of card details.
- `search-filter.json`: English technical-term filtering, clear, and a second query.

With one unlocked device connected, run the default or a named scenario:

```powershell
pnpm run demo:smoke
pnpm run demo:smoke -- --skip-install --scenario demo/scenarios/bridge-safe-suite.json
```

Validate/list a scenario without a device, or inspect the flags:

```powershell
pnpm run demo:smoke -- --validate --scenario demo/scenarios/platform-safe.json
pnpm run demo:smoke -- --list --scenario demo/scenarios/platform-safe.json
pnpm run demo:smoke -- --help
```

Other flags: `--build` runs Hvigor first, `--skip-install` uses the installed app, `--device <id>`
selects a device when several are connected, and `--capture <directory>` saves JPEG screenshots
for `screenshot` steps. Unknown flags are rejected. A scenario is an ordered JSON list; no runner
code changes are needed to reorder or combine steps:

```json
{
  "name": "bridge-safe-suite",
  "steps": [
    { "action": "launch" },
    { "action": "click", "id": "BRIDGE-08-action-0" },
    { "action": "waitForText", "text": "6/6 safe checks passed", "timeoutMs": 30000 },
    { "action": "click", "id": "BRIDGE-08-action-1" },
    { "action": "waitForText", "text": "6/6 safe checks passed", "absent": true }
  ]
}
```

| Action | Fields | Behavior |
| --- | --- | --- |
| `launch` | optional `waitMs` | Force-stop and launch `com.ohos.ability_demo`. |
| `click` | `id` or `text`; optional `scroll: "none"`, `maxScrolls`, `waitMs` | Find a visible button by stable ID or exact text; if missing, scroll the active list down and then up, click its center, and wait. |
| `waitForText` | `text` (string or list of alternatives); optional `scroll: "up" \| "down"`, `maxScrolls`, `absent`, `timeoutMs` | Poll the UI tree until any candidate text is present, or all are absent when `absent` is `true`; with `scroll`, search the active list automatically. |
| `waitForButton` | `id` or `text`; optional `text` aliases, `scroll: "up" \| "down"`, `maxScrolls`, `timeoutMs` | Wait until a visible button exists and its rendered label matches; use `scroll` when the control is below or above the current phone viewport. |
| `inputText` | `id`, `text`; optional `waitMs` | Focus a visible input by stable ID and type the text into it. |
| `screenshot` | `name` | When `--capture` is set, save the device screen as `<name>.jpeg`. |
| `wait` | positive `ms` | Pause between steps. |
| `scroll` | `direction`: `"up"` or `"down"`; optional `waitMs`, `retries` | Swipe the active list once, retrying when the visible content did not move. Use after a card expands so its result can be read. |

Each step must succeed; a failure stops the scenario, exits non-zero, and saves a failure
screenshot under `demo/build/`. The device must be unlocked: the runner never enters a passcode
or bypasses a lock screen. If the operating system shows a first-run permission prompt, the runner
selects **Don't allow / 不允许** and continues; it never grants a permission.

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
6. Add the card to the test map and automated/manual matrix in both this file and
   [README.zh-CN.md](README.zh-CN.md) in the same change, then update its stable action IDs in at
   least one scenario when the flow is safe to automate.
