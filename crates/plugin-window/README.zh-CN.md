# openharmony-ability-plugin-window

[English](README.md) | 简体中文

`openharmony-ability-plugin-window` 是窗口能力的异步 Rust facade，对应 ArkTS HAR
`@ohos-rs/ability-plugin-window`。它用于查询当前 `DefaultXComponent` 所在窗口的避让区，并控制已托管的
OS 窗口（`windowId = 0` 路由到当前组件窗口，`windowId > 0` 路由到由
`openharmony_ability::window::create_os_window` 创建并由 `WindowManager` 托管的窗口）。

## 契约

| 项目 | 值 |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-window` |
| ArkTS HAR | `@ohos-rs/ability-plugin-window` |
| 插件 ID | `ohos.window` |
| 执行模式 | 异步：`AsyncBridge` / `invokeAsync` |
| 前置 context | `ui-context` |
| 查询 action | `get-avoid-area`、`is-maximized`、`is-minimized` |
| 窗口 action | 装饰/背景/阴影/隐私/`set-input-region`、焦点、移动/缩放/`set-bounds-on-display`、最小化/最大化/恢复/还原/显示/销毁 |

`AvoidArea` 保留 `visible` 以及 `left_rect`、`top_rect`、`right_rect`、`bottom_rect` 四个矩形；迁移旧
helper 时不得只保留其中一部分。所有 request/response 都是具名 N-API object，不使用 JSON。

## 接入

```rust
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_window::WindowBridgePlugin;

#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(WindowBridgePlugin)
        .expect("window facade must be registered once");
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { WindowPlugin } from "@ohos-rs/ability-plugin-window";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new WindowPlugin())];
}
```

## Rust 使用方式

```rust
use openharmony_ability::{AvoidAreaType, OpenHarmonyApp};
use openharmony_ability_plugin_window::WindowExt;
use napi_ohos::Result;

async fn inspect_and_move(app: &OpenHarmonyApp, window_id: i64) -> Result<()> {
    let window = app.window()?;
    let area = window.query_avoid_area(AvoidAreaType::Keyboard).await?;
    window.move_window_to(window_id, 120, 120).await?;
    println!("keyboard inset: {}", area.bottom_rect.height);
    Ok(())
}
```

## 调用与生命周期

- `WindowClient` 只保存 worker-safe `BridgeRuntime`，平台 `Window` 始终留在 ArkTS。
- 窗口创建统一通过 `openharmony_ability::window::create_os_window`（`OpenHarmonyApp::create_os_window`）完成；`windowId = 0` 始终指向当前组件的实际 `Window`，`windowId > 0` 始终指向 `WindowManager` 托管窗口。
- `ui-context` 未就绪时异步调用由 Host 的 context gate 管理；调用取消或 session 销毁后不会发布过期
  结果。
- 非销毁操作对未知、关闭中或已销毁的 window id 会确定性失败；`destroy-window` 对关闭中或已销毁的子窗口保持幂等（仍拒绝 `windowId = 0` 和不可关闭窗口），以确保 `WindowCloseRequested` 清理流程正常完成。
- ArkTS 使用 `context.getWindow()` 查询当前 component 的实际窗口，因此主窗口和 sub window 组件会
  分别得到自己的避让区。

完整规则见[插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。

## Toolkit contract additions

`show-prompt-choice` 在指定窗口的提示框中显示真正的 ArkUI 复选框，同时返回按钮索引和勾选状态。使用独立具名契约，与旧提示框兼容；取消或插件销毁关闭对话框并清理回调。
