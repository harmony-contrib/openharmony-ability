# @ohos-rs/ability-plugin-statusbar

English | [简体中文](README.zh-CN.md)

Manage desktop status-bar (tray) items, icons, menus, tooltips, and predefined actions, and forward click events.

This is the pure OpenHarmony ArkTS implementation (zero `@hms.*` imports) paired with
[`openharmony-ability-plugin-statusbar`](../../crates/plugin-statusbar/README.md). Tray platform
calls delegate to an injected `StatusbarPlatformProvider` (defaulting to
`UnsupportedStatusbarPlatformProvider`; `execute-predefined` works without HMS). On HarmonyOS,
install `@ohos-rs/ability-plugin-statusbar-hms` and pass `new HmsStatusbarProvider()`.

## Install

```bash
ohpm install @ohos-rs/ability-plugin-statusbar
```

## Assembly

Add matching versions to the application's `oh-package.json5`. Internal repository dependencies continue to use `workspace:*`:

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.3",
    "@ohos-rs/ability-plugin-statusbar": "1.0.0-beta.3"
  }
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { StatusbarPlugin } from "@ohos-rs/ability-plugin-statusbar";
import { HmsStatusbarProvider } from "@ohos-rs/ability-plugin-statusbar-hms";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new StatusbarPlugin(new HmsStatusbarProvider()))];
}
```

On pure OpenHarmony targets (without `@ohos-rs/ability-plugin-statusbar-hms`), pass no arguments
(`new StatusbarPlugin()`) or inject a custom `StatusbarPlatformProvider`. Without a provider,
`execute-predefined` continues to work while tray add/update/remove actions reject with a
deterministic `Unsupported` error.

Merge the factory into the existing Ability and retain native-module/page configuration. Create a fresh instance for each session; do not reuse it across hosts. Register `StatusBarBridgePlugin` in the Rust `#[ability]` initializer; see the [Rust facade README](../../crates/plugin-statusbar/README.md).

## Plugin contract

| Field | Value |
| --- | --- |
| `id` | `ohos.statusbar` |
| `execution` | `async` |
| `requires` | `["ability"]` |

| Rust API | action | Behavior |
| --- | --- | --- |
| `add / remove` | `add-items / remove` | Add or remove the status-bar item with structured menu groups. API 14+ only: the awaited `AsyncCallback` overload never settles below API 14, so the plugin rejects these actions immediately instead of hanging. |
| `update_icon / update_menu / update_tips` | `update-icon / update-menu-items / update-tips` | Update icons, structured menu groups or tooltips. |
| `execute_predefined` | `execute-predefined` | Execute predefined tray-menu actions. |

Call through the Rust facade. The host dispatches named N-API requests/responses; platform objects remain in ArkTS.

## Runtime constraints

- Call `add(StatusBarAddRequest)` before updates. Icons are square RGBA pixel buffers, with optional white and black variants.
- Tray add/update/remove operations require an injected `StatusbarPlatformProvider`, such as `HmsStatusbarProvider` from `@ohos-rs/ability-plugin-statusbar-hms` (which uses HarmonyOS `DeskTopExtensionKit.statusBarManager` on desktop/2-in-1 devices). Without a provider, `UnsupportedStatusbarPlatformProvider` returns deterministic `Unsupported` errors while `execute-predefined` still works.
- Subscribe to icon and menu click events via `StatusBarClient::set_event_sender` or `StatusBarClient::subscribe_events` (receiving `StatusBarEvent`). Senders are instance-scoped to `StatusBarBridgePlugin` and cleared on `AbilityDestroyed`.
- Both Rust and ArkTS depend on the menu package for shared behavior. Register the menu plugin separately if the application also uses window menus.
- Platform item creation/removal and resources stay in ArkTS; do not retain platform status-bar objects in Rust.

See the [plugin source](src/main/ets/StatusbarPlugin.ets) and the [plugin development standard](../../docs/plugin-development-standard.md).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).

On API 26+, `add-items` queries `isStatusBarCapabilitySupported` before allocating icons or registering handlers. An unsupported device state or a failed query rejects the call. A session destroyed while the query is pending does not add an icon. Systems without the query retain the existing add path.
