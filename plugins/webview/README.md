# @ohos-rs/ability-plugin-webview

English | [简体中文](README.zh-CN.md)

This HAR pairs with `openharmony-ability-plugin-webview`. It creates ArkWeb `Web` and
`WebviewController` objects, mounts the WebView FrameNode into the native module's component
root or an `ohos.node` container, and forwards controller operations/callbacks through named N-API.

Application code uses controller IDs rather than retaining controllers or embedding WebView
interfaces back into `DefaultXComponent`. Page `Stack` declaration order controls layering.

## Install

```bash
ohpm install @ohos-rs/ability-plugin-webview
```

## Assembly

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.3",
    "@ohos-rs/ability-plugin-webview": "1.0.0-beta.3",
  },
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { WebviewPlugin, WebviewSyncPlugin } from "@ohos-rs/ability-plugin-webview";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [
    new LazyPlugin(() => new WebviewPlugin()),
    new LazyPlugin(() => new WebviewSyncPlugin()),
  ];
}
```

Register `WebviewBridgePlugin` in the Rust `#[ability]` initializer and declare custom schemes
there with `WebviewProtocol::register`. See the
[Rust facade README](../../crates/plugin-webview/README.md).

`WebviewSyncPlugin` is required next to `WebviewPlugin` whenever the Rust side registers the
main-thread sync facade (`WebviewSyncBridgePlugin`): `BridgeHost` rejects a Rust-declared plugin that has no matching
ArkTS factory (Ability construction fails). Cookies need no bridge plugin for reads, writes, or
clearing: the Rust facade issues them through the native ArkWeb `CookieManager` from
`ohos-web-binding` directly. The process-default store has no WebView whose create would
initialize the engine, so its cookie calls ask the host for `ensure-web-engine` first, which runs
the `before-engine-init` flow (custom schemes must be declared before any cookie call). Only the
API-23+ `default-cookies` listing — along with `cookiesDetails` and `get-url` — stays in ArkTS.

## Plugin and actions

| Field | Value |
| --- | --- |
| `id` | `ohos.webview` |
| `execution` | `async` |
| `requires` | `["ui-context"]` |
| Mount | Current module/component root (full-screen by default), or optional `parentHandle` container |
| Creation | `create`: `CreateRequest { id, parentHandle? }` → `CreateResponse { id }` |
| Controller actions | `set-visible`, `set-background-color`, `remove`, `load-url`, `load-html`, `set-zoom`, `reload`, `focus`, `get-url`, `cookies-details`, `clear-all-browsing-data`, `evaluate-script` |

Every action validates `BridgeTypedValue.typeName` and returns its declared response type.
Creation waits for controller attachment, delegate/protocol/proxy installation and initial
load startup; it does not return success merely after scheduling future rendering.

## Main-thread sync companion

The HAR also exports a `sync-main-thread` plugin for callers that run on the N-API main
thread, where the async round-trip would deadlock. It is the general sync surface for the
WebView domain; `get-url` is currently its only action, and future synchronous reads belong
there rather than in a new plugin:

| Plugin id | Action | Contract |
| --- | --- | --- |
| `ohos.webview-sync` | `get-url` | `ohos.webview-sync.UrlGetRequest { id }` → `ohos.webview-sync.UrlGetResponse { url }` |

`WebviewSyncPlugin` resolves the controller from a per-module live-controller index that
`WebviewPlugin` maintains in a `WeakMap` keyed by each host module's root `FrameNode`
(`context.getRootFrameNode()`): entries are keyed by WebView `id`, registered on attach, and
dropped on attach failure, removal, `onClosing`, and disposal of the owning surface. Because each
native module owns its own component root `FrameNode`, sibling modules in the same Ability session
never collide on WebView IDs; IDs only need to be unique within one module/component. A second live
controller registered under the same ID in that root replaces the first, and `get-url` then resolves
the newer controller.

## Mounting and mixed layouts

The host mounts a WebView FrameNode under a unique internal key in its component root,
full-screen by default. For composition, Rust creates an `ohos.node` container and passes its
handle as `parentHandle`; the WebView mounts below it. Rust mounts the container as a whole
with `mount-into-root`.

Place application content before/after `DefaultXComponent` in a `Stack` for lower/upper layers:

```ts
Stack() {
  this.BusinessUnderlay()                        // Below the plugin tree
  DefaultXComponent({ moduleName: "demo_native" })
  this.BusinessForeground()                      // Above the plugin tree
}
```

Each component needs a distinct native module, including components in different windows.
There are no `windowKey`/`surfaceKey` routes. A module/component may host multiple WebViews by ID.
IDs are opaque facade-local business identifiers, not node keys or process-global ArkWeb tags.
The HAR combines session identity with a process counter for unique native tags, so a business ID
may be reused once its previous controller is gone; within one module/component the uniqueness
rule above still applies.

