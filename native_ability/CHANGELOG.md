# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

- Keep the bridge session alive across a main-UIAbility handoff (multi-UIAbility session keepalive): `AbilityStageRegistry` / `WindowManager` track a dynamic primary window id and promote a surviving independent stage when the primary stage is unregistered (excluding terminating stages); `SessionTeardown.propagatePrimaryPromotion` rebinds bridge hosts, `ProcessInitializer` context mapping and Rust `onPrimaryStagePromoted` observers when a promoted primary closes; `NativeAbility.onDestroy` skips teardown when the session was already handed off or finalized elsewhere; `BridgeHost.dispose` releases module ownership synchronously so a relaunch during an in-flight dispose does not race; `WindowManager.closeAbility` never falls back to a promoted primary when stage 0 is gone; `terminateAllAbilityWindows` bounds non-primary terminations with a per-step timeout; duplicate launch recovers the existing session instead of creating a new one; a process-exit latch (`BridgeHostRegistry.markProcessExiting`) set on final teardown makes any duplicate UIAbility launched into the same process during the exit terminate itself instead of creating a session against the exited Rust runtime.

### Fixed
- Allow `@ohos-rs/ability` (`native_ability`) and its unit tests to compile against pre-API-26 SDK declarations (such as HarmonyOS 6.1.1 / API 24) by typing the guarded `zLevelAboveParentLoosened` assignment through a local `SubWindowOptions` extension without changing API 26 runtime behavior (#167).

### Changed
- `NativeAbility.onPrepareToTerminate` and `onPrepareToTerminateAsync` (invoked for Ability pre-termination when the host declares `ohos.permission.PREPARE_APP_TERMINATE`; API 15+ title-bar close buttons continue to route through per-window `windowWillClose`) run the lifecycle `onPrepareToTerminate` probes before calling `requestWindowClose`, so an app-level probe veto stops termination before `CloseRequested` is dispatched. `NativeWindowAbility` keeps calling `requestWindowClose` directly: closing an independent window is not an app exit and must not dispatch the app-level prepare-to-terminate probe.

## [1.0.0-beta.11] - 2026-12-17

### Changed
- [**breaking**] `SubWindowOptions` now preserves the system size and position
  when the corresponding fields are omitted. Supply `width` and `height`
  together as positive pixel counts, and `x` and `y` together as signed pixel
  coordinates. A display-only move reuses the current origin on the target
  display. Existing native callers that send all four fields keep their
  explicit bounds.

## [1.0.0-beta.10] - 2026-12-16

- refactor: remove dead code, unused files, and duplicate window state (#157)

## [1.0.0-beta.9] - 2026-12-15

- `WindowManager.setWindowLimits` clamps a zero minimum width/height to 1 px.
  The system treats 0 as "keep the current value", so an existing minimum
  could never be lifted.
- Window teardown releases the focused-window tracker and the legacy
  key-synthesis controller entry; spawned-UIAbility windows close through
  `terminateSelf`, which bypasses `removeWindow` and previously leaked one
  entry per instance.
- Forward multi-display layout updates (`onDisplayLayoutChange`), `createSubWindow`
  settlement (`onFloatWindowRegistered`), non-main window cache cleanup
  (`onSubWindowClosed`) and PC/2in1 `onPrepareToTerminateAsync` probes through
  `ApplicationLifecycle`, seed `drawableRect` snapshots post-load, and feed
  screen-global cursor positions from both `MainPage` and `FloatPage`.
- Route window close requests, `windowStatusChange`, `onContinue` snapshot reads, desktop
  form-factor detection, `createSubWindow` binding, and API 12 cursor fallback through
  `ApplicationLifecycle` / `BridgeBindings` / `BridgeHostRegistry` instead of top-level `Module`
  free functions and `AppStorage` raw-module lookups, and skip `.onMouse` N-API cursor feeds on
  windows tracked natively via `api-15` mouse event filters (#144).

## [1.0.0-beta.8] - 2026-12-02

- fix(navigation): move UI/back-press APIs to navigation plugin and support multi-window (#134)
- feat: add underlay hit-test hole-punching and mobile ohos.navigation plugin (#132)

## [1.0.0-beta.7] - 2026-11-23

- feat: extend WebView input, window geometry and notifications (#128)

## [1.0.0-beta.6] - 2026-11-15

- feat(plugins): add typed menu, statusbar, webview history, and default motion routes (#124)

## [1.0.0-beta.5] - 2026-11-02

- perf(ability): query SDK version, device type, and SysCap via native C NDK (#120)
- fix(ability): synchronize initial Configuration and merge partial updates (#118)

## [1.0.0-beta.4] - 2026-10-27

- Align Float-window title bars with native window dimensions, control icons and system theme
  colors, including focus, hover, pressed and disabled states. Hide the title with decorations
  disabled and disable custom resize handles while maximized.
- Keep the Float-window restore icon and action in sync when apps targeting API 12/13 receive
  `FULL_SCREEN` for maximized windows.

## [1.0.0-beta.3]

- Add desktop/mobile window management, native Float-window pages, window attachments and
  per-window focus, close, resize, input and redraw routing.
- Add a shared process initializer for Rust and compatible C/SDL native modules; forward SDK
  and distribution API versions, display information and window creation callbacks.
- Add menu-bar hosting, decoration/layout updates and throttled window-rectangle delivery.
- Add launch URI/Want delivery, continuation save/restore handling and warm-stage restore guards.
- Add generic `registerDispatchHook` interception for optional plugins without importing plugin
  packages into the core HAR.
- Extend `DefaultXComponent` input/key handling and window render exports while preserving
  session ownership and deterministic lifecycle cleanup.
- Align the core HAR version to the workspace's unified `1.0.0-beta.3` release.

## [1.0.0-beta.2]

- **Breaking**: remove `EagerPlugin`; every ArkTS plugin instance is now scoped to one
  module/session, and `PluginBase` rejects instance reuse. Module-owned resources stay in the
  corresponding registered Rust plugin instance.
- **Breaking**: plugin hooks receive `BridgePluginHookContext` with cancellation, and native
  `render(slot, renderOwner)` receives a per-appearance owner plus `disposeRender` cleanup.
- **Breaking**: generic bridge bindings move from component `render` to
  `init(bindings, bridgeOwner, context)` / `disposeBridge(bridgeOwner)`. The transport now follows
  the module's Ability session, so ability-only plugins do not depend on XComponent appearance.
- Propagate `renderOwner` through Rust XComponent surface/input/frame callbacks so stale native
  callbacks cannot mutate a replacement component's window, IME or geometry state.
- Serialize Ability/WindowStage/UI lifecycle with generation guards, bounded hook watchdogs and
  prepare-then-activate startup so Rust sinks exist before ability plugin installation.
- **Breaking**: enforce one `DefaultXComponent` per native module. One Ability supports multiple
  components/windows through distinct modules; the same module cannot belong to two active
  Ability sessions. Duplicate/empty `moduleName` entries fail configuration immediately, and the
  generated native `render` export also rejects a second concurrent root.
- **Breaking**: remove `windowKey`/`windowScope` and the `window_key` fields from `ohos.node` and
  WebView create contracts. Multiple WebViews use distinct IDs in the same module/component.
- **Breaking**: `BridgePluginContext.getWindow()` resolves the Window that owns the current
  module/component. `ohos.window` now requires `ui-context`, so sub-window queries no longer fall
  back to the Ability's main window.
- Route size/rect/avoid-area/keyboard callbacks from each component's actual Window to only its
  native module; only `windowStageEvent` remains Ability-wide.
- Add named `invokeNativeSyncProcessWide` for process-global plugin transitions; ArkWeb engine
  initialization uses it to coordinate all active plugin facades before the first WebView.
- **Breaking**: remove numeric plugin versions and module filters from the public plugin contract.
  Rust registries export `{ id, execution, requires }`; each Host automatically selects and
  validates the matching ArkTS factory.

## [1.0.0-beta.1]

- **Breaking**: normalized node mounting — the named-slot model (`BridgeNodeSlot` /
  `BridgeNodeHost` / `slotId`) is gone. WebView `FrameNode`s mount into the module root tree
  (`context.appendChild`, host-owned unique key), full-bleed by default.
- **Breaking**: `CreateRequest`/`ControllerRequest`/`ScriptRequest`/`CreateResponse` drop
  `slotId`; `CreateRequest` gains optional `parentHandle` (`ohos.node` container handle) so an
  RS-layer node tree can adopt WebViews as children.
- The module/component root exists before `ui-context-ready`; `onInstall` can mount.
- Business layering is page `Stack` declaration order; `underlay`/`foreground` hosts are gone.

## [1.0.0-beta.0]

- Pluginized bridge: typed `BridgePlugin` contract (async / main-thread sync), `BridgeRuntime` / `BridgeMainThread` capabilities, named N-API values only (no JSON transport).
- Support worker-originated synchronous plugin calls through TSFN (`BridgeRuntime::call_sync_from_worker`).
- Add `EagerPlugin` / `LazyPlugin` factory model and attach the inbound event sink at ability create.
- Pluginize platform capabilities: app-control, files, permission, resource, url, webview, window.
- Fix WebView controller references released safely on dispose / last clone drop.

## [0.4.0-beta.7]

- Fix onBackPressIntercept ran failed.

## [0.4.0-beta.6]

- Support embedded webview

## [0.4.0-beta.5]

- Add ResourceManager when init

## [0.4.0-beta.4]

- Fix onBackPress trigger logic

## [0.4.0-beta.3]

- Add avoidArea event
- Add onBackPress event

## [0.4.0-beta.2]

- Support requestPermission method

## [0.4.0-beta.1]

- Fix gesture for XComponent

## [0.4.0-beta.0]

- Support non-full mode render.
- Add `oxc-ark` to format code.

## [0.3.0]

- Allow render xcomponent and webview at the same time.
- Add sync method to load dynamic library.

## [0.2.2]

- Fix: allow enable devtools

## [0.2.1]

- Allow load page with html string.
- Allow load url with custom headers.

## [0.2.0]

- Support webview render mode.

## [0.1.5-beta.0]

- Add Webview render mode.

## [0.1.2]

- Use XComponent's `on_frame` to replace `onFrame` callback.

## [0.1.1]

- Revert: Use `native soloist` to replace `onFrame` callback.

## [0.1.0]

- Use `native soloist` to replace `onFrame` callback.

## [0.0.2]

- Allow use custom page or route
- Move default xcomponent to a single component

## [0.0.1]

- init package
