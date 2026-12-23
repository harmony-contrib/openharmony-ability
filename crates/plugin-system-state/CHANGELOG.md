# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.13](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-system-state-v1.0.0-beta.12...openharmony-ability-plugin-system-state-v1.0.0-beta.13) - 2026-12-23

### Other
- Add battery level and charging status query ([#182](https://github.com/harmony-contrib/openharmony-ability/pull/182))

## [1.0.0-beta.12](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-system-state-v1.0.0-beta.11...openharmony-ability-plugin-system-state-v1.0.0-beta.12) - 2026-12-21

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.11](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-system-state-v1.0.0-beta.10...openharmony-ability-plugin-system-state-v1.0.0-beta.11) - 2026-12-17

### Added
- *(ability,window,webview,menu,clipboard)* end-state port of #158 onto post-#150 architecture ([#160](https://github.com/harmony-contrib/openharmony-ability/pull/160)) ([#158](https://github.com/harmony-contrib/openharmony-ability/issues/158) [#150](https://github.com/harmony-contrib/openharmony-ability/issues/150) [#160](https://github.com/harmony-contrib/openharmony-ability/issues/160) [#158](https://github.com/harmony-contrib/openharmony-ability/issues/158) [#150](https://github.com/harmony-contrib/openharmony-ability/issues/150) [#160](https://github.com/harmony-contrib/openharmony-ability/issues/160) )

## [1.0.0-beta.10](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-system-state-v1.0.0-beta.9...openharmony-ability-plugin-system-state-v1.0.0-beta.10) - 2026-12-16

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.9](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-system-state-v1.0.0-beta.8...openharmony-ability-plugin-system-state-v1.0.0-beta.9) - 2026-12-15

### Other
- [**breaking**] unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input ([#149](https://github.com/harmony-contrib/openharmony-ability/pull/149)) ([#150](https://github.com/harmony-contrib/openharmony-ability/pull/150))

## [1.0.0-beta.8](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-system-state-v1.0.0-beta.7...openharmony-ability-plugin-system-state-v1.0.0-beta.8) - 2026-12-08

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.7](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-system-state-v1.0.0-beta.6...openharmony-ability-plugin-system-state-v1.0.0-beta.7) - 2026-11-23

### Added
- extend WebView input, window geometry and notifications ([#128](https://github.com/harmony-contrib/openharmony-ability/pull/128))

## [1.0.0-beta.6](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-system-state-v1.0.0-beta.5...openharmony-ability-plugin-system-state-v1.0.0-beta.6) - 2026-11-15

### Added
- add PAC, badges, notification avatars and default cookie actions

### Other
- Add idle sleep leases with forced sleep and disposal cleanup

## [1.0.0-beta.5](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-system-state-v1.0.0-beta.4...openharmony-ability-plugin-system-state-v1.0.0-beta.5) - 2026-11-02

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.4](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-system-state-v1.0.0-beta.3...openharmony-ability-plugin-system-state-v1.0.0-beta.4) - 2026-10-27

### Other
- release plz ci ([#112](https://github.com/harmony-contrib/openharmony-ability/pull/112))
- Fix desktop window, menu and input lifecycles ([#93](https://github.com/harmony-contrib/openharmony-ability/pull/93))

## [1.0.0-beta.3]

- Introduce the `ohos.system-state` async facade for thermal level, bundle code directory,
  available display area and display snapshots.
- Deliver thermal, sleep/wake, available-area and display-change notifications through named
  N-API events and an injected Rust sender.
- Use the hyphenated `ohos.system-state` namespace consistently for the plugin ID and type names.
- Inherit version `1.0.0-beta.3`, Rust edition `2021`, and license `MIT OR Apache-2.0`
  from the Cargo workspace.
