# @ohos-rs/ability-plugin-updater-hms

[English](README.md) | 简体中文

[`@ohos-rs/ability-plugin-updater`](../updater/README.zh-CN.md) 的 HarmonyOS HMS 伴生 Provider 包。
它导出 `HmsUpdaterProvider`，基于 `@kit.AppGalleryKit`（`updateManager.checkAppUpdate` 与
`updateManager.showUpdateDialog`）实现 `UpdaterPlatformProvider`。

纯 OpenHarmony 应用可零 `@hms.*` 导入地使用 `@ohos-rs/ability-plugin-updater`，并注入任意自定义
`UpdaterPlatformProvider`（例如企业内网更新服务）。仅在 `"runtimeOS": "HarmonyOS"` 且通过华为应用市场分发时安装本包。

## 安装

```bash
ohpm install @ohos-rs/ability-plugin-updater-hms
```

## 使用方式

在 `NativeAbility` 中将 `HmsUpdaterProvider` 注入 `UpdaterPlugin`：

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { UpdaterPlugin } from "@ohos-rs/ability-plugin-updater";
import { HmsUpdaterProvider } from "@ohos-rs/ability-plugin-updater-hms";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new UpdaterPlugin(new HmsUpdaterProvider()))];
}
```

## 运行要求

- 构建目标为 `runtimeOS: "HarmonyOS"` 并提供 HMS SDK（`@kit.AppGalleryKit`）。
- 运行设备需支持 `SystemCapability.AppGalleryService.Distribution.Update`，且应用满足华为应用市场分发与更新服务配置要求。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
