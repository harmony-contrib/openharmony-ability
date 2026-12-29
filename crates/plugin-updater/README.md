# openharmony-ability-plugin-updater

English | [简体中文](README.zh-CN.md)

Application update bridge facade that checks for updates and launches installation through an injected ArkTS `UpdaterPlatformProvider`.

## Contract

| Field | Value |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-updater` |
| ArkTS HAR | `@ohos-rs/ability-plugin-updater` (optional `@ohos-rs/ability-plugin-updater-hms` on HarmonyOS) |
| Plugin ID | `ohos.updater` |
| Execution | `AsyncBridge` / `invokeAsync` |
| Required contexts | `["ability"]` |

## Integration

Add the dependency to an existing `openharmony-ability` application and register the Rust facade in its `#[ability]` initializer:

```toml
[dependencies]
openharmony-ability-plugin-updater = "1.0.0-beta.3"
```

```rust
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_updater::UpdaterBridgePlugin;

#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(UpdaterBridgePlugin)
        .expect("register the plugin once");
}
```

Install the matching HAR and merge the factory into the existing `NativeAbility.bridgePlugins`, retaining the application's native-module and page configuration:

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { UpdaterPlugin } from "@ohos-rs/ability-plugin-updater";
import { HmsUpdaterProvider } from "@ohos-rs/ability-plugin-updater-hms";

export default class EntryAbility extends NativeAbility {
  // On pure OpenHarmony, inject a custom UpdaterPlatformProvider or use new UpdaterPlugin() (Unsupported default).
  public bridgePlugins = [new LazyPlugin(() => new UpdaterPlugin(new HmsUpdaterProvider()))];
}
```

See the HAR dependencies and pure-OpenHarmony / custom provider setup in [ArkTS README](../../plugins/updater/README.md).

## Rust usage

Call asynchronous functions from the application's Rust executor/worker. Do not `block_on` a bridge future on the N-API main thread.

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_updater::{UpdaterCheckResponse, UpdaterExt};

async fn check_update(app: &OpenHarmonyApp) -> Result<UpdaterCheckResponse> {
    app.updater()?.check().await
}
```

| Rust API | action | Behavior |
| --- | --- | --- |
| `check` | `check` | Query without a dialog, returning `UpdaterCheckResponse`. |
| `download_and_install` | `download-and-install` | Show the system update dialog; the platform drives the remaining flow. |

## Behavior and lifecycle

- By default (`new UpdaterPlugin()`), `UnsupportedUpdaterPlatformProvider` throws an `Unsupported` error. Inject `HmsUpdaterProvider` from `@ohos-rs/ability-plugin-updater-hms` on HarmonyOS devices with AppGallery Kit configured, or pass a custom `UpdaterPlatformProvider`.
- `UpdaterCheckResponse` reports `available: bool` along with optional `version` and `version_code`; platform failures return errors.
- `download_and_install` uses `BridgeCallOptions::for_user_interaction()`. Success means the system dialog opened, not that installation finished.

Clients bind to the bridge session active at construction; obtain a new client after that session closes. See the [Rust source](src/lib.rs) and [plugin development standard](../../docs/plugin-development-standard.md) for complete contracts.

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
