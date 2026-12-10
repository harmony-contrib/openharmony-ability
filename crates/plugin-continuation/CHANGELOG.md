# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- `ContinuationClient` now holds an `OpenHarmonyApp` handle instead of being
  zero-sized: restore state lives in the app instance's session state
  (`OpenHarmonyAppInner`, same as the deep-link cold-start path), so two app
  handles no longer share one process-level slot. The public method signatures
  are unchanged; construct the client through `OpenHarmonyApp::continuation()`
  (`ContinuationExt`) rather than as a unit struct.

## [1.0.0-beta.6](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-continuation-v1.0.0-beta.5...openharmony-ability-plugin-continuation-v1.0.0-beta.6) - 2026-12-08

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.5](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-continuation-v1.0.0-beta.4...openharmony-ability-plugin-continuation-v1.0.0-beta.5) - 2026-11-02

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.4](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-continuation-v1.0.0-beta.3...openharmony-ability-plugin-continuation-v1.0.0-beta.4) - 2026-10-27

### Other
- release plz ci ([#112](https://github.com/harmony-contrib/openharmony-ability/pull/112))

## [1.0.0-beta.3]

- Introduce `ContinuationExt` and a synchronous client for checking continuation launches and
  consuming restore data from the app session, including cold-start setup.
- Add `set_continuation_data` to pre-register the source snapshot read by `onContinue`;
  reading the snapshot does not consume it, allowing platform retries.
- This is a Rust-only facade over core lifecycle state and exports, with no separate ArkTS
  plugin registration or action for starting a migration.
- Inherit version `1.0.0-beta.3`, Rust edition `2021`, and license `MIT OR Apache-2.0`
  from the Cargo workspace.
