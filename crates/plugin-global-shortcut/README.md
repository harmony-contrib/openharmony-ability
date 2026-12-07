# openharmony-ability-plugin-global-shortcut

English | [简体中文](README.zh-CN.md)

Register system-wide shortcuts and consume trigger events through a Rust receiver.

## Contract

| Field | Value |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-global-shortcut` |
| ArkTS HAR | `@ohos-rs/ability-plugin-global-shortcut` |
| Plugin ID | `ohos.global-shortcut` |
| Execution | `AsyncBridge` / `invokeAsync` |
| Required contexts | `["ability"]` |

## Integration

Add the dependency to an existing `openharmony-ability` application and register the Rust facade in its `#[ability]` initializer:

```toml
[dependencies]
openharmony-ability-plugin-global-shortcut = "1.0.0-beta.3"
```

```rust
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_global_shortcut::GlobalShortcutBridgePlugin;

#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(GlobalShortcutBridgePlugin)
        .expect("register the plugin once");
}
```

Install the matching HAR and merge the factory into the existing `NativeAbility.bridgePlugins`, retaining the application's native-module and page configuration:

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { GlobalShortcutPlugin } from "@ohos-rs/ability-plugin-global-shortcut";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new GlobalShortcutPlugin())];
}
```

See the HAR dependencies and platform implementation in [ArkTS README](../../plugins/global-shortcut/README.md).

## Rust usage

Call asynchronous functions from the application's Rust executor/worker. Do not `block_on` a bridge future on the N-API main thread.

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_global_shortcut::GlobalShortcutExt;

async fn register_shortcut(app: &OpenHarmonyApp) -> Result<()> {
    let shortcuts = app.global_shortcut()?;
    let _events = shortcuts.event_receiver();
    // The plain methods stamp each call from a process-wide monotonic
    // counter. Use `register_with_generation` / `unregister_with_generation`
    // / `unregister_all_with_generation` to sample the generation under the
    // lock that mutates your local shortcut store (see below).
    shortcuts.register(1, &["Control".to_owned(), "Shift".to_owned()], "K").await?;
    shortcuts.unregister(1).await
}
```

| Rust API | action | Behavior |
| --- | --- | --- |
| `register / register_with_generation` | `register` | Register modifiers and a main key under a numeric ID. The optional `generation` orders the request against later removals. |
| `unregister / unregister_with_generation` | `unregister` | Remove one shortcut; `generation` raises the per-id watermark. |
| `unregister_all / unregister_all_with_generation` | `unregister-all` | Remove all shortcuts; `generation` raises the global watermark. |
| `event_receiver` | — (Rust-side accessor) | Get the ShortcutTriggeredEvent receiver. |

### Registration generations

Registration is fire-and-forget: the physical hotkey can be applied after a later unregister / unregister-all arrives. Requests may therefore carry an optional `generation`, and the ArkTS side rejects any request whose generation is older than the newest one served for that hotkey id (or at/below the latest unregister-all floor). The `generation` field is optional on the wire, so older facades and older ArkTS HARs keep working (a request without it behaves exactly as before). The plain methods stamp calls from a process-wide monotonic counter; use the `*_with_generation` variants when you want to sample from a counter **under the same lock that mutates your local shortcut store** — a counter sampled outside that lock can order the two operations opposite to the store, which leaves the store believing a registration is live while the plugin has rejected it.

## Behavior and lifecycle

- Use `Control`, `Shift`, `Alt` or `Super`, with 1–2 modifiers per shortcut. The main key must exist in the ArkTS key-name table.
- Below API 14, registration and removal return success without performing platform operations. `Ok(())` alone does not prove that a hotkey is installed.
- Get `event_receiver()` before registration and consume it on a business worker. Each trigger produces `Pressed` followed by a synthesized `Released` event.
- ArkTS unregisters hotkeys on disposal. Multiple receivers compete for channel messages; cloning a receiver does not broadcast events.

Clients bind to the bridge session active at construction; obtain a new client after that session closes. See the [Rust source](src/lib.rs) and [plugin development standard](../../docs/plugin-development-standard.md) for complete contracts.

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