No timer is required for mounting: the module root exists before `ui-context-ready`.
On Ability/session disposal, the HAR removes its nodes and controller state through
`context.removeChild` or parent-container detachment, leaving business/other-plugin nodes intact.

## ArkWeb callbacks, custom protocols and JavaScript

- Rust declares callback subscriptions before creation. The HAR installs delegates from this
  snapshot and uses `context.invokeNativeSync` to deliver navigation, download start/end, title
  and engine/controller lifecycle events to Rust `on_main_thread_event`.
- Navigation is fail-open on missing/failed callbacks; download start is fail-closed.
  Notification failures are logged. Controller events include the native tag; Rust validates
  the current generation. Old navigation events fail-open, old download starts fail-closed,
  and stale notifications are discarded.
- Schemes must be registered before process-wide engine startup. The first creation broadcasts
  named engine events to active matching facades, seals/validates declarations and flushes them.
  Identical scheme/options declarations remain idempotent after Ability reconstruction.
  New schemes after startup fail; late facades may reuse only identical existing declarations.
  Conflicting options for a scheme fail before initialization.
  After attachment, protocol/proxy/delegate installation precedes initial navigation.
- URL custom protocols handle resource requests; `window.<object>.<method>()` proxies handle
  page-to-Rust method calls.
- Creation preserves `transparent(true)`: use a transparent background when no explicit color
  was supplied.
- Built-in JavaScript dialogs (`window.alert`, `window.confirm`, `window.prompt`, and
  `beforeunload`) are presented with localized HarmonyOS dialogs (`autoCancel: false`), concise
  origin titles, and teardown cancellation via `WebviewPendingHandlers` across both managed
  WebViews and `NewWindowDialog` popups so navigation or view removal never deadlocks the
  renderer.
- Built-in `<input type="file">` (`onShowFileSelector`) opens `DocumentViewPicker` for single,
  multiple, and folder (`webkitdirectory`, gated on `FolderSelection` SysCap) selections, bound to
  the hosting window's `UIAbilityContext` and window instance, mapping `accept` extensions into
  `fileSuffixFilters` and deferring live media `capture` inputs to ArkWeb's default handler.

See the [plugin development standard](../../docs/plugin-development-standard.md) for reverse
type names, threading, lifecycle, node cleanup and acceptance criteria.

## Native-tree embedding

See the [Rust native embedding contract](../../crates/plugin-webview/README.md#native-tree-embedding)
for target-indexed callbacks, creation-time document options and guarded retirement.
Existing controller-ID declarations and native-tag checks are unchanged. There is no
separate native client owner or runtime document-options action.

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).

## Toolkit contract additions

Embedded toolkit views can opt into `set-viewport` with a window-relative frame, local clip, and up to 256 local input rectangles. Empty input rectangles disable hit testing. Existing `set-bounds` retains its full-container behavior. `cookies-details` (API 23+) returns cookie attributes; cookie reads, writes and clearing use the native ArkWeb `CookieManager`. All-data clearing targets the regular store, including its cookies.

### Passive pointer notifications

Register `WebviewCallbacksBuilder::on_pointer_down`, create the WebView, then await
`handle.set_pointer_events(true)`. The separate action leaves the existing create
and callback-options contracts unchanged. `pointer-down` reports mouse buttons
(primary 0, secondary 1, middle 2, back 3, forward 4) or the first touchscreen
contact in component-local vp. Shift/Ctrl/Alt use bits 1/2/4; ArkUI does not expose
Super through this public pointer callback. Events do not cancel browser input.
Disabling, removing the view, retiring its controller, or disposing the session
stops notifications. Pointer notifications do not implement Tab-out or unhandled
keyboard forwarding.

### Custom hosts and keyboard input

Set `WebviewCreateRequest::native_keyboard(true)` (or use the `WebviewClient::create_with_native_keyboard` convenience helper, which sends the unified `create` action with `nativeKeyboard: true`) when hosting WebViews outside Ability's MainPage. MainPage's legacy creation path pairs a document-start suppression shim with its pre-IME DOM synthesizer. Setting `native_keyboard(true)` leaves ArkWeb input intact, preserves application initialization scripts on creation and later updates, and does not register the controller with MainPage's synthetic event dispatcher. Opt-in unhandled-key and Tab-out forwarding (`WebviewCallbacksBuilder::on_key_event` or `NativeWebviewSettings::forward_key_events = Some(true)`) also automatically disables the legacy suppression shim and tags every `NativeKeyEvent` with `nativeTag` for generation-safe dispatch.
