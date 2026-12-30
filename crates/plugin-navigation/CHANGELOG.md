# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.13](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-navigation-v1.0.0-beta.12...openharmony-ability-plugin-navigation-v1.0.0-beta.13) - 2026-12-29

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.12](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-navigation-v1.0.0-beta.11...openharmony-ability-plugin-navigation-v1.0.0-beta.12) - 2026-12-21

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.11](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-navigation-v1.0.0-beta.10...openharmony-ability-plugin-navigation-v1.0.0-beta.11) - 2026-12-17

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.10](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-navigation-v1.0.0-beta.9...openharmony-ability-plugin-navigation-v1.0.0-beta.10) - 2026-12-16

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.9](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-navigation-v1.0.0-beta.8...openharmony-ability-plugin-navigation-v1.0.0-beta.9) - 2026-12-15

### Other
- [**breaking**] unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input ([#149](https://github.com/harmony-contrib/openharmony-ability/pull/149)) ([#150](https://github.com/harmony-contrib/openharmony-ability/pull/150))

## [1.0.0-beta.8](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-navigation-v1.0.0-beta.7...openharmony-ability-plugin-navigation-v1.0.0-beta.8) - 2026-12-08

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.7] - 2026-12-02

- Introduce the `ohos.navigation` async facade (`NavigationBridgePlugin`, `NavigationClient`, `NavigationEvent`, `navigation_event_receiver`) for native HarmonyOS mobile navigation chrome (bottom tab bar, top navigation bar, router stacks, pushed windows, and bar items).
- Communicate strictly through named N-API request/response and inbound main-thread event contracts (`ohos.navigation.*`), validating tab counts and non-negative indices on the Rust side.
- Inherit Rust edition `2021`, license `MIT OR Apache-2.0`, and repository metadata from the Cargo workspace.
