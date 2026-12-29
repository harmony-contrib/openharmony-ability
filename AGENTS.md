# AGENTS.md

## Project Overview

`openharmony-ability` is a Rust + ArkTS framework for OpenHarmony (HarmonyOS) applications. Rust provides lifecycle management and typed, worker-safe plugin facades; the ArkTS `NativeAbility` package (`@ohos-rs/ability`) owns all platform objects and drives the real platform calls. The two sides communicate over an N-API bridge (`napi-ohos`) using stable named N-API types — **never JSON**. Native modules are built for `*-unknown-linux-ohos` targets; host `cargo test` cannot link crates that depend on OHOS NDK libraries (cross-compile unit test binaries via `ohrs cargo --arch arm64 -- test -p <crate> --lib --no-run`). Licensed under MIT.

## Build Commands

```bash
# Check the whole workspace
cargo check --workspace

# Cross-compile unit test binary for an OHOS crate without running on host
ohrs cargo --arch arm64 -- test -p openharmony-ability-plugin-<name> --lib --no-run

# Lint: oxk lint for ArkTS/TS + clippy per OHOS arch with -D warnings
pnpm run lint

# Format Rust and ArkTS sources
npm run format

# Pre-commit hooks (rustfmt, oxk format, oxk lint)
pnpm run prek
pnpm run prek --all-files   # All files; also run by CI

# Build the native demo cdylib for a device
cd rust_example/demo_native && ohrs build --arch arm64

# Forbidden JSON-bridge scan — must stay empty
rg -n "BridgeJson|call_json|bridgeJson|requireBridgeJson|JSON\.stringify|JSON\.parse" \
  crates/plugin-* plugins/*/src native_ability
```

## Architecture

```
ArkTS UI (UIAbility / DefaultXComponent)
   │  owns platform objects: UIAbilityContext, WindowStage, UIContext,
   │  WebviewController, FrameNodes, lifecycle listeners
   ▼
NativeAbility (BridgeHost, per-module component root, BridgePluginFactory registry)
   │  async via TSFN (Promise→future); worker→main sync via TSFN; events inside active napi_env
   │  transport: named N-API values only (typeName-validated at the boundary)
   ▼
crates/ability bridge (BridgeRuntime / BridgeMainThread / PluginLifecycleEvent)
   │
   ▼
Rust plugin facades (BridgePlugin) + application business code (run_loop)
```

### Workspace Crates

