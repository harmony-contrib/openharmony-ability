# OpenHarmony Ability

English | [简体中文](README.zh-CN.md)

> This project is under active development, and APIs may evolve between beta releases.

`openharmony-ability` is a Rust + ArkTS integration framework for OpenHarmony (HarmonyOS) applications. ArkTS (`@ohos-rs/ability` + `plugins/*`) owns all platform objects and system calls; Rust (`crates/ability` + `crates/plugin-*`) owns lifecycle state, rendering/input abstractions, and worker-safe plugin facades. Both sides communicate over a named N-API binary bridge (`napi-ohos`) — **never JSON or Base64**.

See the [changelog](CHANGELOG.md) for release notes and [docs/plugin-development-standard.md](docs/plugin-development-standard.md) for the plugin contract specification.

## Architecture

![Architecture](fixtures/openharmony-ability.png)

- **ArkTS Host (`native_ability` / `@ohos-rs/ability`)** — Owns `UIAbilityContext`, `WindowStage`, `UIContext`, `FrameNode`, and multi-window state (`WindowManager`). `BridgeHost` serializes lifecycle events and routes plugin calls without importing any plugin HAR.
- **Named N-API Bridge (`napi-ohos`)** — Requests, responses, and platform callbacks use `#[napi(object)]` types (`impl_bridge_napi_type!`) and raw `Uint8Array` bytes, validated by `typeName` on both sides.
- **Rust Core (`crates/ability` + `crates/derive`)** — `#[ability]` exports per-module session bindings; `OpenHarmonyApp` guards UI-thread affinity, normalizes native XComponent/ArkUI input, and drives `run_loop` from a single FIFO event queue.
- **1:1 Paired Pure-OpenHarmony Plugins (`crates/plugin-*` ↔ `plugins/*`)** — 21 worker-safe Rust facades paired 1:1 with pure-OpenHarmony ArkTS HARs (zero `@hms.*` imports) sharing identical `{ id, Mode, requires }` declarations and session-scoped state.
- **Optional HMS Companion Providers (`plugins/*-hms`)** — 4 HarmonyOS-only HARs (`files-hms`, `statusbar-hms`, `account-hms`, `updater-hms`) providing `Hms*Provider` classes injected via plugin constructors (`new FilesPlugin(new HmsFilesProvider())`) so pure OpenHarmony targets compile with zero HMS dependencies.

## Event-Loop Execution Model

![Event-Loop Execution Model](fixtures/openharmony-ability-execution.png)

OpenHarmony applications are callback-driven around the central `app.run_loop(|event| ...)` queue:

1. **Platform callbacks feed one FIFO queue** — Ability lifecycle (`onCreate` .. `onDestroy`), surface/multi-window updates (`SurfaceCreate`, `WindowRedraw`, resize), and physical input (`Touch`, filtered `Mouse`, `Key` / `IME`) enqueue events and wake the loop.
2. **Do not block the UI thread** — Render frames and `call_sync` plugin calls run directly inside the `run_loop` tick without `await`; heavy I/O and async plugin calls (`BridgeRuntime::call_async`) run on Rust worker threads via TSFN ↔ ArkTS `Promise`, waking the loop when results or platform callbacks arrive.
3. **Own long-lived state explicitly** — `run_loop` dispatches events without retaining temporary setup values; state that must outlive `Event::Create` should be owned by your loop closure or session state.

## Repository Layout

- `crates/ability` — Rust lifecycle, input, multi-window, and named N-API bridge runtime
- `crates/derive` — `#[ability]` entry macro
- `crates/plugin-*` — 21 typed Rust plugin facade crates
- `native_ability` — Core `@ohos-rs/ability` ArkTS host package
- `plugins/*` — 21 pure-OpenHarmony `@ohos-rs/ability-plugin-*` ArkTS HARs paired 1:1 with `crates/plugin-*`, plus 4 optional HarmonyOS HMS provider HARs (`plugins/{files,statusbar,account,updater}-hms`)
- [`demo`](demo/README.md) — Unified HarmonyOS demo project and its on-device test map
- `rust_example/demo_native` & `rust_example/demo_sub_native` — Main and sub-window native demo modules

### Built-in Paired Plugins

