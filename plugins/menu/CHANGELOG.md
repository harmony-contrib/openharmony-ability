# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

- On `ui-context-destroy` / `window-stage-destroy`, release only the main stage's menu binding instead of disposing every window binding, so independent UIAbility windows keep their menu bars across a main-Ability handoff; on `ui-context-ready`, bind the promoted primary window with its real window id and compare the window id when reusing an existing binding.



## [1.0.0-beta.11] - 2026-12-17

- feat(ability,window,webview,menu,clipboard): end-state port of #158 onto post-#150 architecture (#160)

## [1.0.0-beta.10] - 2026-12-16

- Align the package version to `1.0.0-beta.10` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.9] - 2026-12-15

- **Breaking**: removed legacy JSON menu actions (`set-menubar`, `popup`) and `JSON.parse` paths in
  `MenuBarComponent`; only typed `set-menubar-items` and `popup-items` are supported.

## [1.0.0-beta.8] - 2026-12-02

- Align the package version to `1.0.0-beta.8` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.7] - 2026-11-23

- feat: extend WebView input, window geometry and notifications (#128)

## [1.0.0-beta.6] - 2026-11-15

- feat: add PAC, badges, notification avatars and default cookie actions
- feat(plugins): add typed menu, statusbar, webview history, and default motion routes (#124)

## [1.0.0-beta.5] - 2026-11-02

- fix(release): keep ohpm lockfiles in sync with manifest versions (#116)

## [1.0.0-beta.4] - 2026-10-27

- fix(ability,menu,webview,window): align UI components with HarmonyOS system design tokens (#109)
- feat(menu): support renderer-owned accelerator hints (#95)
- Fix desktop window, menu and input lifecycles (#93)
- fix(menu): toggle dropdowns and switch open menus on hover (#92)

## [1.0.0-beta.3]

- Introduce the `ohos.menu` async plugin for window menu bars, popup menus, visibility and
  predefined actions, with menu-click and menu-open callbacks.
- Preserve dropdown state across menu updates and refresh menu content when opening it.
- Render separators and accelerator labels, and match shortcuts with the correct modifier state.
- Mount menu bars through the core host's menu slot without making the core depend on this HAR.
- Align the package version to `1.0.0-beta.3` and resolve internal HAR dependencies
  through `workspace:*`.
