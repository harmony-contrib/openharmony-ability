# @ohos-rs/ability-plugin-updater-hms

English | [简体中文](README.zh-CN.md)

HarmonyOS HMS companion provider for [`@ohos-rs/ability-plugin-updater`](../updater/README.md).
It exports `HmsUpdaterProvider`, which implements `UpdaterPlatformProvider` using
`@kit.AppGalleryKit` (`updateManager.checkAppUpdate` and `updateManager.showUpdateDialog`).

Pure OpenHarmony applications can use `@ohos-rs/ability-plugin-updater` with zero `@hms.*`
imports and inject any custom `UpdaterPlatformProvider` (e.g. an enterprise update server).
Install this HAR on `"runtimeOS": "HarmonyOS"` builds distributed through AppGallery.

## Install

```bash
ohpm install @ohos-rs/ability-plugin-updater-hms
```

## Usage

Inject `HmsUpdaterProvider` into `UpdaterPlugin` in your `NativeAbility`:

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { UpdaterPlugin } from "@ohos-rs/ability-plugin-updater";
import { HmsUpdaterProvider } from "@ohos-rs/ability-plugin-updater-hms";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new UpdaterPlugin(new HmsUpdaterProvider()))];
}
```

## Requirements

- Target `runtimeOS: "HarmonyOS"` with HMS SDK (`@kit.AppGalleryKit`).
- Runtime device with `SystemCapability.AppGalleryService.Distribution.Update` and AppGallery
  distribution/update service configuration.

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
