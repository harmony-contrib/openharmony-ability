# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.13](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-window-v1.0.0-beta.12...openharmony-ability-plugin-window-v1.0.0-beta.13) - 2026-12-29

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.12](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-window-v1.0.0-beta.11...openharmony-ability-plugin-window-v1.0.0-beta.12) - 2026-12-21

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.11](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-window-v1.0.0-beta.10...openharmony-ability-plugin-window-v1.0.0-beta.11) - 2026-12-17

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.10](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-window-v1.0.0-beta.9...openharmony-ability-plugin-window-v1.0.0-beta.10) - 2026-12-16

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.9](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-window-v1.0.0-beta.8...openharmony-ability-plugin-window-v1.0.0-beta.9) - 2026-12-15

### Added
- window and multi-display enhancements (converged #137, part 2/5 of #129) ([#145](https://github.com/harmony-contrib/openharmony-ability/pull/145))

### Fixed
- *(ability,window)* unify SSD and CSD client-rect geometry across window hosts ([#148](https://github.com/harmony-contrib/openharmony-ability/pull/148)) ([#148](https://github.com/harmony-contrib/openharmony-ability/issues/148) [#148](https://github.com/harmony-contrib/openharmony-ability/issues/148) )

### Other
- [**breaking**] unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input ([#149](https://github.com/harmony-contrib/openharmony-ability/pull/149)) ([#150](https://github.com/harmony-contrib/openharmony-ability/pull/150))

### Added

- Window geometry and resize APIs:
  - `get_window_rects` (`get-window-rects` / `ohos.window.RectsResponse`): returns the WM outer
    `windowRect` and raw OS `drawableRect` from one `getWindowProperties()` snapshot (system
    container-modal decorations only; does not deduct ArkTS `FloatPage` CSD title bars).
  - `get_client_rects` (`get-client-rects` / `ohos.window.ClientRectsResponse`): computes the WM
    outer `windowRect` and exact window-relative `clientRect` on demand in ArkTS, deducting both
    OS system decorations (SSD) and any visible `FloatPage` CSD title bar while keeping client-area
    shell slots inside.
  - `resize_inner_window` (`resize-inner`): resizes a window so its exact client area matches the
    requested width/height (paired with `get_client_rects`).
  - `set_client_limits` (`set-client-limits`): sets min/max client-area size limits in physical px,
    compensating on demand for OS SSD and visible `FloatPage` CSD (passing all zeros clears limits
    without reading geometry). `set_window_limits` (`set-limits`) preserves `1.0.0-beta.8`
    outer-frame semantics.
  - `set_resize_by_drag` (`set-resize-by-drag`).
- Opt-in synchronous NDK fast paths behind a monotone Cargo feature ladder
  (`api-22` ⇒ `api-20` ⇒ `api-15`): `get_window_rects_sync` (`@since 15`, raw OS `windowRect` and
  `drawableRect`), `pointer_location_sync` (`@since 20`) and `set_cursor_icon_sync` (`@since 22`).

### Changed

- `set_cursor_visible` / `try_set_cursor_visible` try native `OH_Input_SetPointerVisible` first
  when `api-22` is enabled and fall back to the ArkTS bridge action on `801` (`NotSupported`).

### Removed

- **Breaking**: removed the unused raw-window bridge path (`create-os-window`, `WindowCreateRequest`,
  `WindowCreateResponse`, `WindowClient::create_os_window`). Window creation goes exclusively
  through `openharmony_ability::window::create_os_window` (`OpenHarmonyApp::create_os_window`),
  enforcing a single window-ID namespace (`0` = calling component's window, `>0` = `WindowManager`-managed window).

## [1.0.0-beta.8](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-window-v1.0.0-beta.7...openharmony-ability-plugin-window-v1.0.0-beta.8) - 2026-12-08

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.7](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-window-v1.0.0-beta.6...openharmony-ability-plugin-window-v1.0.0-beta.7) - 2026-11-23

### Added
- extend WebView input, window geometry and notifications ([#128](https://github.com/harmony-contrib/openharmony-ability/pull/128))

## [1.0.0-beta.6](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-window-v1.0.0-beta.5...openharmony-ability-plugin-window-v1.0.0-beta.6) - 2026-11-15

### Fixed
- *(window)* [**breaking**] use system prompt dialogs ([#127](https://github.com/harmony-contrib/openharmony-ability/pull/127)) ([#127](https://github.com/harmony-contrib/openharmony-ability/issues/127) [#127](https://github.com/harmony-contrib/openharmony-ability/issues/127) )

### Other
- Add typed viewport, cookie, notification and prompt choice capabilities

## [1.0.0-beta.5](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-window-v1.0.0-beta.4...openharmony-ability-plugin-window-v1.0.0-beta.5) - 2026-11-02

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.4](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-window-v1.0.0-beta.3...openharmony-ability-plugin-window-v1.0.0-beta.4) - 2026-10-27

### Added
- *(window)* add status bar visibility and style control ([#106](https://github.com/harmony-contrib/openharmony-ability/pull/106)) ([#106](https://github.com/harmony-contrib/openharmony-ability/issues/106) [#106](https://github.com/harmony-contrib/openharmony-ability/issues/106) )

### Other
- release plz ci ([#112](https://github.com/harmony-contrib/openharmony-ability/pull/112))
- Fix desktop window, menu and input lifecycles ([#93](https://github.com/harmony-contrib/openharmony-ability/pull/93))

- Add API 12 status-bar visibility, content color and optional ARGB background through
  `WindowClient::set_status_bar`, separate from desktop tray APIs.
- Run the status-bar bridge regression suite in PR CI, including cancellation and
  native-operation failure coverage.
- Add a real Rust-to-platform status-bar demo with native color and navigation-preservation
  assertions, plus device acceptance instructions.

## [1.0.0-beta.3]

- Expand window creation and control with display selection, decorations, transparency,
  fullscreen/focus, geometry, limits, visibility/state, topmost/title and attention requests.
- Add IME positioning, draggable/keep-screen-on settings, cursor visibility/style and real
  platform window-ID queries through named N-API requests.
- Add cancellable prompts anchored in window-content vp coordinates, display-filtered window
  stacking queries, validated RGBA custom cursors and window icons.
- Keep operations scoped to the component's actual window and await platform mutations.
- Inherit version `1.0.0-beta.3`, Rust edition `2021`, and license `MIT OR Apache-2.0`
  from the Cargo workspace.
