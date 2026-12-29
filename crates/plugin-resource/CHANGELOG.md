# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.11](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-resource-v1.0.0-beta.10...openharmony-ability-plugin-resource-v1.0.0-beta.11) - 2026-12-29

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.10](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-resource-v1.0.0-beta.9...openharmony-ability-plugin-resource-v1.0.0-beta.10) - 2026-12-21

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.9](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-resource-v1.0.0-beta.8...openharmony-ability-plugin-resource-v1.0.0-beta.9) - 2026-12-17

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.8](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-resource-v1.0.0-beta.7...openharmony-ability-plugin-resource-v1.0.0-beta.8) - 2026-12-16

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.7](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-resource-v1.0.0-beta.6...openharmony-ability-plugin-resource-v1.0.0-beta.7) - 2026-12-15

### Other
- [**breaking**] unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input ([#149](https://github.com/harmony-contrib/openharmony-ability/pull/149)) ([#150](https://github.com/harmony-contrib/openharmony-ability/pull/150))

## [1.0.0-beta.6](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-resource-v1.0.0-beta.5...openharmony-ability-plugin-resource-v1.0.0-beta.6) - 2026-12-08

### Other
- update Cargo.toml dependencies

## [1.0.0-beta.5](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-resource-v1.0.0-beta.4...openharmony-ability-plugin-resource-v1.0.0-beta.5) - 2026-11-02

### Other
- *(ability)* query SDK version, device type, and SysCap via native C NDK ([#120](https://github.com/harmony-contrib/openharmony-ability/pull/120)) ([#120](https://github.com/harmony-contrib/openharmony-ability/issues/120) [#120](https://github.com/harmony-contrib/openharmony-ability/issues/120) )

## [1.0.0-beta.4](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-resource-v1.0.0-beta.3...openharmony-ability-plugin-resource-v1.0.0-beta.4) - 2026-10-27

### Other
- release plz ci ([#112](https://github.com/harmony-contrib/openharmony-ability/pull/112))
- Fix desktop window, menu and input lifecycles ([#93](https://github.com/harmony-contrib/openharmony-ability/pull/93))

## [1.0.0-beta.3]

- Align the existing inbound-only `ohos.resource` facade with the unified workspace release;
  no outbound actions or named N-API contract changes are introduced.
- Continue exposing the current plugin instance's native resource manager through
  `ResourceExt` and `ResourceManagerRef`.
- Inherit version `1.0.0-beta.3`, Rust edition `2021`, and license `MIT OR Apache-2.0`
  from the Cargo workspace.
