# @ohos-rs/ability-plugin-updater

English | [简体中文](README.zh-CN.md)

Pure OpenHarmony application update bridge plugin (zero `@hms.*` imports) that queries updates
and launches installation through an injected `UpdaterPlatformProvider`.

This is the ArkTS implementation paired with [`openharmony-ability-plugin-updater`](../../crates/plugin-updater/README.md).
Without an injected provider it defaults to `UnsupportedUpdaterPlatformProvider`. On HarmonyOS,
install `@ohos-rs/ability-plugin-updater-hms` and pass `new HmsUpdaterProvider()` (or inject a
custom update provider on pure OpenHarmony).

## Install

```bash
ohpm install @ohos-rs/ability-plugin-updater
```

## Assembly

Add matching versions to the application's `oh-package.json5`. Internal repository dependencies continue to use `workspace:*`:

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.3",
    "@ohos-rs/ability-plugin-updater": "1.0.0-beta.3"
  }
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { UpdaterPlugin } from "@ohos-rs/ability-plugin-updater";
import { HmsUpdaterProvider } from "@ohos-rs/ability-plugin-updater-hms";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new UpdaterPlugin(new HmsUpdaterProvider()))];
}
```

On pure OpenHarmony targets, inject a custom `UpdaterPlatformProvider` (`new UpdaterPlugin(customProvider)`
or `new UpdaterPlugin({ provider: customProvider })`), or omit the argument to fall back to
`UnsupportedUpdaterPlatformProvider`.

Merge the factory into the existing Ability and retain native-module/page configuration. Create a fresh instance for each session; do not reuse it across hosts. Register `UpdaterBridgePlugin` in the Rust `#[ability]` initializer; see the [Rust facade README](../../crates/plugin-updater/README.md).

## Plugin contract

| Field | Value |
| --- | --- |
| `id` | `ohos.updater` |
| `execution` | `async` |
| `requires` | `["ability"]` |

| Rust API | action | Behavior |
| --- | --- | --- |
| `check` | `check` | Query without a dialog, returning `UpdaterCheckResponse`. |
| `download_and_install` | `download-and-install` | Show the system update dialog; the platform drives the remaining flow. |

Call through the Rust facade. The host dispatches named N-API requests/responses; platform objects remain in ArkTS.

## Runtime constraints

- By default (`new UpdaterPlugin()`), `UnsupportedUpdaterPlatformProvider` throws an `Unsupported` error. Inject `HmsUpdaterProvider` from `@ohos-rs/ability-plugin-updater-hms` on HarmonyOS devices with AppGallery Kit configured, or inject a custom `UpdaterPlatformProvider`.
- `UpdaterCheckResponse` reports `available: bool` along with optional `version` and `version_code`; platform failures return errors.
- `download_and_install` uses `BridgeCallOptions::for_user_interaction()`. Success means the system dialog opened, not that installation finished.

See the [plugin source](src/main/ets/UpdaterPlugin.ets) and the [plugin development standard](../../docs/plugin-development-standard.md).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
