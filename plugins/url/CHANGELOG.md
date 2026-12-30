# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]


## [1.0.0-beta.13] - 2026-12-29

- Remove the pinned `"runtimeOS": "HarmonyOS"` entry from `build-profile.json5` so the HAR inherits
  the host application's `runtimeOS` (pure OpenHarmony or HarmonyOS).

## [1.0.0-beta.12] - 2026-12-21

- Align the package version to `1.0.0-beta.12` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.11] - 2026-12-17

- Align the package version to `1.0.0-beta.11` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.10] - 2026-12-16

- Align the package version to `1.0.0-beta.10` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.9] - 2026-12-15

- refactor!: unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input (#149) (#150)

## [1.0.0-beta.8] - 2026-12-02

- Align the package version to `1.0.0-beta.8` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.7] - 2026-11-23

- Align the package version to `1.0.0-beta.7` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.6] - 2026-11-15

- Align the package version to `1.0.0-beta.6` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.5] - 2026-11-02

- fix(release): keep ohpm lockfiles in sync with manifest versions (#116)

## [1.0.0-beta.3]

- Add `check-scheme` to inspect this Ability's installed manifest declarations; URL schemes
  remain installation-time configuration.
- Add `open-file` for file URIs and `reveal-in-dir` for absolute directories through system
  file-manager integration.
- Accept valid non-hierarchical URLs and preserve named request/response validation.
- Align the package version to `1.0.0-beta.3` and resolve internal HAR dependencies
  through `workspace:*`.

## [1.0.0-beta.1]

- **Breaking**: remove the numeric plugin version and module selection from the ArkTS contract;
  the host now matches this plugin by ID and validates its execution mode and required contexts
  against the Rust registry declaration.
- Plugin instances are session-scoped and cannot be reused across modules or Ability sessions.

## [1.0.0-beta.0]

- Initial release: typed `ohos.url` plugin for opening external URLs via `context.openLink`.
- Requires `ability` context; async action callable from any Rust thread.
