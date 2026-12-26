# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

- Rebind the status bar item to the promoted primary context on `ui-context-ready` after a handoff, and re-check disposed/ownership state after the asynchronous `addToStatusBar` before claiming ownership.
- Keep the cached `add-items` options in sync after `update-icon`, `update-menu-items`, and `update-tips` so a later `ui-context-ready` rebind re-registers the current icon/menu/tips instead of released PixelMaps or stale values.
- Tray icon click: if restoring the promoted primary window fails, fall back to `startAbility` on the main Ability.
- `add-items` and `update-icon` accept a single icon variant: when only the white or only the black
  icon is provided, the other variant is filled with the same pixels. At least one variant is
  required.
- On API 26+, `add-items` queries `isStatusBarCapabilitySupported` before allocating icons or
  registering handlers; an unsupported device state or a failed query rejects the call.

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
