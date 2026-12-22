# Device verification report

This report records per-device results for the Native Bridge Lab demo. Both devices run ARM64
debug HAPs built from the PR branch with the actual Rust `demo_native` library and the ArkTS
bridge; the tablet HAP is built from `1ce959e` and the phone HAP from review commit `3d52b83`
(see the commit notes below). Each run is driven through the checked-in JSON scenarios.

- Report date: 2026-12-21 (Asia/Shanghai; the tablet run began 2026-12-20)
- HAP code commits: tablet baseline at `1ce959e`; phone baseline at `3d52b83` (includes review hardening)
- Build: debug HAP, `arm64-v8a`, local signing, actual Rust native library + ArkTS bridge
- Runner: `pnpm run demo:smoke -- --skip-install --scenario demo/scenarios/<name>.json`
- Host gates on the PR branch: `pnpm run test:demo` 16/16, CI `Lint` passed

The scenario suite at commit `1ce959e` had 13 scenarios / 180 steps. Review commit `3d52b83`
mounted `NavigationBottomTabBarComponent` in `Index.ets`, expanded `platform-navigation.json` to
14 steps to assert rendered `Overview` / `Checks` bottom-bar labels for **184 total steps**,
aligned `PLATFORM-16` account/updater probes to HMS `AccountKit` / `AppGalleryKit` `@syscap`
declarations, and fixed `WHAT THIS VERIFIES` English casing in `layout-options.json`. The tablet
baseline below stays on `1ce959e`; the phone baseline was rebuilt and rerun on `3d52b83`. Device
results are kept separate from host tests; the CI runner does not have a device.

## Device A — HUAWEI MatePad Pro 12-inch 2024 (MRO-W10)

**Status: tablet baseline complete on `1ce959e` — 13/13 scenarios, 180/180 steps passed.**

### Identity and build

| Field | Value |
|---|---|
| Product | HUAWEI MatePad Pro (MRO-W10), 12-inch 2024 tablet |
| OS | OpenHarmony 7.0.0.111, SP16 (`MRO-W10 7.0.0.111(SP16C00E111R1P2)`) |
| API level | 26 |
| ABI / device type | arm64-v8a / tablet |
| Locale | zh_CN |
| HAP | ARM64 debug HAP, commit `1ce959e`, real Rust `demo_native` + ArkTS bridge |
| Test date | 2026-12-20 |

### Scenario results

| Scenario | Steps | Result | What it exercised |
|---|---:|---|---|
| `bridge-lab-smoke` | 26/26 | PASS | Login, worker/main-thread sync, typed bridge, WebView mount/visibility/return |
| `bridge-safe-suite` | 8/8 | PASS | 6/6 bridge safety checks and local-only reset |
| `layout-options` | 17/17 | PASS | Compact details, pinned slim header, sticky scroll behavior |
| `platform-audio` | 16/16 | PASS | Audio play, pause, resume, release |
| `platform-color-mode` | 16/16 | PASS | Dark, light, and restore previous color mode |
| `platform-safe` | 13/13 | PASS | Announcement, Deep Link reads, Autostart read |
| `platform-diagnostics` | 16/16 | PASS | Font scale, screen reader/touch exploration, three avoid areas |
| `platform-system-state` | 16/16 | PASS | Thermal, displays, available area, code dir, network, power |
| `platform-window` | 6/6 | PASS | Window and drawable rectangle reads |
| `platform-capabilities` | 14/14 | PASS | Capability gates for conditional surfaces |
| `platform-navigation` | 10/10 | PASS | Show navigation tabs, select second tab, close tabs |
| `platform-interactions` | 10/10 | PASS | Window prompt Cancel (index 1) and URL scheme declaration |
| `search-filter` | 12/12 | PASS | `clipboard` → PLATFORM-13, clear, `thermal` → PLATFORM-12 |

### Display, window, and platform measurements

The system-selected default display is **1840 × 2800 at (0, 0)**, density **2.25**, refresh rate
**90 Hz**, default display `true`, with available area **1840 × 2800 at (0, 0)**. The main window
rectangle is **1840 × 2800 at (0, 0)** and the drawable rectangle is also **1840 × 2800 at (0, 0)**;
no window rounding or inset appeared in the geometry query.

The system avoid area at capture was visible at the top only: **top 87 px**, bottom/left/right
0 px. The navigation-indicator avoid area was visible at the bottom only: **bottom 63 px**,
top/left/right 0 px. The keyboard area returned `visible=true` with all four edges 0 px and no
active keyboard inset at capture.

