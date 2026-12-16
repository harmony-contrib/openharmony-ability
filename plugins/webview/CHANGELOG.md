# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- On API 22+, when the host explicitly enables zoom hotkeys
  (`zoom_hotkeys: true`), the engine's own keyboard combo zoom is pinned off
  (`zoomControlAccess(false)`) so the page's zoom polyfill is the only
  executor for `Ctrl+=/-/0`; gesture and programmatic zoom stay enabled.
  Hosts that leave the flag unset or `false` keep the base engine path.
  On APIs below 22 the attribute does not exist, so even with an explicit
  `true` the engine combo zoom stays enabled and may stack on top of the
  polyfill's targets (known limitation).

## [1.0.0-beta.11] - 2026-12-16

- refactor: remove dead code, unused files, and duplicate window state (#157)

## [1.0.0-beta.10] - 2026-12-15

- Download start/end payloads may omit `tempPath` (the bridge encodes an absent
  `Option<String>` as no property); the download decision accepts the omitted
  form and fails closed.
- Removing a WebView while its window lives drops or re-points the
  window-attached controller instead of leaving a stale registration.
- feat: export `WebviewSyncPlugin` (`ohos.webview-sync`, sync-main-thread `get-url`) backed by a per-session live-controller index
- feat: hand cookie reads, writes and clearing to the Rust facade's native ArkWeb `CookieManager`
  (incognito mode recorded when the controller attaches); ArkTS keeps only the API 23+ `cookies-details` / `default-cookies` queries and `get-url`
- fix: `clearAllBrowsingData` clears cookies natively first and propagates every failure, without
  the availability probe or swallowed errors
- **Breaking:** remove the `cookies-with-url`, `set-cookie`, `default-set-cookie`, `clear-cookies`
  and `default-clear-cookies` actions; the Rust facade serves cookie reads, writes and clears
  natively. Hosts that talk to these actions directly must drop them.
- feat: forward scale/fullscreen events, apply set_bounds width/height with the
  `i32::MIN` "keep current" sentinel, prefer an explicit background color, and
  fan out blur callbacks per window with per-window web focus tracking
- fix: bound print waits and make print task cleanup owner-checked; keep
  `fullScreenExitHandler` out of per-webview state (logged only)
- refactor: HTTPS interception is resolved entirely in Rust through
  `Web::custom_protocol("https", ...)`; the ArkTS `WebResourceResponse` bridge
  types and their N-API handler are removed, and runtime viewport changes now
  refresh the wrapper's geometry and hit region through the attribute modifier

## [1.0.0-beta.8] - 2026-12-02

- feat: add underlay hit-test hole-punching and mobile ohos.navigation plugin (#132)

## [1.0.0-beta.7] - 2026-11-23

- feat: extend WebView input, window geometry and notifications (#128)

## [1.0.0-beta.6] - 2026-11-15

- feat: add PAC, badges, notification avatars and default cookie actions
- Add typed viewport, cookie, notification and prompt choice capabilities
- feat(plugins): add typed menu, statusbar, webview history, and default motion routes (#124)

## [1.0.0-beta.5] - 2026-11-02

- fix(release): keep ohpm lockfiles in sync with manifest versions (#116)

## [1.0.0-beta.4] - 2026-10-27

- Add native-tree WebView embedding with Ability-owned, non-reused target IDs.
- Remove native controller declarations before guarded target retirement; retain ArkTS
  owners when retirement fails and await outstanding page tasks before disposal.
- Defer early SDK controller callbacks until explicit native attachment succeeds and
  its UI-thread attach guard has returned.
- Remove the unreleased native generation and unused document-options action (AB6/AB7/AB11).
- Wire production native-embedding regression tests into pull-request CI.

## [1.0.0-beta.3]

- Add optional `domStorageAccess` to the named `ohos.webview.CreateRequest` contract and apply it
  when constructing ArkWeb content; DOM storage remains disabled when the option is omitted.
- Add document-start initialization scripts, URL/header and HTML loading, bounds, visibility,
  background, zoom, focus/reload, cookies, user-agent and debugging controls.
- Add HTTPS interception, async custom-protocol integration and rollback, plus named callbacks
  for page lifecycle, drag/drop, new-window requests and window close requests.
- Add PDF creation/printing and print-state callbacks, page snapshots, viewport PNG capture and
  RGBA pixel-color queries; release temporary PixelMaps in the same platform action.
- Harden controller readiness waits, stale-controller rejection and cleanup after failed creation,
  replacement or plugin disposal.
- Align the package version to `1.0.0-beta.3` and resolve internal HAR dependencies
  through `workspace:*`.

## [1.0.0-beta.2]

- **Breaking**: the bridge contract removes `windowKey`; each native module owns one
  `DefaultXComponent`, while multiple WebViews coexist by controller ID. Multiple windows use
  distinct native modules.
- Coordinate the process-global ArkWeb engine across every active native module before first
  initialization; identical scheme declarations remain idempotent across Ability recreation, and
  a later module may join only with schemes already registered process-wide using the same options.
- Keep public WebView IDs module-local while generating a process-unique ArkWeb controller tag;
  protocol and JavaScript proxy installation use the named `{ id, nativeTag }` event. Navigation,
  download and title events also carry the tag internally so a replaced controller's delayed
  callback cannot target its same-ID replacement.
- Clear Rust controller attachment state again on UI/Ability teardown, so closing-state rejection
  of an ArkTS cleanup notification cannot leak a stale tag into the next appearance.
- **Breaking**: remove numeric plugin versions and module filters; each host now selects the
  factory by ID and validates execution mode and required contexts against its Rust registry.

## [1.0.0-beta.1]

- **Breaking**: normalized node mounting — the named-slot model (`BridgeNodeSlot` /
  `BridgeNodeHost` / `slotId`) is gone. WebView `FrameNode`s mount into the module root tree
  (`context.appendChild`, host-owned unique key), full-bleed by default. WebView IDs remain opaque
  business identifiers rather than becoming node keys.
- **Breaking**: `CreateRequest`/`ControllerRequest`/`ScriptRequest`/`CreateResponse` drop
  `slotId`; `CreateRequest` gains optional `parentHandle` (`ohos.node` container handle) so an
  RS-layer node tree can adopt WebViews as children.
- The module root exists before `ui-context-ready`; controller creation is event-driven.
- Business layering is page `Stack` declaration order; `underlay`/`foreground` hosts are gone.

## [1.0.0-beta.0]

- Initial release: typed `ohos.webview` plugin for embedded WebView (create, controller actions, evaluate script).
- Custom URL schemes via `WebviewProtocol::register` (declared before engine initialization) and page JavaScript proxies.
- Synchronous inbound events for navigation intercept, download start/end and title change, delivered through `on_main_thread_event`.
- Requires `ui-context`; mounts the WebView `FrameNode` into a business-owned `BridgeNodeHost` slot.
