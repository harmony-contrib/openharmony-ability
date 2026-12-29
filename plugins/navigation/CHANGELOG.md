# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]






## [1.0.0-beta.13] - 2026-12-29

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.12] - 2026-12-21

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.11] - 2026-12-17

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.10] - 2026-12-16

- refactor: remove dead code, unused files, and duplicate window state (#157)

## [1.0.0-beta.9] - 2026-12-15

- refactor!: unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input (#149) (#150)
- fix(ability,window): unify SSD and CSD client-rect geometry across window hosts (#148)

## [1.0.0-beta.7] - 2026-12-02

- Introduce the `ohos.navigation` async plugin (`NavigationPlugin`) for native HarmonyOS mobile top navigation bars (back button, title, trailing action items) and bottom tab bars (PNG pixel-map icons, badges, active state).
- Mount top and bottom bars through the core `NavigationSlot` registry (`NavigationTopBarComponent` and `NavigationBottomTabBarComponent`) with overlap-aware safe-area insets and system back-press routing.
- Emit synchronous inbound navigation events (`tab-selected`, `window-popped`, `stack-popped`, `bar-item-clicked`) over named N-API contracts.
- Align the package version to `1.0.0-beta.7` and resolve internal HAR dependencies through `workspace:*`.