| Rust Crate | ArkTS HAR | Plugin ID | Capability |
| :--- | :--- | :--- | :--- |
| `crates/plugin-accessibility` | `plugins/accessibility` | `ohos.accessibility` | Announcements, live regions, font scale & screen-reader state |
| `crates/plugin-account` | `plugins/account` (+ optional `plugins/account-hms`) | `ohos.account` | Account login, silent login & logout (inject `HmsAccountProvider` or custom provider) |
| `crates/plugin-app-control` | `plugins/app-control` | `ohos.app-control` | Sync `terminate`, `restart`, `set-color-mode`, `hide/show-ability` |
| `crates/plugin-audio` | `plugins/audio` | `ohos.audio` | Reusable `AVPlayer` playback with borrowed FD duplication |
| `crates/plugin-autostart` | `plugins/autostart` | `ohos.autostart` | PC/2in1 auto-startup query & configurable settings entry (API 21+) |
| `crates/plugin-clipboard` | `plugins/clipboard` | `ohos.clipboard` | Native `OH_Pasteboard` + UDMF read/write |
| `crates/plugin-certificate-manager` | `plugins/certificate-manager` | `ohos.certificate-manager` | Read-only list of user trusted CA certificates (API 12; `ACCESS_CERT_MANAGER`) |
| `crates/plugin-deep-link` | `plugins/deep-link` | `ohos.deep-link` | Session-scoped initial & latest `want.uri` queries |
| `crates/plugin-fault-injection` | `plugins/fault-injection` | `ohos.fault-injection` | Per-session fault injection via `registerDispatchHook` |
| `crates/plugin-files` | `plugins/files` (+ optional `plugins/files-hms`) | `ohos.files` | File dialogs, open & reveal (pure OpenHarmony); trash & PNG `Uint8Array` icons via `HmsFilesProvider` or custom provider |
| `crates/plugin-menu` | `plugins/menu` | `ohos.menu` | Desktop menu bar, context/popup menus & PNG icons |
| `crates/plugin-navigation` | `plugins/navigation` | `ohos.navigation` | Mobile top navigation stack & bottom tab bar |
| `crates/plugin-notification` | `plugins/notification` | `ohos.notification` | System notifications, `Uint8Array` images, badges & responses |
| `crates/plugin-permission` | `plugins/permission` | `ohos.permission` | Runtime permission requests, grant status and settings re-request |
| `crates/plugin-resource` | `plugins/resource` | `ohos.resource` | `NativeResourceManager` seeded from `initContext` |
| `crates/plugin-statusbar` | `plugins/statusbar` (+ optional `plugins/statusbar-hms`) | `ohos.statusbar` | Desktop status-bar tray icons, menus & predefined actions (inject `HmsStatusbarProvider` or custom provider; uses `plugin-menu`) |
| `crates/plugin-system-state` | `plugins/system-state` | `ohos.system-state` | Thermal, sleep, network, power/battery, display, locale & media state |
| `crates/plugin-updater` | `plugins/updater` (+ optional `plugins/updater-hms`) | `ohos.updater` | App update check & install (inject `HmsUpdaterProvider` or custom provider) |
| `crates/plugin-url` | `plugins/url` | `ohos.url` | External `open-url` & `check-scheme` |
| `crates/plugin-webview` | `plugins/webview` | `ohos.webview` / `ohos.webview-sync` | Managed ArkWeb, custom protocol, JS proxy, cookies & sync URL |
| `crates/plugin-window` | `plugins/window` | `ohos.window` | Unified `windowId` multi-window control, client rects, dialogs & cursor |

## Development Setup

```bash
pnpm install
```

Installs `ohpm-rs` (`ohpm-cli` 0.5.0) and links all `workspace:*` HAR packages listed in `ohpm-workspace.yaml`. Run `pnpm run install:ohpm` after updating an `oh-package.json5` manifest.

```bash
cargo check --workspace     # Check all Rust crates
pnpm run lint               # ArkTS oxlint + OHOS multi-arch Rust clippy
npm run format              # Format Rust and ArkTS/JSON5 sources
pnpm run prek --all-files   # Run all pre-commit checks (matches CI)
npm run pack                # Build HAR packages into dist/
```

## Usage

1. Add Rust dependencies:

```bash
cargo add openharmony-ability openharmony-ability-derive
cargo add napi-ohos napi-derive-ohos napi-build-ohos
```

2. Register plugins and start `run_loop` in Rust:

```rust
use ohos_hilog_binding::hilog_info;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_clipboard::ClipboardBridgePlugin;
use openharmony_ability_plugin_window::WindowBridgePlugin;

#[ability]
fn openharmony_app(app: OpenHarmonyApp) {
    let _ = app.register_plugin(ClipboardBridgePlugin);
    let _ = app.register_plugin(WindowBridgePlugin);

    app.run_loop(|event| {
        hilog_info!(format!("event: {}", event.as_str()).as_str());
    });
}
```

3. Subclass `NativeAbility` and declare matching `LazyPlugin` factories in ArkTS (on HarmonyOS targets, optionally inject HMS providers from `@ohos-rs/ability-plugin-*-hms`):

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { ClipboardPlugin } from "@ohos-rs/ability-plugin-clipboard";
import { FilesPlugin } from "@ohos-rs/ability-plugin-files";
import { HmsFilesProvider } from "@ohos-rs/ability-plugin-files-hms";
import { NotificationPlugin } from "@ohos-rs/ability-plugin-notification";
import { WindowPlugin } from "@ohos-rs/ability-plugin-window";

export default class EntryAbility extends NativeAbility {
  public moduleName: string | string[] = "demo_native";

  public bridgePlugins = [
    new LazyPlugin(() => new ClipboardPlugin()),
    new LazyPlugin(() => new FilesPlugin(new HmsFilesProvider())),
    new LazyPlugin(() => new WindowPlugin()),
    new LazyPlugin(() => new NotificationPlugin({ scheme: "my-app-notification" })),
  ];
}
```

4. Build the native module:

```bash
cd rust_example/demo_native
ohrs build --arch arm64
```

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
