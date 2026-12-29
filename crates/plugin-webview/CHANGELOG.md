# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.14](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-webview-v1.0.0-beta.13...openharmony-ability-plugin-webview-v1.0.0-beta.14) - 2026-12-29

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.13](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-webview-v1.0.0-beta.12...openharmony-ability-plugin-webview-v1.0.0-beta.13) - 2026-12-21

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.12](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-webview-v1.0.0-beta.11...openharmony-ability-plugin-webview-v1.0.0-beta.12) - 2026-12-17

### Added
- *(ability,window,webview,menu,clipboard)* end-state port of #158 onto post-#150 architecture ([#160](https://github.com/harmony-contrib/openharmony-ability/pull/160)) ([#158](https://github.com/harmony-contrib/openharmony-ability/issues/158) [#150](https://github.com/harmony-contrib/openharmony-ability/issues/150) [#160](https://github.com/harmony-contrib/openharmony-ability/issues/160) [#158](https://github.com/harmony-contrib/openharmony-ability/issues/158) [#150](https://github.com/harmony-contrib/openharmony-ability/issues/150) [#160](https://github.com/harmony-contrib/openharmony-ability/issues/160) )

### Changed
- Pin ArkWeb's built-in `Ctrl` combo zoom off on API 22+ via `zoomControlAccess(false)` while
  keeping `zoomAccess(true)` enabled for pinch-to-zoom and programmatic `set_zoom` (pre-API-22
  devices retain the engine `Ctrl` combo zoom path when `zoom_hotkeys` is enabled).

## [1.0.0-beta.11](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-webview-v1.0.0-beta.10...openharmony-ability-plugin-webview-v1.0.0-beta.11) - 2026-12-16