| Crate | Purpose |
|-------|---------|
| `crates/ability` | Core: lifecycle/`run_loop`, bridge transport (`impl_bridge_napi_type!`, `BridgeNapiType`, `BridgePlugin`, `BridgeRuntime`, `BridgeMainThread`), ArkUI/xcomponent/ime/window binding re-exports |
| `crates/derive` | `#[ability]` entry macro |
| `crates/plugin-accessibility` | `ohos.accessibility` — announcements, live regions, font scale, screen reader & reduced-motion observation |
| `crates/plugin-account` | `ohos.account` — account authentication (`login` / `silent-login` / `logout`; inject `HmsAccountProvider` from `plugins/account-hms` or a custom `AccountPlatformProvider`) |
| `crates/plugin-app-control` | `ohos.app-control` — sync main-thread `terminate`, `restart`, `set-color-mode`, `hide-ability`, `show-ability` |
| `crates/plugin-audio` | `ohos.audio` — reusable `AVPlayer` media-file playback with borrowed descriptor duplication |
| `crates/plugin-autostart` | `ohos.autostart` — PC/2in1 auto-startup query and configurable settings entry (`AutostartPluginOptions.settingsWant`, API 21+) |
| `crates/plugin-clipboard` | `ohos.clipboard` — native `OH_Pasteboard` + UDMF read/write with paired registration identity |
| `crates/plugin-certificate-manager` | `ohos.certificate-manager` — read-only user trusted CA certificate listing (API 12; `ACCESS_CERT_MANAGER`; no system roots, details, or management) |
| `crates/plugin-deep-link` | `ohos.deep-link` — session-scoped initial/latest `want.uri` queries |
| `crates/plugin-fault-injection` | `ohos.fault-injection` — per-session coverage-testing fault injection through `registerDispatchHook` |
| `crates/plugin-files` | `ohos.files` — file dialogs (open/save/folder/mixed), `open-file`, `reveal-in-dir` (pure OpenHarmony), plus `trash-item` & `get-file-icon` (raw `Uint8Array` PNG) via `HmsFilesProvider` (`plugins/files-hms`) or a custom `FilesPlatformProvider` |
| `crates/plugin-menu` | `ohos.menu` — desktop menu bar (`MenuBarRegistry`), context/popup menus, and per-session menu events |
| `crates/plugin-navigation` | `ohos.navigation` — mobile top navigation bar (back, stack, bar items) and bottom tab bar via `NavigationSlot` |
| `crates/plugin-notification` | `ohos.notification` — system notifications (with raw `Uint8Array` image/avatar), badges, response parsing, dismiss |
| `crates/plugin-permission` | `ohos.permission` — async permission request |
| `crates/plugin-resource` | `ohos.resource` — inbound-only: synchronized `Arc<Mutex<NativeResourceManager>>` seeded from `initContext` and refreshed on `onInstall` |
| `crates/plugin-statusbar` | `ohos.statusbar` — desktop status-bar tray icon, menu groups & predefined actions (shares `AboutMetadataData` with `plugin-menu`; inject `HmsStatusbarProvider` from `plugins/statusbar-hms` or a custom `StatusbarPlatformProvider`) |
| `crates/plugin-system-state` | `ohos.system-state` — thermal/sleep/network/power/display/locale/proxy/now-playing state and per-session event streams |
| `crates/plugin-updater` | `ohos.updater` — app update `check` and `download-and-install` (inject `HmsUpdaterProvider` from `plugins/updater-hms` or a custom `UpdaterPlatformProvider`) |
| `crates/plugin-url` | `ohos.url` — `context.openLink` (`open-url`) and `check-scheme` |
| `crates/plugin-webview` | `ohos.webview` — WebView create, controller, custom protocol, JS proxy, callbacks; also hosts the main-thread-sync `ohos.webview-sync` (live URL) facade |
| `crates/plugin-window` | `ohos.window` — async avoid-area, prompt dialogs, custom cursor, window icon, and multi-window operations |

Every `crates/plugin-<name>` is paired with a pure-OpenHarmony ArkTS HAR in `plugins/<name>` (zero `@hms.*` or HMS-only `@kit.*` imports, and no pinned `"runtimeOS"` in `build-profile.json5`) that exports the matching `BridgePluginFactory`. Capabilities backed by HMS-only kits (`@kit.FileManagerServiceKit`, `@kit.DeskTopExtensionKit`, `@kit.AccountKit`, `@kit.AppGalleryKit`) live in optional companion HARs (`plugins/<name>-hms`, pinning `"runtimeOS": "HarmonyOS"`) exporting `Hms*Provider` implementations injected via the base plugin constructor (`new FilesPlugin(new HmsFilesProvider())`, etc.); without a provider, HMS-backed actions throw deterministic `Unsupported: ...` errors via `Unsupported*PlatformProvider`. Core (`crates/ability`) never imports any `plugin-*` crate. The dependency direction is mirrored on the ArkTS side: the core HAR (`native_ability`) never imports any `@ohos-rs/ability-plugin-*` package — plugin HARs depend on `@ohos-rs/ability` and on sibling plugin HARs exactly when their Rust crates do (e.g. `plugins/statusbar` -> `plugins/menu`, matching `crates/plugin-statusbar` -> `crates/plugin-menu`), never the reverse. Cross-cutting interception (fault injection) is not a built-in: a plugin registers a `BridgeDispatchHook` via `BridgePluginContext.registerDispatchHook` during `onInstall`, and `BridgeHost` consults the session's hooks before every plugin invocation.

### Startup Flow

