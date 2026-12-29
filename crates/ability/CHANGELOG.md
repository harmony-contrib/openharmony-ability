# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.11](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-v1.0.0-beta.10...openharmony-ability-v1.0.0-beta.11) - 2026-12-29

### Other
- Expose session and window capabilities to Rust ([#191](https://github.com/harmony-contrib/openharmony-ability/pull/191))

- Add session and window callbacks for ArkTS objects and UI Promises.
- Add `wait_for_surface`, `window_id_for_handle` and window-scoped node handles.

## [1.0.0-beta.10](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-v1.0.0-beta.9...openharmony-ability-v1.0.0-beta.10) - 2026-12-21

### Added
- *(ability)* expose PointerInputData::is_mouse_pointer and clean up ArkTS checker warnings ([#165](https://github.com/harmony-contrib/openharmony-ability/pull/165)) ([#165](https://github.com/harmony-contrib/openharmony-ability/issues/165) [#165](https://github.com/harmony-contrib/openharmony-ability/issues/165) )

### Fixed
- OHOS bridge review follow-ups (window-creation terminal failure, terminate probes, client activity) ([#172](https://github.com/harmony-contrib/openharmony-ability/pull/172))

### Changed
- [**breaking**] a failed window-creation settlement (`registered = false`) is terminal:
  `OpenHarmonyApp::is_window_ready` returns `false` and `is_window_failed` returns `true` for a
  failed window until a later successful settlement for the same id or a session reset. Use
  `take_window_failed` or `take_failed_window_ids` to consume each failure once without clearing
  the terminal failed state.
- A synchronous `create_os_window` dispatch failure cancels the pending gate without marking the
  id failed, since the caller never receives that id.

### Added
- `is_window_failed`, `take_window_failed` and `take_failed_window_ids` on `OpenHarmonyApp`.

## [1.0.0-beta.9](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-v1.0.0-beta.8...openharmony-ability-v1.0.0-beta.9) - 2026-12-17

### Added
- *(ability)* [**breaking**] let the system place and size windows by default ([#164](https://github.com/harmony-contrib/openharmony-ability/pull/164)) ([#164](https://github.com/harmony-contrib/openharmony-ability/issues/164) [#164](https://github.com/harmony-contrib/openharmony-ability/issues/164) )
- *(ability,window,webview,menu,clipboard)* end-state port of #158 onto post-#150 architecture ([#160](https://github.com/harmony-contrib/openharmony-ability/pull/160)) ([#158](https://github.com/harmony-contrib/openharmony-ability/issues/158) [#150](https://github.com/harmony-contrib/openharmony-ability/issues/150) [#160](https://github.com/harmony-contrib/openharmony-ability/issues/160) [#158](https://github.com/harmony-contrib/openharmony-ability/issues/158) [#150](https://github.com/harmony-contrib/openharmony-ability/issues/150) [#160](https://github.com/harmony-contrib/openharmony-ability/issues/160) )

### Changed
- [**breaking**] `WindowCreateParams` now takes `size: Option<Size>` and
  `position: Option<WindowPosition>` in physical pixels. Omit either pair to
  let the system choose it. To keep the previous default bounds, set
  `size: Some(Size { width: 800, height: 600 })` and
  `position: Some(WindowPosition { x: 100, y: 100 })`. Nonpositive dimensions
  fail before a window ID is reserved. Upgrade `@ohos-rs/ability` alongside
  the Rust crate so omitted pairs retain system defaults.

## [1.0.0-beta.8](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-v1.0.0-beta.7...openharmony-ability-v1.0.0-beta.8) - 2026-12-16

### Fixed
- *(ability)* preserve 2-in-1 touchpad gestures while isolating mouse input ([#155](https://github.com/harmony-contrib/openharmony-ability/pull/155)) ([#155](https://github.com/harmony-contrib/openharmony-ability/issues/155) [#155](https://github.com/harmony-contrib/openharmony-ability/issues/155) )

### Other
- remove dead code, unused files, and duplicate window state ([#157](https://github.com/harmony-contrib/openharmony-ability/pull/157))

## [1.0.0-beta.7](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-v1.0.0-beta.6...openharmony-ability-v1.0.0-beta.7) - 2026-12-15

### Added
- *(ability,webview)* expose Ability sandbox dirs and add WebView JS dialogs & file picker ([#154](https://github.com/harmony-contrib/openharmony-ability/pull/154)) ([#154](https://github.com/harmony-contrib/openharmony-ability/issues/154) [#154](https://github.com/harmony-contrib/openharmony-ability/issues/154) )
- window and multi-display enhancements (converged #137, part 2/5 of #129) ([#145](https://github.com/harmony-contrib/openharmony-ability/pull/145))
- *(webview)* route scale/fullscreen events and capture HTTPS request data (part 3/5 of #129) ([#138](https://github.com/harmony-contrib/openharmony-ability/pull/138)) ([#129](https://github.com/harmony-contrib/openharmony-ability/issues/129) [#138](https://github.com/harmony-contrib/openharmony-ability/issues/138) [#116](https://github.com/harmony-contrib/openharmony-ability/issues/116) [#138](https://github.com/harmony-contrib/openharmony-ability/issues/138) [#139](https://github.com/harmony-contrib/openharmony-ability/issues/139) [#129](https://github.com/harmony-contrib/openharmony-ability/issues/129) [#138](https://github.com/harmony-contrib/openharmony-ability/issues/138) [#116](https://github.com/harmony-contrib/openharmony-ability/issues/116) [#138](https://github.com/harmony-contrib/openharmony-ability/issues/138) [#139](https://github.com/harmony-contrib/openharmony-ability/issues/139) )

### Fixed
- crash and stability fixes (part 1/5 of #129) ([#136](https://github.com/harmony-contrib/openharmony-ability/pull/136))

### Other
- [**breaking**] unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input ([#149](https://github.com/harmony-contrib/openharmony-ability/pull/149)) ([#150](https://github.com/harmony-contrib/openharmony-ability/pull/150))
- *(abi)* [**breaking**] remove legacy top-level N-API free functions and add three-tier cursor tracking ([#146](https://github.com/harmony-contrib/openharmony-ability/pull/146)) ([#146](https://github.com/harmony-contrib/openharmony-ability/issues/146) [#144](https://github.com/harmony-contrib/openharmony-ability/issues/144) [#146](https://github.com/harmony-contrib/openharmony-ability/issues/146) [#144](https://github.com/harmony-contrib/openharmony-ability/issues/144) )

### Added

- Expose `BridgeRuntime::is_main_thread` so plugins can tell whether they already run on the
  N-API main thread before choosing between a direct native call and the main-thread scheduler
  (`BridgeRuntime::main_thread`), which would deadlock if awaited from the main thread itself.
- Multi-display enumeration (`all_displays`, `default_display`, `DisplaySnapshot`,
  `virtual_pixel_ratio`) in `display_layout` (re-exported at the crate root), merging native
  `ohos-display-binding` queries with ArkTS-pushed `DisplayPosition` overlays
  (`environmentCallback.onDisplayLayoutChange`). `openharmony_ability::display` continues to
  re-export raw `ohos_display_binding`.
- Per-window `drawableRect` geometry (`set_window_rects`, `inner_rect_for`), replacing the
  surface-latched `decor_height` estimate and preserving the last known chrome inset across
  resize events when `drawableRect` is omitted.
- Window creation readiness gating (`is_window_ready`, `is_float_window_ready`,
  `set_float_window_waker`, `unregister_pending_float`) settled via
  `windowStageEventCallback.onFloatWindowRegistered`, plus deterministic non-main window rect /
  avoid-area cache pruning (`onSubWindowClosed`).
- PC/2in1 pre-close interception (`Event::PrepareToTerminate`, `TerminateAnswer`) and
  `is_desktop_form()`.
- Opt-in NDK window and pointer fast paths behind a cumulative Cargo feature ladder
  (`api-26` ⇒ `api-22` ⇒ `api-20` ⇒ `api-19` ⇒ `api-15` ⇒ `api-14`): `get_window_rects` and
  `set_window_privacy_mode` (`api-15`), `pointer_location` (`api-20`), and
  `set_pointer_style` / `set_pointer_visible` (`api-22`).
- Cold-start `ResourceManager::configuration()` merging in `AbilityInitContext` plus
  `hap_module_name`.
- First-class `Event::WindowCloseRequested { window_id }` and
  `Event::WindowStatusChanged { window_id, status }` events, per-session
  `OpenHarmonyApp::{create_os_window, set_continue_snapshot, continue_snapshot}`,
  `ApplicationLifecycle.is_desktop`, and three-tier cursor tracking (`api-15` passive
  `ohos_window_manager_binding::Window::on_mouse_event` observer + `api-20` on-demand
  `ohos_multi_modal_input_binding::pointer_location` query with per-session cache fallback).

### Changed

- **Breaking:** `StageEventType` implements `TryFrom<i32>` instead of `From<i32>`. An
  unrecognized window-stage code now returns `Err(<code>)` and the lifecycle dispatcher
  logs and drops that event instead of panicking the bridge thread. Callers of
  `StageEventType::from(code)` must switch to `try_from(code)` and handle the error.
- **Breaking:** `Event::{WindowDestroy, GainedFocus, LostFocus}` are now struct variants carrying
  `window_id` (`0` = primary), and `Event` gains `PrepareToTerminate { answer }`.
- **Breaking:** `OpenHarmonyApp::cursor_position` returns `Result<(f64, f64), CursorUntracked>`
  and scales screen-global `vp` coordinates by `virtual_pixel_ratio()` rather than
  font-scaled `scaledDensity`.
- **Breaking:** `OpenHarmonyApp::set_window_rect` is replaced by
  `set_window_rects(window_id, outer, drawable)`.

### Removed

- **Breaking:** `OpenHarmonyApp::{decor_height, decor_height_for,
  register_decor_change_callback, remove_decor_change_callback}` and unused window-id helpers
  (`generate_window_id`, `next_window_id`, `register_ui_ability_stage`,
  `get_last_ui_ability_window_id`).
- **Breaking:** Top-level `#[napi]` free-function exports (`update_cursor_position`,
  `notify_window_close`, `notify_window_status`, `read_continue_snapshot`,
  `register_create_sub_window_tsfn`, and the N-API export on `is_desktop_device`) together with
  `drain_pending_window_closes`, `drain_pending_window_status`, `store_continue_snapshot` and
  `peek_continue_snapshot` (#144).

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
