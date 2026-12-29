# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.11](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-statusbar-v1.0.0-beta.10...openharmony-ability-plugin-statusbar-v1.0.0-beta.11) - 2026-12-29

### Other
- Decouple HMS providers via constructor injection ([#198](https://github.com/harmony-contrib/openharmony-ability/pull/198))

## [1.0.0-beta.10](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-statusbar-v1.0.0-beta.9...openharmony-ability-plugin-statusbar-v1.0.0-beta.10) - 2026-12-21

### Fixed
- OHOS bridge review follow-ups (window-creation terminal failure, terminate probes, client activity) ([#172](https://github.com/harmony-contrib/openharmony-ability/pull/172))

### Added
- `StatusBarClient::is_active` reports whether its Ability session is still live, so per-session re-initialization can rebuild the bridge client.

## [1.0.0-beta.9](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-statusbar-v1.0.0-beta.8...openharmony-ability-plugin-statusbar-v1.0.0-beta.9) - 2026-12-17

### Other
- updated the following local packages: openharmony-ability, openharmony-ability-plugin-menu

## [1.0.0-beta.8](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-statusbar-v1.0.0-beta.7...openharmony-ability-plugin-statusbar-v1.0.0-beta.8) - 2026-12-16

### Other
- updated the following local packages: openharmony-ability, openharmony-ability-plugin-menu

## [1.0.0-beta.7](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-statusbar-v1.0.0-beta.6...openharmony-ability-plugin-statusbar-v1.0.0-beta.7) - 2026-12-15

### Fixed
- crash and stability fixes (part 1/5 of #129) ([#136](https://github.com/harmony-contrib/openharmony-ability/pull/136))

### Other
- [**breaking**] unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input ([#149](https://github.com/harmony-contrib/openharmony-ability/pull/149)) ([#150](https://github.com/harmony-contrib/openharmony-ability/pull/150))

### Changed

- **Breaking**: migrated `StatusBarAddRequest` (`ohos.statusbar.AddItemsRequest` / `add-items`) and
  `StatusBarUpdateMenuRequest` (`ohos.statusbar.UpdateMenuItemsRequest` / `update-menu-items`) from
  `menu_json` strings to typed Named N-API `menu_groups` arrays (`StatusBarMenuItemWire`,
  `StatusBarSubMenuItemWire`, `StatusBarMenuItemOptionsWire`, `StatusBarMenuAction`), and removed
  `serde` / `serde_json` dependencies.

### Fixed

- `add-items` / `remove` fail fast below API 14 instead of hanging the
  bridge call: the awaited `AsyncCallback` overload of these APIs never
  settles on older systems.

## [1.0.0-beta.6](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-statusbar-v1.0.0-beta.5...openharmony-ability-plugin-statusbar-v1.0.0-beta.6) - 2026-12-08

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.5](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-statusbar-v1.0.0-beta.4...openharmony-ability-plugin-statusbar-v1.0.0-beta.5) - 2026-11-02

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.4](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-statusbar-v1.0.0-beta.3...openharmony-ability-plugin-statusbar-v1.0.0-beta.4) - 2026-10-27

### Other
- release plz ci ([#112](https://github.com/harmony-contrib/openharmony-ability/pull/112))

## [1.0.0-beta.3]

- Introduce the `ohos.statusbar` facade for adding/removing status-bar items and updating icons,
  menus and tooltips, plus predefined menu actions.
- Deliver icon/menu clicks through injected Rust event senders.
- Depend on the menu crate for shared menu behavior, mirroring the ArkTS plugin dependency.
- Inherit version `1.0.0-beta.3`, Rust edition `2021`, and license `MIT OR Apache-2.0`
  from the Cargo workspace.
