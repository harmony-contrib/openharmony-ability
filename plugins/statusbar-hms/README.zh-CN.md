# @ohos-rs/ability-plugin-statusbar-hms

[English](README.md) | 简体中文

[`@ohos-rs/ability-plugin-statusbar`](../statusbar/README.zh-CN.md) 的 HarmonyOS HMS 伴生 Provider 包。
它导出 `HmsStatusbarProvider`，基于 `@kit.DeskTopExtensionKit`（`statusBarManager`）实现
`StatusbarPlatformProvider`。

纯 OpenHarmony 应用无需安装本包，可零 `@hms.*` 导入地编译使用 `@ohos-rs/ability-plugin-statusbar`
（保留 `execute-predefined` 能力并支持注入自定义 `StatusbarPlatformProvider`）。仅在
`"runtimeOS": "HarmonyOS"` 且需要桌面状态栏托盘时安装本包。

## 安装

```bash
ohpm install @ohos-rs/ability-plugin-statusbar-hms
```

## 使用方式

在 `NativeAbility` 中将 `HmsStatusbarProvider` 注入 `StatusbarPlugin`：

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { StatusbarPlugin } from "@ohos-rs/ability-plugin-statusbar";
import { HmsStatusbarProvider } from "@ohos-rs/ability-plugin-statusbar-hms";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new StatusbarPlugin(new HmsStatusbarProvider()))];
}
```

## 运行要求

- 构建目标为 `runtimeOS: "HarmonyOS"` 并提供 HMS SDK（`@kit.DeskTopExtensionKit`）。
- 运行设备需支持 `SystemCapability.PCService.StatusBarManager`；`add-items` 与 `remove` 需 API 14+
  （API 26+ 会在分配图标前调用 `isStatusBarCapabilitySupported` 校验）。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
