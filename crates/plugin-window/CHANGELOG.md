# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.9](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-window-v1.0.0-beta.8...openharmony-ability-plugin-window-v1.0.0-beta.9) - 2026-12-11

### Added
- window and multi-display enhancements (converged #137, part 2/5 of #129) ([#145](https://github.com/harmony-contrib/openharmony-ability/pull/145))

### Added

- Window geometry and resize APIs: `get_window_rects` (outer and drawable rects from one
  snapshot), `resize_inner_window` and `set_resize_by_drag`, backed by the ArkTS
  `get-window-rects`, `resize-inner` and `set-resize-by-drag` actions.
- Opt-in synchronous NDK fast paths behind a monotone Cargo feature ladder
  (`api-22` ⇒ `api-20` ⇒ `api-15`): `get_window_rects_sync` (`@since 15`),
  `pointer_location_sync` (`@since 20`) and `set_cursor_icon_sync` (`@since 22`).

### Changed

- `set_cursor_visible` / `try_set_cursor_visible` try native `OH_Input_SetPointerVisible` first
  when `api-22` is enabled and fall back to the ArkTS bridge action on `801` (`NotSupported`).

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
