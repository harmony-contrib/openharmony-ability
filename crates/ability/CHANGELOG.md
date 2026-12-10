# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Expose `BridgeRuntime::is_main_thread` so plugins can tell whether they already run on the
  N-API main thread before choosing between a direct native call and the main-thread scheduler
  (`BridgeRuntime::main_thread`), which would deadlock if awaited from the main thread itself.
- Per-window focus, avoid-area and window-stage events: lifecycle events carry
  the originating `window_id` (0 = primary), avoid areas are stored per
  `(window_id, area_type)` and readable through `avoid_area_for`; `avoid_area`
  still returns the primary window's area.
- Native UIAbility window spawning: pending-instance tracking and wakers,
  label→window-id registry, color-mode completion reporting, and
  `onPrepareToTerminate` (`Event::PrepareToTerminate`, `TerminateAnswer`).
- `ApplicationLifecycle` callbacks: `environmentCallback.onDisplayLayoutChange`
  (multi-display position overlay) and
  `windowStageEventCallback.onFloatWindowRegistered` (legacy `createSubWindow`
  settlement).
- Per-window drawable rect (`set_window_rects` with an optional `drawable`
  rect, read through `inner_rect_for`), replacing the latched decoration-height
  heuristic with the system's own `drawableRect` snapshot.
- Multi-display enumeration (`all_displays`, `default_display`) with position
  overlay pushed from ArkTS through the lifecycle
  `onDisplayLayoutChange` callback as a typed `DisplayPosition` array, plus
  `virtual_pixel_ratio`.
- Window privacy mode (`set_window_privacy_mode`, `WindowPrivacyError`).
- Pointer queries and control: `pointer_location` (global pointer location and
  display id, @since 20) and `set_pointer_style` / `set_pointer_visible`
  (@since 22), all reporting through `PointerError`. The `GlobalPointerLocation`
  snapshot is plain data; the calls are compiled in only by the api-20 /
  api-22 features.

### Changed

- **Breaking:** `StageEventType` implements `TryFrom<i32>` instead of `From<i32>`. An
  unrecognized window-stage code now returns `Err(<code>)` and the lifecycle dispatcher
  logs and drops that event instead of panicking the bridge thread. Callers of
  `StageEventType::from(code)` must switch to `try_from(code)` and handle the error.
- **Breaking:** `Event::WindowDestroy`, `Event::GainedFocus` and
  `Event::LostFocus` are now struct variants carrying `window_id` (0 =
  primary); update matches to bind the field (or use `..`). `Event` also gains
  `PrepareToTerminate { window_id, answer }`.
- **Breaking:** every `PluginLifecycleEvent` variant (`AbilityCreated`,
  `AbilityDestroyed`, `WindowStageCreated`, `WindowStageDestroyed`,
  `ConfigurationUpdated`, `MemoryLevel`, `WindowStageEvent`, `UiContextReady`,
  `UiContextDestroyed`, ...) now carries `window_id`. Update matches to bind
  the field (or use `..`).
- **Breaking:** `PluginLifecycleEvent::from_arkts` now takes the originating
  `window_id` alongside the kind string.
- **Breaking:** `OpenHarmonyApp::cursor_position` returns
  `Result<(f64, f64), CursorUntracked>`; callers must handle the untracked case
  instead of receiving a default position.
- **Breaking:** `OpenHarmonyApp::set_window_rect` is replaced by
  `set_window_rects(window_id, outer, drawable)`.
- New `display_layout` module (its items are re-exported at the crate root)
  for multi-display enumeration and ArkTS-pushed positions.
  `openharmony_ability::display` keeps re-exporting the
  `ohos_display_binding` raw API under the same path as previous releases;
  its API 14+ items follow the feature gate described below.
- The native display/window fast paths are opt-in through cargo features, each
  of which raises the minimum API: `api-14` compiles in
  `all_displays` (`OH_NativeDisplayManager_CreateAllDisplays`, @since 14) and
  `api-15` the window geometry / privacy reads
  (`OH_WindowManager_GetWindowProperties`, `SetWindowPrivacyMode`, @since 15).
  OpenHarmony's musl loader resolves every `UND` symbol eagerly, so a default
  build adds no reference to the API 14+ display symbols, the API 20 display
  position query, or `SetWindowPrivacyMode` (the API 15 window-property read
  that main already performed through `snapshot_window` is unchanged): the
  display layout degrades to the single default-display snapshot built from the
  API 12 queries plus the ArkTS-pushed positions, and `get_window_rects` /
  `set_window_privacy_mode` return `NotSupported` so the ArkTS bridge
  fallbacks stay in charge. `api-20` adds the pointer location query
  (`OH_Input_GetPointerLocation`, @since 20) and the display position overlay,
  and `api-22` adds the pointer style / visibility calls
  (`OH_Input_SetPointerStyle` / `OH_Input_SetPointerVisible`, @since 22). The
  levels are cumulative (`api-22` ⇒ `api-20` ⇒ `api-19` ⇒ `api-15` ⇒
  `api-14`), so one feature selects every lower fast path as well. The
  re-exported raw `openharmony_ability::display` binding follows the same
  gate: its API 14+ items are available only with the
  matching feature enabled (`all_displays` needs `api-14`, `display_position`
  needs `api-20`), so downstream code using them must opt in.
- `OpenHarmonyApp::{store_continuation, is_continuation_restore,
  take_continuation_data}` read and write the app instance's session state
  (`OpenHarmonyAppInner`) like every other session field; continuation stays
  launch-scoped (primary instance only), and the `plugin-continuation` facade
  holds the same app handle so both observe one store per module.

