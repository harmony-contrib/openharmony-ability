# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

- **Breaking (behavioral):** `terminate` returns `accepted` first and then
  requests `terminateSelf()`; the requested exit code is only logged. The
  previous synchronous `ProcessManager.exit(code)` made appspawn treat the
  call as SIGABRT / cppcrash. `restart` now fails fast below API 12.
- Add the `start-ui-ability` action: validate a host-pre-allocated window id, label, URL,
  transparency and optional creation geometry, then run `startAbility` on a deferred tick with
  all-string `openharmony.ability.*` want parameters. `accepted` means dispatched, not created.
- Report deferred `startAbility` failures through the `ui-ability-start-failed` reverse event so
  the pending-window and label registries roll back, and deferred `set-color-mode` completion
  through `set-color-mode-completed`.






## [1.0.0-beta.8] - 2026-12-02

- Align the package version to `1.0.0-beta.8` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.7] - 2026-11-23

- Align the package version to `1.0.0-beta.7` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.6] - 2026-11-15

- Align the package version to `1.0.0-beta.6` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.5] - 2026-11-02

- fix(release): keep ohpm lockfiles in sync with manifest versions (#116)

## [1.0.0-beta.4] - 2026-10-27

- Fix desktop window, menu and input lifecycles (#93)

## [1.0.0-beta.3]

- Add main-thread sync `hide-ability`, `show-ability` and `set-color-mode` actions with named
  request/response types.
- Defer the platform color-mode change until after the sync callback returns to avoid
  reentrant configuration-update deadlocks; support dark, light and follow-system modes.
- Align the package version to `1.0.0-beta.3` and resolve internal HAR dependencies
  through `workspace:*`.

## [1.0.0-beta.1]

- **Breaking**: remove the numeric plugin version and module selection from the ArkTS contract;
  the host now matches this plugin by ID and validates its execution mode and required contexts
  against the Rust registry declaration.
- Plugin instances are session-scoped and cannot be reused across modules or Ability sessions.

## [1.0.0-beta.0]

- Initial release: typed `ohos.app-control` plugin with a main-thread sync `terminate` action.
- Requires `ability` context; callable from the active N-API `Env` via `with_main_thread_bridge(...).call_sync`.
