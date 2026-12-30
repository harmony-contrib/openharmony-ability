# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.12](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-files-v1.0.0-beta.11...openharmony-ability-plugin-files-v1.0.0-beta.12) - 2026-12-29

### Other
- Decouple HMS providers via constructor injection ([#198](https://github.com/harmony-contrib/openharmony-ability/pull/198))

## [1.0.0-beta.11](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-files-v1.0.0-beta.10...openharmony-ability-plugin-files-v1.0.0-beta.11) - 2026-12-21

### Fixed
- OHOS bridge review follow-ups (window-creation terminal failure, terminate probes, client activity) ([#172](https://github.com/harmony-contrib/openharmony-ability/pull/172))

### Changed
- `reveal-in-dir` uses the implicit vendor-neutral `ohos.want.action.viewData` Want targeting `uri: "filemanager://openDirectory"` (`parameters.fileUri` virtual URI, `external_storage_uuid: "LOCAL"`, no bundle/ability/module pinning) instead of a PC/2in1-gated pinned handler; an unsupported or missing handler maps to an explicit unsupported error.

## [1.0.0-beta.10](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-files-v1.0.0-beta.9...openharmony-ability-plugin-files-v1.0.0-beta.10) - 2026-12-17

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.9](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-files-v1.0.0-beta.8...openharmony-ability-plugin-files-v1.0.0-beta.9) - 2026-12-16

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.8](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-files-v1.0.0-beta.7...openharmony-ability-plugin-files-v1.0.0-beta.8) - 2026-12-15

### Other
- [**breaking**] unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input ([#149](https://github.com/harmony-contrib/openharmony-ability/pull/149)) ([#150](https://github.com/harmony-contrib/openharmony-ability/pull/150))

## [1.0.0-beta.7](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-files-v1.0.0-beta.6...openharmony-ability-plugin-files-v1.0.0-beta.7) - 2026-12-08

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.6](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-files-v1.0.0-beta.5...openharmony-ability-plugin-files-v1.0.0-beta.6) - 2026-11-23

### Added
- extend WebView input, window geometry and notifications ([#128](https://github.com/harmony-contrib/openharmony-ability/pull/128))

## [1.0.0-beta.5](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-files-v1.0.0-beta.4...openharmony-ability-plugin-files-v1.0.0-beta.5) - 2026-11-02

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.4](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-files-v1.0.0-beta.3...openharmony-ability-plugin-files-v1.0.0-beta.4) - 2026-10-27

### Other
- release plz ci ([#112](https://github.com/harmony-contrib/openharmony-ability/pull/112))
- Fix desktop window, menu and input lifecycles ([#93](https://github.com/harmony-contrib/openharmony-ability/pull/93))

## [1.0.0-beta.3]

- Add `FileDialogOptions::suggested_name` for save dialogs, validated as non-empty and rejected
  for open-file/open-folder requests.
- Increase the file-dialog timeout to five minutes for interactive browsing and selection.
- Pair with picker fixes that allow capable tablets to select folders and include platform
  error details in failed dialog responses.
- Inherit version `1.0.0-beta.3`, Rust edition `2021`, and license `MIT OR Apache-2.0`
  from the Cargo workspace.
