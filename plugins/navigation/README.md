# @ohos-rs/ability-plugin-navigation

English | [简体中文](README.zh-CN.md)

Render native HarmonyOS mobile navigation chrome — a bottom tab bar and a top navigation bar supporting pushed windows, router stacks, and trailing action items.

This is the ArkTS implementation paired with [`openharmony-ability-plugin-navigation`](../../crates/plugin-navigation/README.md).

## Install

```bash
ohpm install @ohos-rs/ability-plugin-navigation
```

## Assembly

Add matching versions to the application's `oh-package.json5`. Internal repository dependencies continue to use `workspace:*`:

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.7",
    "@ohos-rs/ability-plugin-navigation": "1.0.0-beta.7"
  }
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { NavigationPlugin } from "@ohos-rs/ability-plugin-navigation";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new NavigationPlugin())];
}
```

Merge the factory into the existing Ability and retain native-module/page configuration. Create a fresh instance for each session; do not reuse it across hosts. Register `NavigationBridgePlugin` in the Rust `#[ability]` initializer; see the [Rust facade README](../../crates/plugin-navigation/README.md).

## Plugin contract

| Field | Value |
| --- | --- |
| `id` | `ohos.navigation` |
| `execution` | `async` |
| `requires` | `["ui-context"]` |

| Rust API | action | Behavior |
| --- | --- | --- |
| `NavigationClient::set_tabs` | `set-tabs` | Replace bottom tab bar items (with optional PNG icons and badges) and active tab index. |
| `NavigationClient::select_tab` | `select-tab` | Programmatically switch the selected tab index without echoing `tab-selected`. |
| `NavigationClient::set_tab_badge` | `set-tab-badge` | Update or clear the badge string on a tab. |
| `NavigationClient::set_tab_title` | `set-tab-title` | Update the display title of a tab. |
| `NavigationClient::close_tabs` | `close-tabs` | Clear and hide the bottom tab bar and release decoded tab icons. |
| `NavigationClient::set_bar_items` | `set-bar-items` | Replace trailing top bar action buttons for a window. |
| `NavigationClient::set_stack` | `set-stack` | Synchronize a window's router screen stack and whether the root bar is visible. |
| `NavigationClient::push_window` | `push-window` | Push a child window onto the active root's navigation stack with a back button. |
| `NavigationClient::pop_window` | `pop-window` | Pop a pushed child window (and any children above it) from the navigation stack. |

| Inbound event | Request → Response | Trigger |
| --- | --- | --- |
| `tab-selected` | `ohos.navigation.TabSelectedEvent` → `ohos.navigation.EventAcknowledgement` | User taps a different bottom tab item. |
| `window-popped` | `ohos.navigation.WindowPoppedEvent` → `ohos.navigation.EventAcknowledgement` | Top bar back button or system back press pops a pushed child window. |
| `stack-popped` | `ohos.navigation.StackPoppedEvent` → `ohos.navigation.EventAcknowledgement` | Top bar back button or system back press pops one screen off the active router stack. |
| `bar-item-clicked` | `ohos.navigation.BarItemClickedEvent` → `ohos.navigation.EventAcknowledgement` | User taps a trailing top bar action button. |

Call through the Rust facade. The host dispatches named N-API requests/responses; platform objects and `image.PixelMap` instances remain in ArkTS.

## Runtime constraints

- On `onInstall`, `NavigationPlugin` registers `NavigationTopBarComponent` and `NavigationBottomTabBarComponent` into the host window's `NavigationSlot` registry (`NavigationTopSlotHost` / `NavigationBottomSlotHost` in `MainPage`) so the core HAR never depends on this plugin.
- System back presses and top-bar back taps pop pushed windows before popping router stack screens.
- Top and bottom bars dynamically observe `avoidAreaChange` (`TYPE_SYSTEM` and `TYPE_NAVIGATION_INDICATOR`) and only apply the inset portion actually overlapping the system bars.
- Optional PNG icon payloads (`iconPng`) are decoded to `image.PixelMap` in ArkTS and released when tabs/items are replaced, closed, or when `onDispose` runs.
- Inbound UI events are sent synchronously via `invokeNativeSync` and routed to the instance-scoped event sender configured via `NavigationClient::set_event_sender` / `subscribe_events` on the Rust side; poll the receiver on a worker thread.

See the [plugin source](src/main/ets/NavigationPlugin.ets) and the [plugin development standard](../../docs/plugin-development-standard.md).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
