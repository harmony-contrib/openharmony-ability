# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.10](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-screenshot-v1.0.0-beta.9...openharmony-ability-plugin-screenshot-v1.0.0-beta.10) - 2026-12-11

### Other
- updated the following local packages: openharmony-ability, openharmony-ability-plugin-webview

## [1.0.0-beta.9](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-screenshot-v1.0.0-beta.8...openharmony-ability-plugin-screenshot-v1.0.0-beta.9) - 2026-12-08

### Other
- updated the following local packages: openharmony-ability, openharmony-ability-plugin-webview

## [1.0.0-beta.8](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-screenshot-v1.0.0-beta.7...openharmony-ability-plugin-screenshot-v1.0.0-beta.8) - 2026-12-02

### Other
- updated the following local packages: openharmony-ability-plugin-webview

## [1.0.0-beta.7](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-screenshot-v1.0.0-beta.6...openharmony-ability-plugin-screenshot-v1.0.0-beta.7) - 2026-11-23

### Other
- updated the following local packages: openharmony-ability-plugin-webview

## [1.0.0-beta.6](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-screenshot-v1.0.0-beta.5...openharmony-ability-plugin-screenshot-v1.0.0-beta.6) - 2026-11-15

### Other
- updated the following local packages: openharmony-ability-plugin-webview

## [1.0.0-beta.5](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-screenshot-v1.0.0-beta.4...openharmony-ability-plugin-screenshot-v1.0.0-beta.5) - 2026-11-02

### Other
- updated the following local packages: openharmony-ability, openharmony-ability-plugin-webview

## [1.0.0-beta.4](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-screenshot-v1.0.0-beta.3...openharmony-ability-plugin-screenshot-v1.0.0-beta.4) - 2026-10-27

### Other
- release plz ci ([#112](https://github.com/harmony-contrib/openharmony-ability/pull/112))

## [1.0.0-beta.3]

- Introduce `ScreenshotExt` and a worker-safe client for capturing a WebView viewport as a
  base64 PNG and reading a pixel as RGBA.
- Expose image dimensions and typed unknown-WebView, unavailable-snapshot and internal errors.
- Delegate to `ohos.webview` named actions; this Rust-only facade requires the WebView plugin
  and has no separate ArkTS factory.
- Inherit version `1.0.0-beta.3`, Rust edition `2021`, and license `MIT OR Apache-2.0`
  from the Cargo workspace.
