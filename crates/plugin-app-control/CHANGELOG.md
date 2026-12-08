# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `AppControlClient` / `AppControlExt::app_control()` with a worker-safe `restart` method that
  replaces the removed `ohos.process` async facade; the `Env`-based methods are unchanged.
- `start_ui_ability` async facade and the matching `start-ui-ability` action: spawn a
  UIAbility instance for a host-pre-allocated window id, with named
  `StartUiAbilityRequest`/`StartUiAbilityResponse` values, string-encoded
  `openharmony.ability.*` want parameters and optional creation geometry forwarded through
  `StartOptions`. The result is observed through the `register_ui_ability_stage` handshake.
- Main-thread reverse events `ui-ability-start-failed` and `set-color-mode-completed` (named
  `BridgeMainThreadEvent` payloads): deferred `startAbility` failures restore displaced label
  bindings and roll back the pending handshake entry, and deferred `setColorMode` reports its
  outcome out of band.

### Changed

- **Breaking (behavioral):** `terminate` no longer calls the synchronous
  `process.ProcessManager.exit(code)`, which appspawn treated as SIGABRT /
  cppcrash. The action now returns `accepted` first and then requests
  `terminateSelf()` on the next turn; the `code` is only logged and is no
  longer delivered to the system. The action name and named N-API types are
  unchanged.
- `restart` rejects with a clear error below API 12 (where
  `applicationContext.restartApp` does not exist), on both the Rust and the
  ArkTS side.

## [1.0.0-beta.6](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-app-control-v1.0.0-beta.5...openharmony-ability-plugin-app-control-v1.0.0-beta.6) - 2026-12-08

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.5](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-app-control-v1.0.0-beta.4...openharmony-ability-plugin-app-control-v1.0.0-beta.5) - 2026-11-02

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.4](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-app-control-v1.0.0-beta.3...openharmony-ability-plugin-app-control-v1.0.0-beta.4) - 2026-10-27

### Other
- release plz ci ([#112](https://github.com/harmony-contrib/openharmony-ability/pull/112))
- Fix desktop window, menu and input lifecycles ([#93](https://github.com/harmony-contrib/openharmony-ability/pull/93))

## [1.0.0-beta.3]

- Add synchronous `hide_ability` and `show_ability` operations alongside `terminate`.
- Add `ColorModeExt::set_color_mode` with dark, light and follow-system values through named
  N-API requests; operations require an active main-thread N-API callback.
- Inherit version `1.0.0-beta.3`, Rust edition `2021`, and license `MIT OR Apache-2.0`
  from the Cargo workspace.
