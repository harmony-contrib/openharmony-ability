# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]


## [1.0.0-beta.13] - 2026-12-29

- Export `AutostartPluginOptions` (`{ settingsWant?: Want }`) and allow configuring the startup
  settings page `Want` via `new AutostartPlugin(options?)`, defaulting to the existing PC settings
  `Want`.

## [1.0.0-beta.12] - 2026-12-21

- Align the package version to `1.0.0-beta.12` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.11] - 2026-12-17

- Align the package version to `1.0.0-beta.11` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.10] - 2026-12-16

- Align the package version to `1.0.0-beta.10` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.9] - 2026-12-15

- Refuse `enable`/`disable` on devices other than 2-in-1 / PC: the
  startup-management settings page only exists there, and opening it on a
  phone backgrounds the app, after which the resource scheduler freezes the
  process.

## [1.0.0-beta.8] - 2026-12-02

- Align the package version to `1.0.0-beta.8` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.7] - 2026-11-23

- Align the package version to `1.0.0-beta.7` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.6] - 2026-11-15

- Align the package version to `1.0.0-beta.6` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.5] - 2026-11-02

- fix(release): keep ohpm lockfiles in sync with manifest versions (#116)

## [1.0.0-beta.3]

- Introduce the `ohos.autostart` async plugin for navigating to startup-management settings
  and querying this app's status.
- Both enable/disable requests open system settings for user choice; status queries are
  guarded for API 21 and return `false` on older systems.
- Align the package version to `1.0.0-beta.3` and resolve internal HAR dependencies
  through `workspace:*`.