### Removed

- **Breaking:** `OpenHarmonyApp::decor_height`, `decor_height_for`,
  `register_decor_change_callback` and `remove_decor_change_callback` (replaced
  by the per-window drawable rect).
- **Breaking:** `generate_window_id` (unused; window ids come from the platform
  or the N-API layer).

## [1.0.0-beta.6](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-v1.0.0-beta.5...openharmony-ability-v1.0.0-beta.6) - 2026-12-08

### Other
- *(deps)* upgrade ohos native binding dependencies ([#141](https://github.com/harmony-contrib/openharmony-ability/pull/141)) ([#141](https://github.com/harmony-contrib/openharmony-ability/issues/141) [#141](https://github.com/harmony-contrib/openharmony-ability/issues/141) )

## [1.0.0-beta.5](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-v1.0.0-beta.4...openharmony-ability-v1.0.0-beta.5) - 2026-11-02

### Fixed
- *(ability)* synchronize initial Configuration and merge partial updates ([#118](https://github.com/harmony-contrib/openharmony-ability/pull/118)) ([#118](https://github.com/harmony-contrib/openharmony-ability/issues/118) [#118](https://github.com/harmony-contrib/openharmony-ability/issues/118) )

### Other
- *(ability)* query SDK version, device type, and SysCap via native C NDK ([#120](https://github.com/harmony-contrib/openharmony-ability/pull/120)) ([#120](https://github.com/harmony-contrib/openharmony-ability/issues/120) [#120](https://github.com/harmony-contrib/openharmony-ability/issues/120) )

## [1.0.0-beta.4](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-v1.0.0-beta.3...openharmony-ability-v1.0.0-beta.4) - 2026-10-27

### Added
- *(window,display)* add native window snapshot wrapper and re-export display/window_manager bindings ([#110](https://github.com/harmony-contrib/openharmony-ability/pull/110)) ([#110](https://github.com/harmony-contrib/openharmony-ability/issues/110) [#110](https://github.com/harmony-contrib/openharmony-ability/issues/110) )
- *(ability)* add retained native attachment and content root ownership ([#99](https://github.com/harmony-contrib/openharmony-ability/pull/99)) ([#99](https://github.com/harmony-contrib/openharmony-ability/issues/99) [#99](https://github.com/harmony-contrib/openharmony-ability/issues/99) )
- *(input)* preserve native discrete wheel step metadata ([#98](https://github.com/harmony-contrib/openharmony-ability/pull/98)) ([#98](https://github.com/harmony-contrib/openharmony-ability/issues/98) [#98](https://github.com/harmony-contrib/openharmony-ability/issues/98) )

### Other
- release plz ci ([#112](https://github.com/harmony-contrib/openharmony-ability/pull/112))
- Fix desktop window, menu and input lifecycles ([#93](https://github.com/harmony-contrib/openharmony-ability/pull/93))

- Move `NativeAttachment` and `ContentRoot` ownership into Ability; bindings now
  supplies only node, content and retention primitives. Strong N-API references
  keep attached FrameNode/NodeContent objects alive until successful retirement.
- **Breaking:** native ready requests decode without mounting. Main-thread
  handlers must explicitly call `receipt.attach(&event)`. Use Ability's
  `NativeAttachment`, key callbacks only by `target_id`, and dispatch them inside
  `NativeAttachment::dispatch`. Unknown/retired IDs are errors; IDs are never reused.
- **Breaking:** `NativeAttachment::with_child` returns a `Result`, and retirement
  permanently closes its target. Create a new target for a new content generation.
- Add `AxisEventData::scroll_step` for discrete wheel metadata. Zero means
  unavailable, not one detent; raw axis deltas retain their existing sign and units.
- **Breaking:** `AxisEventData` is now non-exhaustive. Consumers must match with
  `..` and use framework-provided snapshots instead of constructing struct literals.
- The opt-in `mouse` feature additionally forwards ArkUI `api-17` for wheel-step
  queries. Its existing XComponent cancellation support still requires API 18.

## [1.0.0-beta.3]

- Add window-specific surfaces, redraw, input, resize, focus and close events, with per-window
  native handles, geometry, avoid areas, IME state and wake/redraw routing.
- **Breaking**: `Event::WindowResize` now carries `{ window_id, size }`; applications must update
  event matches and route sub-window events by window ID.
- Add optional ArkUI keyboard snapshots and synchronous key consumption (`keyboard`), API 18
  mouse cancellation (`mouse`), stylus support (`stylus`), and native file drag/drop (`drag`).
  Keep raw XComponent keyboard/pointer delivery available without these optional features.
- Add window creation and API 22 cursor-grab helpers, SDK/distribution version queries, and
  feature-gated logging macros; `log` and `window` are enabled by default.
- Store launch URI, Want parameters and continuation restore state on the app session; expose
  a source-side continuation snapshot for the synchronous platform save callback.
- Improve IME editing, render frame delivery and teardown; release native render callbacks and
  gestures before their ArkUI root is dropped.
- Resolve the event-loop waker at wake time so proxies created before lifecycle initialization
  can still deliver worker-thread events after the lifecycle is ready.
- Allow interactive bridge calls to opt into timeouts up to five minutes while keeping the
  default timeout at 15 seconds.
- Inherit version `1.0.0-beta.3`, Rust edition `2021`, and license `MIT OR Apache-2.0`
  from the Cargo workspace.
