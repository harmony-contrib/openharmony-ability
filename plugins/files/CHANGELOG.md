# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]


## [1.0.0-beta.13] - 2026-12-29

- **Breaking (HMS split)**: Remove `@kit.FileManagerServiceKit` import and `"runtimeOS": "HarmonyOS"`
  pin so this HAR compiles cleanly on pure OpenHarmony targets (`file-dialog`, `open-file`, and
  `reveal-in-dir` work out of the box). Export `FileIconSource`, `FilesPlatformProvider`,
  `FilesPluginOptions`, and `UnsupportedFilesPlatformProvider`, and accept provider/options via
  `new FilesPlugin(optionsOrAutoCreate?, provider?)`. Inject `HmsFilesProvider` from
  `@ohos-rs/ability-plugin-files-hms` on HarmonyOS to enable `trash-item` and `get-file-icon`.
- Support raw `Uint8Array` icon sources in `get-file-icon` alongside `Resource` and base64/data-URL
  strings.

## [1.0.0-beta.12] - 2026-12-21

- `reveal-in-dir` uses the implicit vendor-neutral `ohos.want.action.viewData` Want targeting `uri: "filemanager://openDirectory"` (`parameters.fileUri` virtual URI, `external_storage_uuid: "LOCAL"`, no bundle/ability/module pinning), without the PC/2in1 device gate; no matching handler or unsupported capability maps to an explicit unsupported error.

## [1.0.0-beta.11] - 2026-12-17

- Align the package version to `1.0.0-beta.11` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.10] - 2026-12-16

- Align the package version to `1.0.0-beta.10` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.9] - 2026-12-15

- refactor!: unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input (#149) (#150)

## [1.0.0-beta.8] - 2026-12-02

- Align the package version to `1.0.0-beta.8` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.7] - 2026-11-23

- feat: extend WebView input, window geometry and notifications (#128)

## [1.0.0-beta.6] - 2026-11-15

- fix(files): support atomic saves and guard picker capabilities (#123)

## [1.0.0-beta.5] - 2026-11-02

- fix(release): keep ohpm lockfiles in sync with manifest versions (#116)

## [1.0.0-beta.4] - 2026-10-27

- Fix desktop window, menu and input lifecycles (#93)

## [1.0.0-beta.3]

- Add optional `suggestedName` to save-dialog requests and map it to the platform's suggested
  file names; reject it on other dialog types or when empty.
- Let the platform picker determine folder support instead of rejecting non-2-in-1 devices;
  retain the guarded API 14 selected-filter query.
- Check session activity before and after the picker and include device, API and platform
  error details in dialog failures.
- Align the package version to `1.0.0-beta.3` and resolve internal HAR dependencies
  through `workspace:*`.

## [1.0.0-beta.1]

- **Breaking**: remove the numeric plugin version and module selection from the ArkTS contract;
  the host now matches this plugin by ID and validates its execution mode and required contexts
  against the Rust registry declaration.
- Keep API 12 build compatibility while using `getSelectedIndex` only after the existing API 14
  runtime capability check.

## [1.0.0-beta.0]

- Initial release: typed `ohos.files` plugin for file dialogs (open / save / folder).
- Structured `DialogOptions` transport; filter strings are converted only inside the plugin.
- Requires `ability` context; async actions.