### Other
- remove dead code, unused files, and duplicate window state ([#157](https://github.com/harmony-contrib/openharmony-ability/pull/157))

## [1.0.0-beta.10](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-webview-v1.0.0-beta.9...openharmony-ability-plugin-webview-v1.0.0-beta.10) - 2026-12-15

### Added
- *(webview)* route scale/fullscreen events and capture HTTPS request data (part 3/5 of #129) ([#138](https://github.com/harmony-contrib/openharmony-ability/pull/138)) ([#129](https://github.com/harmony-contrib/openharmony-ability/issues/129) [#138](https://github.com/harmony-contrib/openharmony-ability/issues/138) [#116](https://github.com/harmony-contrib/openharmony-ability/issues/116) [#138](https://github.com/harmony-contrib/openharmony-ability/issues/138) [#139](https://github.com/harmony-contrib/openharmony-ability/issues/139) [#129](https://github.com/harmony-contrib/openharmony-ability/issues/129) [#138](https://github.com/harmony-contrib/openharmony-ability/issues/138) [#116](https://github.com/harmony-contrib/openharmony-ability/issues/116) [#138](https://github.com/harmony-contrib/openharmony-ability/issues/138) [#139](https://github.com/harmony-contrib/openharmony-ability/issues/139) )
- *(webview)* add synchronous cookie and URL bridge plugins (part 4/5 of #129) ([#139](https://github.com/harmony-contrib/openharmony-ability/pull/139)) ([#129](https://github.com/harmony-contrib/openharmony-ability/issues/129) [#139](https://github.com/harmony-contrib/openharmony-ability/issues/139) [#139](https://github.com/harmony-contrib/openharmony-ability/issues/139) [#129](https://github.com/harmony-contrib/openharmony-ability/issues/129) [#139](https://github.com/harmony-contrib/openharmony-ability/issues/139) [#139](https://github.com/harmony-contrib/openharmony-ability/issues/139) )

### Other
- [**breaking**] unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input ([#149](https://github.com/harmony-contrib/openharmony-ability/pull/149)) ([#150](https://github.com/harmony-contrib/openharmony-ability/pull/150))

### Added
- add the `ohos.webview-sync` main-thread-sync facade
  (`WebviewSyncBridgePlugin` + `WebviewSyncExt::get_url_sync`)
- add `fetch_cookies_sync`, a native synchronous cookie read through
  `ohos-web-binding`'s `CookieManager` (no ArkTS bridge round trip)
- Forward ArkWeb `onScaleChange` / `onFullScreenChange` as
  `scale-change` / `fullscreen-change` events (including leaving element
  fullscreen via the system back gesture).
- **Breaking**: `WebviewCallbackOptions` gains `scale_change` /
  `full_screen_change`; full struct literals must add them (the `Default`
  impl only covers `..Default::default()` construction).
- Name the active ArkWeb engine version (`arkweb_engine_version`), resolved
  through `ohos-web-binding`'s `WebEngine` API behind the opt-in `api-20` /
  `api-23` crate features. Builds without the feature never reference the
  symbol and return an error. The feature is the only gate: the symbol is a
  direct `libohweb` extern and OpenHarmony's musl loader resolves it eagerly,
  so enable `api-20` only for API 20+ targets.
- Fan out blur callbacks per window and track the focused webview per window
  (`setWebFocused` / `isWebFocused` in the `native_ability` HAR); synthetic
  key events are dropped before they reach the input queue when the caller is
  not the main thread.

### Changed
- `WebviewHandle::{cookies_with_url, set_cookie, clear_cookies,
  clear_all_browsing_data}` now run on the UI thread through ArkWeb's native
  `CookieManager` and fail when the WebView no longer has an attached controller
  instead of silently targeting a cookie store. The `incognito` mode is recorded
  when the controller attaches, keyed by the process-unique controller tag, so a
  first-navigation cookie call already resolves the right store and a same-id
  replacement cannot mix the two stores. The id-to-tag registry is a static
  inside the loaded native library: process-wide within that library, keyed by
  the business WebView id. Per-Ability isolation comes from the platform rule
  that a native module never serves two Abilities at once (sharing one is
  rejected when the second session claims it), so separate Abilities may reuse
  ids; only an unsupported shared-module configuration would need process-wide
  unique ids.
- `set_cookie` passes `includeHttpOnly` only on API 14+, preserving the former
  ArkTS overload behavior below API 14.
- `clear_all_browsing_data` keeps wiping cookies first (now natively); a native
  failure aborts before the ArkTS-side wipes.
- Route https interception natively: protocols assigned to a webview (create
  `https_intercept_protocol_list` or `register_https_intercept`) are served by
  an ArkWeb `https` scheme handler installed per controller, so
  `https://<protocol>.localhost[:port]` requests call the Rust handler
  synchronously; every other request falls through to the network stack. The
  handler fills the callback request with the method and request headers it
  reads from ArkWeb (`method`, sorted parallel `header_names`/`header_values`)
  and writes handler-provided response headers back to ArkWeb
  (`header_names`/`header_values`; `mime_type` remains the `Content-Type`
  shorthand unless the handler sets that header explicitly).
- `WebviewHttpsInterceptRequest` / `WebviewHttpsInterceptResponse` gain optional
  `method` and `header_names`/`header_values` fields. Both types implement
  `Default`, so literals can use `..Default::default()` when only the new
  fields are omitted. They are no longer named N-API bridge types: the native
  scheme handler builds and consumes them inside Rust, so the added fields do
  not change any ArkTS wire contract. The intercept callback runs on ArkWeb's
  I/O thread, not the N-API main thread. Late `register_https_intercept` calls
  made from a worker are routed to the N-API main thread through the bridge
  scheduler before an already-attached controller is reconfigured.
- `set_bounds` now applies width/height as well as x/y. A component equal to
  the `i32::MIN` sentinel keeps the webview's current geometry, so
  natural-layout webviews stay at `100%`.
- An explicit webview background color wins over the transparent window
  layer, so runtime `set_background_color` is no longer a visual no-op on a
  transparent window.
- `zoomAccess` is pinned `true`: the keyboard-only `zoom_hotkeys` policy no
  longer gates programmatic zoom APIs.
- Print / create-pdf bridge waits are bounded by explicit timeouts, and print
  task removal is owner-checked so cleaning up one task cannot drop another.

### Removed
- the `ohos.webview` bridge actions `cookies-with-url`, `set-cookie`,
  `default-set-cookie`, `clear-cookies` and `default-clear-cookies`. Cookie
  reads, writes and clears are served natively by Rust; hosts that implement
  their own ArkTS `ohos.webview` plugin must drop these handlers.
- the `WebviewSetCookieRequest` and `WebviewDefaultSetCookieRequest` N-API
  request types: `set_cookie` runs natively and no longer crosses the bridge.
- the `WebviewRegisterHttpsInterceptRequest` N-API request type and the
  `register-https-intercept` bridge action: https interception is installed by
  the Rust scheme handler, and protocols assigned at create time travel on the
  create request instead.

## [1.0.0-beta.9](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-webview-v1.0.0-beta.8...openharmony-ability-plugin-webview-v1.0.0-beta.9) - 2026-12-08

### Other
- update Cargo.toml dependencies

## [1.0.0-beta.8](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-webview-v1.0.0-beta.7...openharmony-ability-plugin-webview-v1.0.0-beta.8) - 2026-12-02

### Added
- add underlay hit-test hole-punching and mobile ohos.navigation plugin ([#132](https://github.com/harmony-contrib/openharmony-ability/pull/132))

## [1.0.0-beta.7](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-webview-v1.0.0-beta.6...openharmony-ability-plugin-webview-v1.0.0-beta.7) - 2026-11-23

### Added
- extend WebView input, window geometry and notifications ([#128](https://github.com/harmony-contrib/openharmony-ability/pull/128))

## [1.0.0-beta.6](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-webview-v1.0.0-beta.5...openharmony-ability-plugin-webview-v1.0.0-beta.6) - 2026-11-15

### Added
- add PAC, badges, notification avatars and default cookie actions
- *(plugins)* add typed menu, statusbar, webview history, and default motion routes ([#124](https://github.com/harmony-contrib/openharmony-ability/pull/124)) ([#124](https://github.com/harmony-contrib/openharmony-ability/issues/124) [#124](https://github.com/harmony-contrib/openharmony-ability/issues/124) )

### Other
- Add typed viewport, cookie, notification and prompt choice capabilities

## [1.0.0-beta.5](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-webview-v1.0.0-beta.4...openharmony-ability-plugin-webview-v1.0.0-beta.5) - 2026-11-02

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.4](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-webview-v1.0.0-beta.3...openharmony-ability-plugin-webview-v1.0.0-beta.4) - 2026-10-27

### Added
- *(webview)* add native attachment target and document options ([#103](https://github.com/harmony-contrib/openharmony-ability/pull/103)) ([#103](https://github.com/harmony-contrib/openharmony-ability/issues/103) [#103](https://github.com/harmony-contrib/openharmony-ability/issues/103) )

### Fixed
- *(webview)* preserve document-start script order on API 15+ ([#85](https://github.com/harmony-contrib/openharmony-ability/pull/85)) ([#85](https://github.com/harmony-contrib/openharmony-ability/issues/85) [#85](https://github.com/harmony-contrib/openharmony-ability/issues/85) )

### Other
- release plz ci ([#112](https://github.com/harmony-contrib/openharmony-ability/pull/112))
- Fix desktop window, menu and input lifecycles ([#93](https://github.com/harmony-contrib/openharmony-ability/pull/93))

- Add native-tree WebView embedding with Ability-owned attachment targets and guarded
  synchronous retirement. Native subscription routes use target IDs and RAII cleanup.
- **Breaking:** register `WebviewBridgePlugin::new()` instead of the former unit value;
  it stores native subscriptions only. Existing controller/protocol/proxy APIs are unchanged.
- Remove the unreleased per-instance declaration owner, separate controller generation,
  unused document-options action, and mocked declaration-host tests (AB6/AB7/AB11).
- Run production native-embedding and target-route regression tests in pull-request CI.

## [1.0.0-beta.3]

- Add optional DOM storage and document-start initialization scripts to WebView creation.
- Expand the handle API with URL/header and HTML loading, visibility/background/bounds, zoom,
  focus/reload, cookies, browsing-data cleanup, user agent and debugging controls.
- Add PDF creation/printing with print-state events, page snapshots, viewport PNG capture and
  pixel-color queries; expose engine-version queries.
- Add HTTPS interception, async custom-protocol helpers and registration rollback, plus named
  callbacks for page lifecycle, drag/drop, new-window requests and close requests.
- Harden controller readiness, stale-controller rejection and cleanup across creation failures,
  replacement and plugin teardown.
- Inherit version `1.0.0-beta.3`, Rust edition `2021`, and license `MIT OR Apache-2.0`
  from the Cargo workspace.
