# openharmony-ability-plugin-navigation

[English](README.md) | 简体中文

通过 Ability 桥接驱动 HarmonyOS 移动端原生导航栏组件——底部标签栏与顶部导航栏，支持压栈窗口、路由栈与右侧操作按钮。

## 契约

| 项目 | 值 |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-navigation` |
| ArkTS HAR | `@ohos-rs/ability-plugin-navigation` |
| 插件 ID | `ohos.navigation` |
| 执行模式 | `AsyncBridge` / `invokeAsync` |
| 前置 context | `["ui-context"]` |

## 接入

在已有 `openharmony-ability` 应用中添加依赖，并在 `#[ability]` 初始化时注册 Rust facade：

```toml
[dependencies]
openharmony-ability-plugin-navigation = "1.0.0-beta.7"
```

```rust
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_navigation::NavigationBridgePlugin;

#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(NavigationBridgePlugin::new())
        .expect("register the plugin once");
}
```

应用还需安装对应 HAR，将 factory 合入已有 `NativeAbility.bridgePlugins`，保留 native module 和页面配置：

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { NavigationPlugin } from "@ohos-rs/ability-plugin-navigation";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new NavigationPlugin())];
}
```

HAR 依赖和平台实现见 [ArkTS README](../../plugins/navigation/README.zh-CN.md)。

## Rust 使用方式

在应用已有的 Rust executor/worker 中调用异步函数；不要在 N-API 主线程 `block_on` 等待桥接 future。

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_navigation::{
    NavigationEvent, NavigationExt, NavigationSetTabsRequest, NavigationTabItem,
};

async fn setup_tabs(app: &OpenHarmonyApp) -> Result<()> {
    let client = app.navigation()?;
    let rx = client.subscribe_events()?;
    client
        .set_tabs(NavigationSetTabsRequest {
            window_id: 0,
            tabs: vec![
                NavigationTabItem {
                    title: "首页".into(),
                    symbol: Some("house".into()),
                    icon_png: None,
                    badge: None,
                    window_id: 1,
                },
                NavigationTabItem {
                    title: "设置".into(),
                    symbol: Some("gear".into()),
                    icon_png: None,
                    badge: Some("2".into()),
                    window_id: 2,
                },
            ],
            selected: 0,
        })
        .await?;

    if let Ok(event) = rx.try_recv() {
        match event {
            NavigationEvent::TabSelected(_)
            | NavigationEvent::WindowPopped(_)
            | NavigationEvent::StackPopped(_)
            | NavigationEvent::BarItemClicked(_) => {}
        }
    }
    Ok(())
}
```

| Rust API | action | 行为 |
| --- | --- | --- |
| `NavigationClient::set_tabs` | `set-tabs` | 替换底部标签栏条目并设置当前选中索引。 |
| `NavigationClient::select_tab` | `select-tab` | 切换当前选中标签索引，不回发 `tab-selected` 事件。 |
| `NavigationClient::set_tab_badge` | `set-tab-badge` | 更新或清空指定标签的角标文案。 |
| `NavigationClient::set_tab_title` | `set-tab-title` | 更新指定标签的标题。 |
| `NavigationClient::close_tabs` | `close-tabs` | 清空并隐藏底部标签栏。 |
| `NavigationClient::set_bar_items` | `set-bar-items` | 替换指定窗口顶部导航栏右侧的操作按钮。 |
| `NavigationClient::set_stack` | `set-stack` | 同步指定窗口的路由页面栈及根导航栏显示状态。 |
| `NavigationClient::push_window` | `push-window` | 在当前根窗口导航栈上压入子窗口。 |
| `NavigationClient::pop_window` | `pop-window` | 从导航栈中弹出指定子窗口（及其上方的子窗口）。 |

## 行为与生命周期

- 通过 `app.navigation()?`（`NavigationExt`）、`NavigationClient::new(app)?` 或 `NavigationClient::from_bridge(bridge)` 创建 client。
- Rust 侧会在跨桥前校验 `set_tabs` 的 `tabs` 非空且 `selected` 不越界，`select_tab`、`set_tab_badge` 和 `set_tab_title` 会拒绝负数索引。
- 入站 UI 事件（`tab-selected`、`window-popped`、`stack-popped`、`bar-item-clicked`）在 `NavigationBridgePlugin::on_main_thread_event` 同步解码并投递到当前 `NavigationBridgePlugin` 实例的事件通道（通过 `NavigationClient::set_event_sender` 或 `NavigationClient::subscribe_events` 订阅，`AbilityDestroyed` 时清空）；请在工作线程消费，切勿阻塞 N-API 主线程。
- ArkTS 侧负责 `NavigationTopBarComponent` 与 `NavigationBottomTabBarComponent` 渲染、安全区避让、系统返回键拦截以及解码后的 `image.PixelMap` 生命周期释放。

client 绑定创建时的 bridge session；session 关闭后重新从当前 app 获取。完整契约见 [Rust 源码](src/lib.rs) 及 [插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
