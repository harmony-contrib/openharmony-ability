# @ohos-rs/ability-plugin-files-hms

English | [简体中文](README.zh-CN.md)

HarmonyOS HMS companion provider for [`@ohos-rs/ability-plugin-files`](../files/README.md).
It exports `HmsFilesProvider`, which implements `FilesPlatformProvider` using
`@kit.FileManagerServiceKit` (`fileManagerService.deleteToTrash` and `fileManagerService.getFileIcon`).

Pure OpenHarmony applications do not need this package: `new FilesPlugin()` already supports
`file-dialog`, `open-file`, and `reveal-in-dir` with zero `@hms.*` imports. Install this HAR only
on `"runtimeOS": "HarmonyOS"` builds that need system trash or HMS file-icon lookup.

## Install

```bash
ohpm install @ohos-rs/ability-plugin-files-hms
```

## Usage

Inject `HmsFilesProvider` into `FilesPlugin` in your `NativeAbility`:

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { FilesPlugin } from "@ohos-rs/ability-plugin-files";
import { HmsFilesProvider } from "@ohos-rs/ability-plugin-files-hms";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new FilesPlugin(new HmsFilesProvider()))];
}
```

You can also combine it with `autoCreateEmptyFile`:

```ts
new LazyPlugin(
  () =>
    new FilesPlugin({
      autoCreateEmptyFile: false,
      provider: new HmsFilesProvider(),
    }),
);
```

## Requirements

- Target `runtimeOS: "HarmonyOS"` with HMS SDK (`@kit.FileManagerServiceKit`).
- Runtime API 17+ and `SystemCapability.FileManagement.FileManagerService.Core`.
- Querying system file icons on some devices may require `ohos.permission.GET_FILE_ICON`.
- `deleteToTrash` applies to user-accessible public files, not app-sandbox paths (`/data/storage/...`).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
