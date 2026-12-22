# @ohos-rs/ability-plugin-window

[English](README.md) | 简体中文

这是 `openharmony-ability-plugin-window` 的 ArkTS HAR。插件在当前 Host 所绑定
`DefaultXComponent` 的实际窗口上查询避让区，并通过异步平台 API 控制已托管的 OS 窗口（`windowId === 0` 路由到当前组件窗口，`windowId > 0` 路由到 `WindowManager` 托管窗口）；实现不读取 native module 名称。

## Install

```bash
ohpm install @ohos-rs/ability-plugin-window
```

## 装配

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.3",
    "@ohos-rs/ability-plugin-window": "1.0.0-beta.3"
  }
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { WindowPlugin } from "@ohos-rs/ability-plugin-window";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new WindowPlugin())];
}
```

## Plugin 契约

| 字段 | 值 |
| --- | --- |
| `id` | `ohos.window` |
| `execution` | `async` |
| `requires` | `["ui-context"]` |
| 查询 action | `get-avoid-area`、`is-maximized`、`is-minimized` |
| 窗口 action | 装饰/背景/阴影/隐私/`set-input-region`、焦点、移动/缩放/`set-bounds-on-display`、最小化/最大化/恢复/还原/显示/销毁 |

`get-avoid-area` 返回完整的 `{ visible, leftRect, topRect, rightRect, bottomRect }`。窗口创建统一由
`openharmony_ability::window::create_os_window` 完成；`windowId === 0` 路由到当前组件窗口，`windowId > 0` 路由到 `WindowManager` 托管窗口。

## 运行限制

- 当前 Host 的 `DefaultXComponent` 注入 UIContext 后插件才满足 requirements；异步调用由 Host 等待
  context 或响应取消。
- 单一窗口 ID 模型：`windowId === 0` 始终解析 `context.getWindow()`，`windowId > 0` 始终解析 `WindowManager` 托管窗口（`FloatPage` 或 `NativeWindowAbility`）。
- `context.getWindow()` 始终解析该 component 的实际窗口，不会把 Ability 主窗口广播给 sub-window
  component。
- request/response typeName 必须精确匹配；不支持 JSON 或动态兼容层。

Rust 侧注册和调用示例见[Rust facade README](../../crates/plugin-window/README.zh-CN.md)，完整规则见
[插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。

## Toolkit contract additions

`show-prompt-choice` 在指定窗口的提示框中显示真正的 ArkUI 复选框，同时返回按钮索引和勾选状态。使用独立具名契约，与旧提示框兼容；取消或插件销毁关闭对话框并清理回调。

### 指定显示器的窗口几何

`get-geometry-on-display` 返回窗口所属显示器 ID，以及该显示器内的物理像素外框和
可绘制内容矩形，包含系统缩放后的实际几何。`set-bounds-on-display` 在指定显示器上
移动和调整浮动窗口大小（API 15+）；目标不存在时明确拒绝。隐藏独立窗口保存创建
参数，不因此前台启动；系统窗口模式和位置限制仍适用。旧 `move-to` 坐标语义保持不变。
