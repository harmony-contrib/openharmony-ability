# openharmony-ability-plugin-preferences

English | [简体中文](README.zh-CN.md)

Persist string, bool, and number values with HarmonyOS application preferences.

## Contract

| Field | Value |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-preferences` |
| ArkTS HAR | `@ohos-rs/ability-plugin-preferences` |
| Plugin ID | `ohos.preferences` |
| Execution | `AsyncBridge` / `invokeAsync` |
| Required context | `ability` |

## Integration

Add the dependency to an existing `openharmony-ability` application and register the Rust facade in
its `#[ability]` initializer:

```toml
[dependencies]
openharmony-ability-plugin-preferences = "1.0.0-beta.12"
```

```rust
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_preferences::PreferencesBridgePlugin;

#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(PreferencesBridgePlugin)
        .expect("register the plugin once");
}
```

Install the matching HAR and merge the factory into the existing `NativeAbility.bridgePlugins`,
retaining the application's native-module and page configuration:

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { PreferencesPlugin } from "@ohos-rs/ability-plugin-preferences";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new PreferencesPlugin())];
}
```

See the HAR dependencies and platform implementation in [ArkTS README](../../plugins/preferences/README.md).

## Rust usage

Call asynchronous functions from the application's Rust executor/worker. Do not `block_on` a
bridge future on the N-API main thread.

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_preferences::PreferencesExt;

async fn remember_tab(app: &OpenHarmonyApp) -> Result<()> {
    let preferences = app.preferences()?;
    preferences
        .put_string("bridge-lab-demo", "last_tab", "platform")
        .await?;
    preferences.flush("bridge-lab-demo").await?;
    let tab = preferences
        .get_string("bridge-lab-demo", "last_tab", "bridge")
        .await?;
    tracing::info!(last_tab = %tab);
    Ok(())
}
```

| Rust API | action | Behavior |
| --- | --- | --- |
| `get`, `get_string`, `get_bool`, `get_number` | `get` | Read a value; return the supplied default when the key is missing or has another type. |
| `put`, `put_string`, `put_bool`, `put_number` | `put` | Stage a string, bool, or finite number. Call `flush` to persist it. |
| `flush` | `flush` | Persist staged changes for the named preferences file. |
| `delete` | `delete` | Stage a key deletion. Call `flush` to persist it. |

## Behavior and lifecycle

- Values are limited to `string`, `bool`, and `number` (`PreferenceValue`). File names must be
  1–255 UTF-8 bytes and must not contain `/`; keys must be 1–1024 UTF-8 bytes; string values are
  limited to 16 MB and numbers must be finite.
- This plugin uses the ArkTS Preferences API on API 12+ with its default XML storage mode. It does
  not select GSKV (API 18+) or use the native C API. XML changes stay in memory until `flush`; do
  not use concurrent writers.
- `get` follows HarmonyOS Preferences semantics: a missing key or a value of another type returns
  the supplied default. The typed helpers additionally reject a response of the wrong type.
- `put` and `delete` modify the in-memory Preferences object only until `flush(name)` succeeds.
  A failed platform call is surfaced with its numeric code and message.
- No extra permission is required. Each call obtains the platform Preferences object for the
  Ability context and does not cache ArkTS objects or context. The plugin stores no per-session
  state.
- Files are application-sandboxed preferences identified by the explicit `name` argument.

Clients bind to the bridge session active at construction; obtain a new client after that session
closes. See the [Rust source](src/lib.rs) and
[plugin development standard](../../docs/plugin-development-standard.md) for complete contracts.

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
