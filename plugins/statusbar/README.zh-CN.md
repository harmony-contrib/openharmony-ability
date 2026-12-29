# @ohos-rs/ability-plugin-statusbar

[English](README.md) | 简体中文

管理桌面系统状态栏（托盘）项、图标、菜单、提示和预定义动作，并转发点击事件。

这是 [`openharmony-ability-plugin-statusbar`](../../crates/plugin-statusbar/README.zh-CN.md) 的纯 OpenHarmony ArkTS 实现（零 `@hms.*` 导入）。系统托盘操作委托给注入的 `StatusbarPlatformProvider`（默认 `UnsupportedStatusbarPlatformProvider`；`execute-predefined` 无需 HMS 即可运行）。在 HarmonyOS 上可安装 `@ohos-rs/ability-plugin-statusbar-hms` 并注入 `new HmsStatusbarProvider()`。

## Install

```bash
ohpm install @ohos-rs/ability-plugin-statusbar
```

## 装配

在应用 `oh-package.json5` 中添加同版本依赖；仓库内部依赖继续使用 `workspace:*`：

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

在纯 OpenHarmony 目标上（不安装 `@ohos-rs/ability-plugin-statusbar-hms`），可直接 `new StatusbarPlugin()` 或注入自定义 `StatusbarPlatformProvider`。未注入 Provider 时，`execute-predefined` 照常可用，托盘增删改操作会返回确定的 `Unsupported` 错误。

将 factory 合入已有 Ability，保留 native module 与页面配置。每个 session 创建新实例，不跨 Host 复用。Rust 侧还需在 `#[ability]` 中注册 `StatusBarBridgePlugin`，完整示例见 [Rust facade README](../../crates/plugin-statusbar/README.zh-CN.md)。

## Plugin 契约

| 字段 | 值 |
| --- | --- |
| `id` | `ohos.statusbar` |
| `execution` | `async` |
| `requires` | `["ability"]` |

| Rust API | action | 行为 |
| --- | --- | --- |
| `add / remove` | `add-items / remove` | 添加（携带结构化菜单组）或移除状态栏项。仅 API 14+：更低版本上等待中的 `AsyncCallback` 重载永不回调，插件对这些 action 立即报错而不是挂起。 |
| `update_icon / update_menu / update_tips` | `update-icon / update-menu-items / update-tips` | 更新图标、结构化菜单组或提示。 |
| `execute_predefined` | `execute-predefined` | 执行托盘菜单的预定义动作。 |

业务通过 Rust facade 调用，Host 分发具名 N-API 请求和响应；平台对象留在 ArkTS。

## 运行限制

- 需要先用 `add(StatusBarAddRequest)` 创建状态栏项再更新。图标按正方形 RGBA 像素传入，可分别提供白色和黑色变体。
- 托盘增删改操作需要注入 `StatusbarPlatformProvider`，例如 HarmonyOS 上来自 `@ohos-rs/ability-plugin-statusbar-hms` 的 `HmsStatusbarProvider`（依赖桌面/2in1 设备的 `DeskTopExtensionKit.statusBarManager`）。未注入时默认 `UnsupportedStatusbarPlatformProvider` 返回确定的 `Unsupported` 错误，但 `execute-predefined` 仍可正常工作。
- 通过 `StatusBarClient::set_event_sender` 或 `StatusBarClient::subscribe_events` 订阅图标与菜单点击事件（`StatusBarEvent`）；sender 归属当前 `StatusBarBridgePlugin` 实例，并在 `AbilityDestroyed` 时清空。
- Rust crate 和 ArkTS HAR 都依赖 menu 包共享菜单行为；如还要使用独立窗口菜单能力，另行注册 menu 插件。
- 平台添加、移除和资源处理留在 ArkTS，不能在 Rust 中保存状态栏平台对象。

当前实现见 [插件源码](src/main/ets/StatusbarPlugin.ets)，完整规范见 [插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
