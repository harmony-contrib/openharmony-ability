# openharmony-ability-plugin-navigation

English | [简体中文](README.zh-CN.md)

Drive native HarmonyOS mobile navigation chrome — a bottom tab bar and a top navigation bar supporting pushed windows, router stacks, and trailing action items — across the Ability bridge.

## Contract

| Field | Value |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-navigation` |
| ArkTS HAR | `@ohos-rs/ability-plugin-navigation` |
| Plugin ID | `ohos.navigation` |
| Execution | `AsyncBridge` / `invokeAsync` |
| Required contexts | `["ui-context"]` |

## Integration

Add the dependency to an existing `openharmony-ability` application and register the Rust facade in its `#[ability]` initializer:

```toml
[dependencies]
openharmony-ability-plugin-navigation = "1.0.0-beta.7"
```

```rust
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_navigation::NavigationBridgePlugin;

#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(NavigationBridgePlugin::new())
        .expect("register the plugin once");
}
```

Install the matching HAR and merge the factory into the existing `NativeAbility.bridgePlugins`, retaining the application's native-module and page configuration:

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { NavigationPlugin } from "@ohos-rs/ability-plugin-navigation";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new NavigationPlugin())];
}
```

See the HAR dependencies and platform implementation in [ArkTS README](../../plugins/navigation/README.md).

## Rust usage

Call asynchronous functions from the application's Rust executor/worker. Do not `block_on` a bridge future on the N-API main thread.

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_navigation::{
    NavigationEvent, NavigationExt, NavigationSetTabsRequest, NavigationTabItem,
};

async fn setup_tabs(app: &OpenHarmonyApp) -> Result<()> {
    let client = app.navigation()?;
    let rx = client.subscribe_events()?;
    client
        .set_tabs(NavigationSetTabsRequest {
            window_id: 0,
            tabs: vec![
                NavigationTabItem {
                    title: "Home".into(),
                    symbol: Some("house".into()),
                    icon_png: None,
                    badge: None,
                    window_id: 1,
                },
                NavigationTabItem {
                    title: "Settings".into(),
                    symbol: Some("gear".into()),
                    icon_png: None,
                    badge: Some("2".into()),
                    window_id: 2,
                },
            ],
            selected: 0,
        })
        .await?;

    if let Ok(event) = rx.try_recv() {
        match event {
            NavigationEvent::TabSelected(_)
            | NavigationEvent::WindowPopped(_)
            | NavigationEvent::StackPopped(_)
            | NavigationEvent::BarItemClicked(_) => {}
        }
    }
    Ok(())
}
```

| Rust API | action | Behavior |
| --- | --- | --- |
| `NavigationClient::set_tabs` | `set-tabs` | Replace bottom tab bar items and active tab index. |
| `NavigationClient::select_tab` | `select-tab` | Switch the selected tab index without echoing `tab-selected`. |
| `NavigationClient::set_tab_badge` | `set-tab-badge` | Update or clear the badge string on a tab. |
| `NavigationClient::set_tab_title` | `set-tab-title` | Update the display title of a tab. |
| `NavigationClient::close_tabs` | `close-tabs` | Clear and hide the bottom tab bar. |
| `NavigationClient::set_bar_items` | `set-bar-items` | Replace trailing top bar action buttons for a window. |
| `NavigationClient::set_stack` | `set-stack` | Synchronize a window's router screen stack and root bar visibility. |
| `NavigationClient::push_window` | `push-window` | Push a child window onto the active root's navigation stack. |
| `NavigationClient::pop_window` | `pop-window` | Pop a pushed child window (and any children above it). |

## Behavior and lifecycle

- Construct the client with `app.navigation()?` (`NavigationExt`), `NavigationClient::new(app)?`, or `NavigationClient::from_bridge(bridge)`.
- `set_tabs` validates on the Rust side that `tabs` is non-empty and `selected` is in bounds; `select_tab`, `set_tab_badge`, and `set_tab_title` reject negative indices before crossing the bridge.
- Inbound UI events (`tab-selected`, `window-popped`, `stack-popped`, `bar-item-clicked`) arrive synchronously on `NavigationBridgePlugin::on_main_thread_event` and are forwarded into the instance-scoped sender configured via `NavigationClient::set_event_sender` or `NavigationClient::subscribe_events` (cleared on `AbilityDestroyed`); drain it on a worker thread rather than blocking the N-API main thread.
- ArkTS owns the `NavigationTopBarComponent` and `NavigationBottomTabBarComponent` views, safe-area inset adjustment, system back-press interception, and decoded `image.PixelMap` icon lifetimes.

Clients bind to the bridge session active at construction; obtain a new client after that session closes. See the [Rust source](src/lib.rs) and [plugin development standard](../../docs/plugin-development-standard.md) for complete contracts.

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