1. `NativeAbility.onCreate` opens each module/session `BridgeHost`, injects that module's bridge transport independently from rendering, then uses the Rust registry's `{ id, execution, requires }` declarations to select matching ArkTS factories before emitting `ability-create`. Plugins and application registration never select by module.
2. `NativeAbility.onWindowStageCreate` provides the `WindowStage`, emits `window-stage-create`.
3. Each `DefaultXComponent.aboutToAppear` binds one distinct native module, resolves and observes that component's actual `Window`, injects that module's root `FrameNode`, then emits its `ui-context-ready`. One Ability may host multiple components/modules, including across windows; the same module cannot back two components concurrently.
4. Rust entry: `#[ability] fn init(app: OpenHarmonyApp)` → `app.register_plugin(P)…` then `app.run_loop(|event| …)`.
5. Per-module teardown order: `ui-context-destroy` → component detach → `window-stage-destroy` → `ability-destroy` → dispose host/session.

### Key Patterns

- **`BridgePlugin` trait** (`crates/ability/src/bridge/mod.rs`) — the stable Rust contract: `type Mode = AsyncBridge | MainThreadSyncBridge`, `const ID`, `REQUIRED_CONTEXTS` (`ability` | `window-stage` | `ui-context`). `Mode` is a closed trait, not a runtime flag. There is no numeric plugin version; incompatible ABI changes use a new action/typeName.
- **`impl_bridge_napi_type!(T, "ohos.<plugin>.<TypeName>")`** — pins a stable ABI typeName for `#[napi(object)]` structs; ArkTS validates the same string at parse and backfills it on response.
- **Async mode** — Rust worker calls `BridgeRuntime::call_async::<P, Req, Resp>("action", req, options)`; data must be `Send + 'static`; the TSFN turns the ArkTS Promise into a future.
- **Sync mode** — main thread: inside an active N-API callback, `app.with_main_thread_bridge(env, |b| b.call_sync::<P, Req, Resp>(…))`; workers: `BridgeRuntime::call_sync_from_worker` (TSFN, execution still on the main thread, must not be called from the N-API main thread). `BridgeMainThread` is `!Send + !Sync`, never cached.
- **Platform callbacks** — ArkTS normally calls instance-scoped `context.invokeNativeSync(event, reqTypeName, respTypeName, value)`; Rust answers in `BridgePlugin::on_main_thread_event` within the same callback. Only genuinely process-global transitions (ArkWeb engine initialization) use `invokeNativeSyncProcessWide`. Fail-open (navigation) vs fail-closed (download) per event.
- **One component tree per native module** — each `DefaultXComponent` owns the single root `FrameNode` for its module, injected before that host's `ui-context-ready`; plugins mount via `context.appendChild(key, node, cleanup)` / `removeChild(key)`. Multiple components/windows use multiple modules, while multiple WebViews in one component use distinct IDs. Built-in `ohos.node` gives Rust opaque u32 handles; `FrameNode` values never cross N-API.
- **Component-window routing** — `windowStageEvent` remains Ability-scoped, but size/rect/avoid-area/keyboard listeners are attached to the actual `Window` resolved from each component's `UIContext`; those events are never broadcast from the main window to sub-window modules.

## Plugin Contract Rules

Read `docs/plugin-development-standard.md` (the single authoritative spec, Chinese) and invoke the bundled `named-napi-contracts` skill before adding or modifying any plugin. Non-negotiable rules:

