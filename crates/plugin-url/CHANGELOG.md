# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.11](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-url-v1.0.0-beta.10...openharmony-ability-plugin-url-v1.0.0-beta.11) - 2026-12-29

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.10](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-url-v1.0.0-beta.9...openharmony-ability-plugin-url-v1.0.0-beta.10) - 2026-12-21

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.9](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-url-v1.0.0-beta.8...openharmony-ability-plugin-url-v1.0.0-beta.9) - 2026-12-17

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.8](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-url-v1.0.0-beta.7...openharmony-ability-plugin-url-v1.0.0-beta.8) - 2026-12-16

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.7](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-url-v1.0.0-beta.6...openharmony-ability-plugin-url-v1.0.0-beta.7) - 2026-12-15

### Other
- [**breaking**] unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input ([#149](https://github.com/harmony-contrib/openharmony-ability/pull/149)) ([#150](https://github.com/harmony-contrib/openharmony-ability/pull/150))

## [1.0.0-beta.6](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-url-v1.0.0-beta.5...openharmony-ability-plugin-url-v1.0.0-beta.6) - 2026-12-08

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.5](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-url-v1.0.0-beta.4...openharmony-ability-plugin-url-v1.0.0-beta.5) - 2026-11-02

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.4](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-url-v1.0.0-beta.3...openharmony-ability-plugin-url-v1.0.0-beta.4) - 2026-10-27

### Other
- release plz ci ([#112](https://github.com/harmony-contrib/openharmony-ability/pull/112))

## [1.0.0-beta.3]

- Add `check_url_scheme` to verify schemes declared for this Ability in the installed manifest;
  runtime registration of URL schemes is not supported by the platform.
- Add `open_file` for `file://` URIs and `reveal_in_dir` for absolute directory paths.
- Accept absolute non-hierarchical URLs such as `mailto:` while rejecting empty or incomplete URLs.
- Inherit version `1.0.0-beta.3`, Rust edition `2021`, and license `MIT OR Apache-2.0`
  from the Cargo workspace.
