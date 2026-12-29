# @ohos-rs/ability-plugin-files-hms

[English](README.md) | 简体中文

[`@ohos-rs/ability-plugin-files`](../files/README.zh-CN.md) 的 HarmonyOS HMS 伴生 Provider 包。
它导出 `HmsFilesProvider`，基于 `@kit.FileManagerServiceKit`（`fileManagerService.deleteToTrash`
与 `fileManagerService.getFileIcon`）实现 `FilesPlatformProvider`。

纯 OpenHarmony 应用无需安装本包：`new FilesPlugin()` 在零 `@hms.*` 导入的前提下即可完整使用
`file-dialog`、`open-file` 与 `reveal-in-dir`。仅在 `"runtimeOS": "HarmonyOS"` 且需要系统回收站或
HMS 文件图标查询时安装此伴生包。

## 安装

```bash
ohpm install @ohos-rs/ability-plugin-files-hms
```

## 使用方式

在 `NativeAbility` 中将 `HmsFilesProvider` 注入 `FilesPlugin`：

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { FilesPlugin } from "@ohos-rs/ability-plugin-files";
import { HmsFilesProvider } from "@ohos-rs/ability-plugin-files-hms";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new FilesPlugin(new HmsFilesProvider()))];
}
```

也可与 `autoCreateEmptyFile` 选项一起传入：

```ts
new LazyPlugin(
  () =>
    new FilesPlugin({
      autoCreateEmptyFile: false,
      provider: new HmsFilesProvider(),
    }),
);
```

## 运行要求

- 构建目标为 `runtimeOS: "HarmonyOS"` 并提供 HMS SDK（`@kit.FileManagerServiceKit`）。
- 运行时需 API 17+ 且设备具备 `SystemCapability.FileManagement.FileManagerService.Core`。
- 部分设备上查询系统文件图标可能需要声明 `ohos.permission.GET_FILE_ICON`。
- `deleteToTrash` 仅适用于用户可访问的公共目录文件，不支持应用沙箱路径（`/data/storage/...`）。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
