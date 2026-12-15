# @ohos-rs/ability-plugin-window

English | [简体中文](README.zh-CN.md)

This HAR pairs with `openharmony-ability-plugin-window`. It queries avoid areas for the actual window bound to the host's `DefaultXComponent` and controls managed OS windows (`windowId = 0` for the component's window, `windowId > 0` for `WindowManager`-managed windows) through async platform APIs. It does not select by native-module name.

## Install

```bash
ohpm install @ohos-rs/ability-plugin-window
```

## Assembly

Add the HAR to the application's `oh-package.json5`:

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.3",
    "@ohos-rs/ability-plugin-window": "1.0.0-beta.3"
  }
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { WindowPlugin } from "@ohos-rs/ability-plugin-window";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new WindowPlugin())];
}
```

Register `WindowBridgePlugin` in Rust and use the matching window facade. See the [Rust facade README](../../crates/plugin-window/README.md).

## Plugin contract

| Field | Value |
| --- | --- |
| `id` | `ohos.window` |
| `execution` | `async` |
| `requires` | `["ui-context"]` |
| Queries | `get-avoid-area`, `is-maximized`, `is-minimized`, `get-geometry-on-display`, `get-title-button-rect` |
| Status bar | `set-status-bar` → `ohos.window.Acknowledgement`; API12, targeted status-bar presentation |
| Window actions | decorations/background/privacy/`set-shadow`/`set-input-region`, focus, move/resize/`set-bounds-on-display`, minimize/maximize/restore/recover/show/destroy |

`get-avoid-area` returns the complete `{ visible, leftRect, topRect, rightRect, bottomRect }`. Window creation goes through `openharmony_ability::window::create_os_window`; `windowId === 0` targets the component's actual window and `windowId > 0` routes to `WindowManager`.

## Runtime constraints

- The plugin meets its requirements after the host's `DefaultXComponent` injects UIContext. The host waits for context or cancellation.
- Single window identity model: `windowId === 0` resolves `context.getWindow()` and `windowId > 0` resolves a `WindowManager`-managed window (`FloatPage` or `NativeWindowAbility`).
- `context.getWindow()` resolves the component's actual window; main-window geometry is not broadcast to sub-window components.
- Request/response type names must match exactly, without JSON or dynamic compatibility layers.

See the [plugin development standard](../../docs/plugin-development-standard.md) for threading,
lifecycle and contract acceptance rules.

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).

## Toolkit contract additions

`show-prompt-choice` adds a real ArkUI checkbox to a window-scoped prompt and returns both the button index and checked state. The request has a distinct named contract; existing prompts remain compatible. Cancellation and plugin disposal close active dialogs and retire their callbacks.

### Explicit display geometry

`get-geometry-on-display` returns the owning display ID and physical display-local
rectangles for the outer window and drawable content, including scaled-window
geometry. `set-bounds-on-display` positions and resizes a floating window on an
explicit display (API 15+); an unknown display is rejected. Hidden independent
windows retain these creation parameters without being foregrounded. Native
window modes and placement limits still apply. The existing `move-to` action
keeps its original coordinate semantics.
