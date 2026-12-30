# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]


## [1.0.0-beta.13] - 2026-12-29

- **Breaking (HMS split)**: Remove `@kit.DeskTopExtensionKit` imports from `StatusbarPlugin` and
  `StatusBarUtils`, define and export pure-OpenHarmony tray types (`StatusBarIcon`,
  `StatusBarQuickOperation`, `StatusBarMenuAction`, `StatusBarMenuItemOptions`,
  `StatusBarSubMenuItem`, `StatusBarMenuItem`, `StatusBarGroupMenu`, `StatusBarItem`,
  `StatusbarClickEvent`, `StatusbarPlatformProvider`, `StatusbarPluginOptions`,
  `UnsupportedStatusbarPlatformProvider`), and accept a provider via
  `new StatusbarPlugin(optionsOrProvider?)`. Inject `HmsStatusbarProvider` from
  `@ohos-rs/ability-plugin-statusbar-hms` on HarmonyOS; `execute-predefined` continues to work
  without HMS.

## [1.0.0-beta.12] - 2026-12-21

- feat(ability): expose PointerInputData::is_mouse_pointer and clean up ArkTS checker warnings (#165)

## [1.0.0-beta.11] - 2026-12-17

- feat(ability,window,webview,menu,clipboard): end-state port of #158 onto post-#150 architecture (#160)

## [1.0.0-beta.10] - 2026-12-16

- Align the package version to `1.0.0-beta.10` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.9] - 2026-12-15

- **Breaking**: removed legacy JSON actions (`add`, `update-menu`) and `JSON.parse(menuJson)`; only
  typed `add-items` (`ohos.statusbar.AddItemsRequest`) and `update-menu-items`
  (`ohos.statusbar.UpdateMenuItemsRequest`) are supported.
- Fail fast below API 14 in `add-items` / `remove`: the awaited
  `AsyncCallback` overload never settles on older systems and would hang the
  bridge call.

## [1.0.0-beta.8] - 2026-12-02

- Align the package version to `1.0.0-beta.8` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.7] - 2026-11-23

- feat: extend WebView input, window geometry and notifications (#128)

## [1.0.0-beta.6] - 2026-11-15

- feat(plugins): add typed menu, statusbar, webview history, and default motion routes (#124)

## [1.0.0-beta.5] - 2026-11-02

- fix(release): keep ohpm lockfiles in sync with manifest versions (#116)

## [1.0.0-beta.3]

- Introduce the `ohos.statusbar` async plugin for status-bar items, icons, tooltips, menus and
  predefined actions, with named icon/menu-click callbacks.
- Reuse the menu HAR for menu behavior, matching the Rust crate dependency direction.
- Release platform status-bar resources during plugin disposal.
- Align the package version to `1.0.0-beta.3` and resolve internal HAR dependencies
  through `workspace:*`.
