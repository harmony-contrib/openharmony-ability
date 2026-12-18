# openharmony-ability-plugin-window

English | [简体中文](README.zh-CN.md)

`openharmony-ability-plugin-window` is an async window facade paired with
`@ohos-rs/ability-plugin-window`. Query avoid areas for the actual window containing the current
`DefaultXComponent` and control managed OS windows (`windowId = 0` for the component's window,
`windowId > 0` for windows created via `openharmony_ability::window::create_os_window`).

## Contract

| Field | Value |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-window` |
| ArkTS HAR | `@ohos-rs/ability-plugin-window` |
| Plugin ID | `ohos.window` |
| Execution | `AsyncBridge` / `invokeAsync` |
| Required context | `ui-context` |
| Queries | `get-avoid-area`, `is-maximized`, `is-minimized` |
| Window actions | decorations/background/shadow/privacy/`set-input-region`, focus, move/resize/`set-bounds-on-display`, minimize/maximize/restore/recover/show/destroy |

`AvoidArea` preserves `visible` and all four rectangles: `left_rect`, `top_rect`, `right_rect`
and `bottom_rect`. Do not drop fields when migrating helpers. Requests/responses use named
N-API objects without JSON.

## Integration

```rust
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_window::WindowBridgePlugin;

#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(WindowBridgePlugin)
        .expect("window facade must be registered once");
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { WindowPlugin } from "@ohos-rs/ability-plugin-window";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new WindowPlugin())];
}
```

## Rust usage

```rust
use openharmony_ability::{AvoidAreaType, OpenHarmonyApp};
use openharmony_ability_plugin_window::WindowExt;
use napi_ohos::Result;

async fn inspect_and_move(app: &OpenHarmonyApp, window_id: i64) -> Result<()> {
    let window = app.window()?;
    let area = window.query_avoid_area(AvoidAreaType::Keyboard).await?;
    window.move_window_to(window_id, 120, 120).await?;
    println!("keyboard inset: {}", area.bottom_rect.height);
    Ok(())
}
```

## Calls and lifecycle

- `WindowClient` retains only a worker-safe `BridgeRuntime`; platform `Window` objects stay in ArkTS.
- Window creation goes exclusively through `openharmony_ability::window::create_os_window` (`OpenHarmonyApp::create_os_window`); `windowId = 0` targets the calling component's actual `Window` (`context.getWindow()`), and `windowId > 0` targets the matching `WindowManager`-managed window.
- The host context gate manages calls before UI readiness; cancelled calls or destroyed sessions
  cannot publish stale results.
- Non-destroy operations fail explicitly for unknown, closing, or destroyed window IDs, while `destroy-window` is idempotent for closing or already-destroyed sub-windows (still rejecting `windowId = 0` and non-closable windows) so `WindowCloseRequested` cleanup succeeds cleanly.
- `context.getWindow()` resolves the component's actual window, so main/sub-window components
  receive their own avoid areas.

`WindowClient::set_status_bar(WindowStatusBarRequest)` awaits API12 status-bar
visibility, light/dark content and optional ARGB background updates. Window ID 0
routes to the component's actual window; an explicit ID uses the existing window
resolver. Navigation-bar state is preserved. The SDK applies these settings to
supported fullscreen or maximized main windows.

See the [plugin development standard](../../docs/plugin-development-standard.md).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).

## Toolkit contract additions

`show-prompt-choice` adds a real ArkUI checkbox to a window-scoped prompt and returns both the button index and checked state. The request has a distinct named contract; existing prompts remain compatible. Cancellation and plugin disposal close active dialogs and retire their callbacks.
