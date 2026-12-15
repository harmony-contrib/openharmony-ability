# @ohos-rs/ability-plugin-navigation

[English](README.md) | 简体中文

提供 HarmonyOS 移动端原生导航栏组件——底部标签栏与顶部导航栏，支持压栈窗口、路由栈与右侧操作按钮。

这是 [`openharmony-ability-plugin-navigation`](../../crates/plugin-navigation/README.zh-CN.md) 的 ArkTS 平台实现。

## Install

```bash
ohpm install @ohos-rs/ability-plugin-navigation
```

## 装配

在应用 `oh-package.json5` 中添加同版本依赖；仓库内部依赖继续使用 `workspace:*`：

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.7",
    "@ohos-rs/ability-plugin-navigation": "1.0.0-beta.7"
  }
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { NavigationPlugin } from "@ohos-rs/ability-plugin-navigation";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new NavigationPlugin())];
}
```

将 factory 合入已有 Ability，保留 native module 与页面配置。每个 session 创建新实例，不跨 Host 复用。Rust 侧还需在 `#[ability]` 中注册 `NavigationBridgePlugin`，完整示例见 [Rust facade README](../../crates/plugin-navigation/README.zh-CN.md)。

## Plugin 契约

| 字段 | 值 |
| --- | --- |
| `id` | `ohos.navigation` |
| `execution` | `async` |
| `requires` | `["ui-context"]` |

| Rust API | action | 行为 |
| --- | --- | --- |
| `NavigationClient::set_tabs` | `set-tabs` | 替换底部标签栏条目（支持可选 PNG 图标与角标）并设置当前选中索引。 |
| `NavigationClient::select_tab` | `select-tab` | 由程序切换当前选中标签索引，不回发 `tab-selected` 事件。 |
| `NavigationClient::set_tab_badge` | `set-tab-badge` | 更新或清空指定标签的角标文案。 |
| `NavigationClient::set_tab_title` | `set-tab-title` | 更新指定标签的标题。 |
| `NavigationClient::close_tabs` | `close-tabs` | 清空并隐藏底部标签栏，同时释放已解码的图标 `PixelMap`。 |
| `NavigationClient::set_bar_items` | `set-bar-items` | 替换指定窗口顶部导航栏右侧的操作按钮。 |
| `NavigationClient::set_stack` | `set-stack` | 同步指定窗口的路由页面栈以及根页面是否显示顶部导航栏。 |
| `NavigationClient::push_window` | `push-window` | 在当前根窗口的导航栈上压入子窗口并展示返回按钮。 |
| `NavigationClient::pop_window` | `pop-window` | 从导航栈中弹出指定子窗口（及其上方的子窗口）。 |

| 入站事件 | Request → Response | 触发时机 |
| --- | --- | --- |
| `tab-selected` | `ohos.navigation.TabSelectedEvent` → `ohos.navigation.EventAcknowledgement` | 用户点击切换到另一个底部标签。 |
| `window-popped` | `ohos.navigation.WindowPoppedEvent` → `ohos.navigation.EventAcknowledgement` | 点击顶部返回按钮或系统返回键弹出已压栈的子窗口。 |
| `stack-popped` | `ohos.navigation.StackPoppedEvent` → `ohos.navigation.EventAcknowledgement` | 点击顶部返回按钮或系统返回键从路由栈弹出最上层页面。 |
| `bar-item-clicked` | `ohos.navigation.BarItemClickedEvent` → `ohos.navigation.EventAcknowledgement` | 用户点击顶部导航栏右侧的操作按钮。 |

业务通过 Rust facade 调用，Host 分发具名 N-API 请求和响应；平台对象与 `image.PixelMap` 留在 ArkTS。

## 运行限制

- `NavigationPlugin` 在 `onInstall` 时向当前宿主窗口的 `NavigationSlot` 注册表挂载 `NavigationTopBarComponent` 和 `NavigationBottomTabBarComponent`（由 `MainPage` 中的 `NavigationTopSlotHost` / `NavigationBottomSlotHost` 承接），core HAR 不反向依赖本插件。
- 系统返回键与顶部返回按钮会优先弹出已压栈的子窗口，其次弹出当前窗口的路由栈页面。
- 顶部栏与底部栏监听 `avoidAreaChange`（`TYPE_SYSTEM` 和 `TYPE_NAVIGATION_INDICATOR`），仅补偿与系统栏实际重叠的安全区高度。
- 可选 PNG 图标字节（`iconPng`）在 ArkTS 侧解码为 `image.PixelMap`，并在条目替换、关闭或 `onDispose` 时释放。
- 入站 UI 事件通过 `invokeNativeSync` 同步路由到 Rust 侧当前 `NavigationBridgePlugin` 实例的通道（通过 `NavigationClient::set_event_sender` / `subscribe_events` 订阅），请在工作线程中消费该 receiver，避免阻塞主线程。

当前实现见 [插件源码](src/main/ets/NavigationPlugin.ets)，完整规范见 [插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
