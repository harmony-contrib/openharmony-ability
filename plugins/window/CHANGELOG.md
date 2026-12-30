# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]






## [1.0.0-beta.13] - 2026-12-29

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.12] - 2026-12-21

- feat(ability): expose PointerInputData::is_mouse_pointer and clean up ArkTS checker warnings (#165)

## [1.0.0-beta.11] - 2026-12-17

- feat(ability,window,webview,menu,clipboard): end-state port of #158 onto post-#150 architecture (#160)

## [1.0.0-beta.10] - 2026-12-16

- refactor: remove dead code, unused files, and duplicate window state (#157)

## [1.0.0-beta.9] - 2026-12-15

- **Breaking**: removed `create-os-window`, `RawWindowPage`, and `RawWindowRegistry`; `windowId === 0`
  always targets `context.getWindow()` and `windowId > 0` always targets `WindowManager`-managed windows.

## [1.0.0-beta.8] - 2026-12-02

- Align the package version to `1.0.0-beta.8` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.7] - 2026-11-23

- feat: extend WebView input, window geometry and notifications (#128)

## [1.0.0-beta.6] - 2026-11-15

- Add typed viewport, cookie, notification and prompt choice capabilities
- fix(window)!: use system prompt dialogs (#127)

## [1.0.0-beta.5] - 2026-11-02

- fix(release): keep ohpm lockfiles in sync with manifest versions (#116)

## [1.0.0-beta.4] - 2026-10-27

- Add the named `set-status-bar` action for API 12, preserving navigation-bar settings
  and awaiting native completion before acknowledgement.
- Run status-bar targeting, validation, completion, cancellation and platform-failure
  regression tests in PR CI.
- Add demo controls for light/dark content, omitted background and transparency with
  native status/navigation color checks.

## [1.0.0-beta.3]

- Expand window creation/control for desktop and mobile, including display selection,
  decoration/transparency, geometry/limits, fullscreen, focus, visibility and window state.
- Add title/topmost/attention, IME placement, draggable/keep-screen-on, cursor and platform
  window-ID operations with runtime guards for newer APIs.
- Add cancellable prompts positioned in window-content vp coordinates, display-filtered
  stacking queries, RGBA custom cursors and window icons.
- Await platform mutations and bind operations/listeners to the component's actual window.
- Keep the existing cursor contracts only: resolve the native window for synchronous style
  errors, await fixed-size cursor installation and PixelMap release, and preserve the original
  operation error if cleanup also fails. Canceled calls never acknowledge success after cleanup.
- Align the package version to `1.0.0-beta.3` and resolve internal HAR dependencies
  through `workspace:*`.

## [1.0.0-beta.1]

- **Breaking**: all window actions now use the async bridge so Promise-based platform window
  operations are awaited before Rust observes completion.
- Adds host-scoped multi-window create, state and mutation actions; every plugin instance owns and
  disposes its own platform windows without module-aware configuration.
- **Breaking**: the plugin now requires `ui-context` and resolves the Window that owns this
  module's `DefaultXComponent`, so sub-window modules no longer query the Ability's main window.
- **Breaking**: remove the numeric plugin version and module filters; each host now selects the
  factory by ID and validates execution mode and required contexts against its Rust registry.

## [1.0.0-beta.0]

- Initial release: typed `ohos.window` plugin for window avoid-area queries.
- Main-thread sync `get-avoid-area` action returning the complete avoid area.
- Requires `window-stage` context; callable from the active N-API `Env` via `with_main_thread_bridge(...).call_sync`.
