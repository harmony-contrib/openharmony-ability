# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.11](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-app-control-v1.0.0-beta.10...openharmony-ability-plugin-app-control-v1.0.0-beta.11) - 2026-12-29

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.10](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-app-control-v1.0.0-beta.9...openharmony-ability-plugin-app-control-v1.0.0-beta.10) - 2026-12-21

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.9](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-app-control-v1.0.0-beta.8...openharmony-ability-plugin-app-control-v1.0.0-beta.9) - 2026-12-17

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.8](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-app-control-v1.0.0-beta.7...openharmony-ability-plugin-app-control-v1.0.0-beta.8) - 2026-12-16

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.7](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-app-control-v1.0.0-beta.6...openharmony-ability-plugin-app-control-v1.0.0-beta.7) - 2026-12-15

### Added
- window and multi-display enhancements (converged #137, part 2/5 of #129) ([#145](https://github.com/harmony-contrib/openharmony-ability/pull/145))

### Fixed
- crash and stability fixes (part 1/5 of #129) ([#136](https://github.com/harmony-contrib/openharmony-ability/pull/136))

### Other
- [**breaking**] unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input ([#149](https://github.com/harmony-contrib/openharmony-ability/pull/149)) ([#150](https://github.com/harmony-contrib/openharmony-ability/pull/150))
- [**breaking**] remove plugin-process and plugin-global-shortcut; add worker-safe restart (part 5/5 of #129) ([#140](https://github.com/harmony-contrib/openharmony-ability/pull/140))

### Added

- `AppControlClient` / `AppControlExt::app_control()` with worker-safe `restart` and
  request-correlated `set_color_mode` methods; the `Env`-based methods are unchanged.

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