- Paired packages only: `crates/plugin-<name>` + `plugins/<name>` (pure OpenHarmony; zero `@hms.*` imports and no `"runtimeOS"` pin). HMS-only kit implementations must live in companion `plugins/<name>-hms` provider HARs injected through the base plugin constructor rather than imported by base plugin HARs. ID, Mode, and requires must be **identical on both sides** (`BridgeHost.configurePlugins` hard-validates). `LazyPlugin` has no module filter; each Rust registry selects its own matching factory.
- **No JSON or Base64 binary transport across the bridge, ever.** All requests/responses/platform callbacks are named N-API values (`Uint8Array` for binary payloads like icons, images, and artwork). `BridgeJson`, `call_json`, `bridgeJson`, `requireBridgeJson`, `JSON.stringify/parse` are banned; `serde`/`serde_json` are not allowed in workspace manifests. Built-in scalars: `std.string`, `std.bytes`, `std.bool`, `std.i32`, `std.f64`.
- **Instance-scoped state only.** Store event senders and session state on the registered `BridgePlugin` instance (cleared on `PluginLifecycleEvent::AbilityDestroyed`), never in process-global `OnceLock` event channels or `AppStorage` magic keys. Only genuinely process-global platform transitions (ArkWeb engine scheme registration before `initializeWebEngine()`) use process-wide state.
- Actions are kebab-case verb phrases (`create`, `get-avoid-area`, `evaluate-script`); IDs/actions/typeNames match `^[A-Za-z0-9._-]+$`. Rust fields snake_case, ArkTS camelCase.
- Never store `Env`, `napi_value`, `napi_ref`, ArkTS objects/functions in workers, statics, or long-lived caches. Sync paths never `await`; async paths never hold `Env`.
- Platform objects live in ArkTS only. Plugins subscribe to the lifecycle chain — never replace `NativeAbility` lifecycle callbacks. `onDispose` must be idempotent and must not block other plugins' dispose.
- WebView specifics: schemes must be registered via `WebviewProtocol::register` **before** `WebviewController.initializeWebEngine()`; custom protocol (URL requests) and JS proxy (`window.<obj>.<method>()`) are distinct bridges; `transparent` is expressed at `create` time.

## Adding a New Plugin

Follow the local spec `docs/plugin-development-standard.md` (§1 creation order, §3 named N-API contracts, §8 registration/assembly, §9 acceptance checklist) plus the full implementation checklist in the bundled `.agents/skills/named-napi-contracts/` skill.

## Commit & Pull Request Convention (Mandatory)

All commits and pull requests in this repository **must** follow the NSH convention:

```text
<area>: <What the change does>
```

- **Area**: lower case, **one** area only (never comma-separated; pick the primary area when a change spans multiple areas), e.g., `ability`, `derive`, `window`, `webview`, `menu`, `statusbar`, `clipboard`, `navigation`, `notification`, `files`, `audio`, `accessibility`, `system-state`, `demo`, `docs`, `ci`, `release`, `scripts`, `plugins`.
- **Subject**: starts with a capital letter, uses the imperative mood, has **no trailing period**, and fits in ~72 characters including `<area>: `. Describe what the change does rather than which files moved (e.g., `demo: Remove unused verification scripts, report, and rule files`, not `demo: Update files`).
- **No Conventional Commits prefixes**: never use `feat:`, `fix:`, `chore:`, `refactor:`, or scoped prefixes like `fix(ability):` in commit subjects or PR titles.
- **Body** (optional for trivial changes): wrapped at 72 columns; explains the problem, approach, and trade-offs.
- **Pull requests**:
  - One PR does one thing; keep diffs focused and avoid unrelated refactors or cleanup.
  - PR title must follow `<area>: <What the change does>` (PRs are squash-merged with the PR number appended).
  - PR description must be in English with `## Description`, `## How to Test`, and `## Checklist`; include `## Public API` (signatures + one-line purpose) and `## Breaking Changes` (with `diff` migration snippet) whenever public Rust/ArkTS APIs or CLI/config contracts change.

## Key Dependencies

- **N-API bridge**: `napi-ohos`, `napi-derive-ohos`, `napi-build-ohos`, `napi-sys-ohos` (1.2, napi8)
- **OHOS bindings**: `ohos-arkui-binding`, `ohos-xcomponent-binding`, `ohos-web-binding`, `ohos-ime-binding`, `ohos-display-binding`, `ohos-hilog-binding`, `ohos-resource-manager-binding`
- **Tooling**: pnpm@10.22.0; `@ohos-rs/oxk` (oxk format/lint for ets/js/ts/json5); `@j178/prek` hooks; `ohrs` for native module builds
