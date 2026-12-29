# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.11](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-autostart-v1.0.0-beta.10...openharmony-ability-plugin-autostart-v1.0.0-beta.11) - 2026-12-29

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.10](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-autostart-v1.0.0-beta.9...openharmony-ability-plugin-autostart-v1.0.0-beta.10) - 2026-12-21

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.9](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-autostart-v1.0.0-beta.8...openharmony-ability-plugin-autostart-v1.0.0-beta.9) - 2026-12-17

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.8](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-autostart-v1.0.0-beta.7...openharmony-ability-plugin-autostart-v1.0.0-beta.8) - 2026-12-16

### Other
- remove dead code, unused files, and duplicate window state ([#157](https://github.com/harmony-contrib/openharmony-ability/pull/157))

## [1.0.0-beta.7](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-autostart-v1.0.0-beta.6...openharmony-ability-plugin-autostart-v1.0.0-beta.7) - 2026-12-15

### Fixed
- crash and stability fixes (part 1/5 of #129) ([#136](https://github.com/harmony-contrib/openharmony-ability/pull/136))

### Fixed

- `enable`/`disable` are refused on devices other than 2-in-1 / PC: the
  startup-management settings page only exists there, and opening it on a
  phone backgrounds the app, after which the resource scheduler freezes the
  process.

## [1.0.0-beta.6](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-autostart-v1.0.0-beta.5...openharmony-ability-plugin-autostart-v1.0.0-beta.6) - 2026-12-08

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.5](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-autostart-v1.0.0-beta.4...openharmony-ability-plugin-autostart-v1.0.0-beta.5) - 2026-11-02

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.4](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-autostart-v1.0.0-beta.3...openharmony-ability-plugin-autostart-v1.0.0-beta.4) - 2026-10-27

### Other
- release plz ci ([#112](https://github.com/harmony-contrib/openharmony-ability/pull/112))

## [1.0.0-beta.3]

- Introduce the `ohos.autostart` facade for opening the platform startup-management page and
  querying the app's startup status.
- `enable` and `disable` open settings for the user to choose; they do not silently change the
  system setting. Status queries return `false` below API 21.
- Inherit version `1.0.0-beta.3`, Rust edition `2021`, and license `MIT OR Apache-2.0`
  from the Cargo workspace.