Accessibility state at capture: font scale **1**, screen reader **false**, touch exploration
**false**. Thermal level was **0**; network was **online=true, metered=true**; power reported
**hasBattery=true, onBattery=false**.

Capability gates on this tablet: **menu=false, navigation=true, statusbar=false, account=true,
updater=true**. The last two mean only that their syscap exists; Account Kit and AppGallery update
service configuration were not added in this demo, so their login/update UI was not opened.

### Manual and platform-limited paths

- Clipboard write → read → clear succeeded in the manual card flow; reading after clear returned
  `empty`.
- Notification show raised the system authorization prompt; the automated runner declines it and
  the card surfaces `Notification disabled`. Actual notification display requires manually
  allowing notification permission.
- `file_icon` on a sandbox txt/png path failed with a system icon-resource decoding error, and
  `trash_item` on a sandbox-only file returned `Parameter error`; these are documented in the
  verification matrix rather than shipped as failing cards.
- `open-file` / `reveal-in-dir`, Window cursor/title/fullscreen, menu/statusbar surfaces and
  destructive AppControl actions remain manual or conditional.

## Device B — HUAWEI nova 13 (BLK-AL80)

**Status: phone baseline complete on audited `3d52b83` — 13/13 scenarios, 184/184 steps passed.**

### Identity and build

| Field | Value |
|---|---|
| Product | HUAWEI nova 13 (BLK-AL80), phone |
| OS | OpenHarmony 7.0.0.111, SP16 (`BLK-AL80 7.0.0.111(SP16C00E111R4P2)`) |
| API level | 26 |
| ABI / device type | arm64-v8a / phone |
| Locale | zh_CN |
| HAP | ARM64 debug HAP, code commit `3d52b83` (includes review hardening), real Rust `demo_native` + ArkTS bridge |
| Test date | 2026-12-21 |

### Scenario results

All 13 scenarios passed on the audited HAP: `bridge-lab-smoke` 26/26, `bridge-safe-suite` 8/8,
`layout-options` 17/17, `platform-audio` 16/16, `platform-color-mode` 16/16, `platform-safe`
13/13, `platform-diagnostics` 16/16, `platform-system-state` 16/16, `platform-window` 6/6,
`platform-capabilities` 14/14, `platform-navigation` 14/14 (including rendered `Overview` /
`Checks` labels), `platform-interactions` 10/10, and `search-filter` 12/12 — **184/184 steps**.

The first phone run exposed a runner/layout issue rather than a platform failure: the
single-column cards are taller, so the original 12-swipe auto-location budget did not reach lower
cards. Four scenarios missed a below-fold result or button (`bridge-lab-smoke`, `platform-safe`,
`platform-audio`, `platform-interactions`). The runner now defaults to 32 swipes, supports
`scroll` on `waitForButton`, and allows 30 seconds for scroll-enabled waits while keeping
non-scrolling waits at 15 seconds. After these changes and the audit rebuild, all 13 scenarios
passed on the phone.

### Display, window, and platform measurements

The system-selected default display is **1084 × 2412 at (0, 0)**, density **3**, refresh rate
**60 Hz**, default display `true`, with available area **1084 × 2412 at (0, 0)**. The main window
rectangle is **1084 × 2412 at (0, 0)** and the drawable rectangle is also **1084 × 2412 at (0, 0)**.

The system avoid area at capture was visible at the top only: **top 105 px**, bottom/left/right
0 px. The navigation-indicator avoid area was visible at the bottom only: **bottom 84 px**,
top/left/right 0 px. The keyboard area returned `visible=true` with all four edges 0 px and no
active keyboard inset at capture.

Accessibility state at capture: font scale **1**, screen reader **false**, touch exploration
**false**. Thermal level was **0**; network was **online=true, metered=true**; power reported
**hasBattery=true, onBattery=false**. Capability gates on the phone are **menu=false,
navigation=true, statusbar=false, account=true, updater=true**. The audited probes use
`SystemCapability.AuthenticationServices.HuaweiID.Auth` for account and
`SystemCapability.AppGalleryService.Distribution.Update` for updater; the booleans mean only that
those syscaps exist, since Account Kit / AppGallery service configuration was not added.

Manual clipboard, notification-permission, Files extension and conditional plugin UI flows were
not repeated on the phone; the 13 scenario results above cover the automated device bridge,
WebView, platform read, layout/search, navigation, Window prompt and URL scheme paths.
