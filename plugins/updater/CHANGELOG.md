# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]


## [1.0.0-beta.13] - 2026-12-29

- **Breaking (HMS split)**: Remove `@kit.AppGalleryKit` from this base HAR so it compiles cleanly
  on pure OpenHarmony targets. Export `UpdateCheckResult`, `UpdaterPlatformProvider`,
  `UpdaterPluginOptions`, and `UnsupportedUpdaterPlatformProvider`, and accept a provider via
  `new UpdaterPlugin(optionsOrProvider?)`. Inject `HmsUpdaterProvider` from
  `@ohos-rs/ability-plugin-updater-hms` on HarmonyOS to retain AppGallery updates.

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

- Introduce the `ohos.updater` async plugin backed by Huawei AppGallery Update Kit.
- Return update-check metadata without opening a dialog; launch the platform-managed download
  and installation flow only for the explicit `download-and-install` action.
- Align the package version to `1.0.0-beta.3` and resolve internal HAR dependencies
  through `workspace:*`.
