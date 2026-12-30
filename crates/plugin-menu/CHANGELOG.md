# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.11](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-menu-v1.0.0-beta.10...openharmony-ability-plugin-menu-v1.0.0-beta.11) - 2026-12-29

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.10](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-menu-v1.0.0-beta.9...openharmony-ability-plugin-menu-v1.0.0-beta.10) - 2026-12-21

### Fixed
- OHOS bridge review follow-ups (window-creation terminal failure, terminate probes, client activity) ([#172](https://github.com/harmony-contrib/openharmony-ability/pull/172))

### Added
- `MenuClient::is_active` reports whether its Ability session is still live, so per-session re-initialization can rebuild the bridge client.

## [1.0.0-beta.9](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-menu-v1.0.0-beta.8...openharmony-ability-plugin-menu-v1.0.0-beta.9) - 2026-12-17

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.8](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-menu-v1.0.0-beta.7...openharmony-ability-plugin-menu-v1.0.0-beta.8) - 2026-12-16

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.7](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-menu-v1.0.0-beta.6...openharmony-ability-plugin-menu-v1.0.0-beta.7) - 2026-12-15

### Other
- [**breaking**] unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input ([#149](https://github.com/harmony-contrib/openharmony-ability/pull/149)) ([#150](https://github.com/harmony-contrib/openharmony-ability/pull/150))

### Changed

- **Breaking**: migrated `MenuSetMenubarRequest` (`ohos.menu.SetMenubarItemsRequest` / `set-menubar-items`)
  and `MenuPopupRequest` (`ohos.menu.PopupItemsRequest` / `popup-items`) to typed `Vec<MenuItemData>` N-API
  contracts; replaced `MenuClient::set_menu_json` with `MenuClient::set_menubar_items` and dropped
  `serde` / `serde_json` dependencies.

## [1.0.0-beta.6](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-menu-v1.0.0-beta.5...openharmony-ability-plugin-menu-v1.0.0-beta.6) - 2026-12-08

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.5](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-menu-v1.0.0-beta.4...openharmony-ability-plugin-menu-v1.0.0-beta.5) - 2026-11-02

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.4](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-menu-v1.0.0-beta.3...openharmony-ability-plugin-menu-v1.0.0-beta.4) - 2026-10-27

### Added
- *(menu)* support renderer-owned accelerator hints ([#95](https://github.com/harmony-contrib/openharmony-ability/pull/95)) ([#95](https://github.com/harmony-contrib/openharmony-ability/issues/95) [#95](https://github.com/harmony-contrib/openharmony-ability/issues/95) )

### Other
- release plz ci ([#112](https://github.com/harmony-contrib/openharmony-ability/pull/112))
- Fix desktop window, menu and input lifecycles ([#93](https://github.com/harmony-contrib/openharmony-ability/pull/93))

## [1.0.0-beta.3]

- Introduce the `ohos.menu` async facade for window menu bars, popup menus, visibility and
  predefined actions.
- Deliver menu-click and menu-open events through injected Rust senders; cache menu content
  and visibility only after successful bridge calls.
- Pair with dropdown state fixes, separator and shortcut-label rendering, and modifier-aware
  accelerator matching in the ArkTS implementation.
- Inherit version `1.0.0-beta.3`, Rust edition `2021`, and license `MIT OR Apache-2.0`
  from the Cargo workspace.
