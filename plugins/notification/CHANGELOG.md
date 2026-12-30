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

- feat(ability,window,webview,menu,clipboard): end-state port of #158 onto post-#150 architecture (#160)

## [1.0.0-beta.10] - 2026-12-16

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.9] - 2026-12-15

- refactor!: unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input (#149) (#150)

## [1.0.0-beta.8] - 2026-12-02

- Align the package version to `1.0.0-beta.8` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.7] - 2026-11-23

- feat: extend WebView input, window geometry and notifications (#128)

## [1.0.0-beta.6] - 2026-11-15

- feat: add PAC, badges, notification avatars and default cookie actions
- Add typed viewport, cookie, notification and prompt choice capabilities

## [1.0.0-beta.5] - 2026-11-02

- fix(release): keep ohpm lockfiles in sync with manifest versions (#116)

## [1.0.0-beta.3]

- Introduce the `ohos.notification` async plugin for publishing and cancelling system notifications.
- **Configuration**: require a per-instance application `scheme`; notification-body taps and
  action buttons deliver a response URI to the target Ability's `onNewWant`.
- Allow up to three actions and validate the whole action list before authorization or
  WantAgent creation; keep platform resources and notification work on the ArkTS side.
- Align the package version to `1.0.0-beta.3` and resolve internal HAR dependencies
  through `workspace:*`.
