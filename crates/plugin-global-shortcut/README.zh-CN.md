# openharmony-ability-plugin-global-shortcut

[English](README.md) | 简体中文

注册系统级快捷键，并通过 Rust 接收端消费按键触发事件。

## 契约

| 项目 | 值 |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-global-shortcut` |
| ArkTS HAR | `@ohos-rs/ability-plugin-global-shortcut` |
| 插件 ID | `ohos.global-shortcut` |
| 执行模式 | `AsyncBridge` / `invokeAsync` |
| 前置 context | `["ability"]` |

## 接入

在已有 `openharmony-ability` 应用中添加依赖，并在 `#[ability]` 初始化时注册 Rust facade：

```toml
[dependencies]
openharmony-ability-plugin-global-shortcut = "1.0.0-beta.3"
```

```rust
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_global_shortcut::GlobalShortcutBridgePlugin;

#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(GlobalShortcutBridgePlugin)
        .expect("register the plugin once");
}
```

应用还需安装对应 HAR，将 factory 合入已有 `NativeAbility.bridgePlugins`，保留 native module 和页面配置：

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { GlobalShortcutPlugin } from "@ohos-rs/ability-plugin-global-shortcut";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new GlobalShortcutPlugin())];
}
```

HAR 依赖和平台实现见 [ArkTS README](../../plugins/global-shortcut/README.zh-CN.md)。

## Rust 使用方式

在应用已有的 Rust executor/worker 中调用异步函数；不要在 N-API 主线程 `block_on` 等待桥接 future。

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_global_shortcut::GlobalShortcutExt;

async fn register_shortcut(app: &OpenHarmonyApp) -> Result<()> {
    let shortcuts = app.global_shortcut()?;
    let _events = shortcuts.event_receiver();
    // 普通方法用进程级单调计数器自动打代际；需要与本地快捷键表同一把锁采样时，
    // 改用 register_with_generation / unregister_with_generation /
    // unregister_all_with_generation（见下文“注册代际”）。
    shortcuts.register(1, &["Control".to_owned(), "Shift".to_owned()], "K").await?;
    shortcuts.unregister(1).await
}
```

| Rust API | action | 行为 |
| --- | --- | --- |
| `register / register_with_generation` | `register` | 按数值 ID 注册修饰键和主键组合；可选 `generation` 用于与后续移除操作排序。 |
| `unregister / unregister_with_generation` | `unregister` | 移除指定快捷键；`generation` 抬高该 ID 的水位。 |
| `unregister_all / unregister_all_with_generation` | `unregister-all` | 移除全部快捷键；`generation` 抬高全局水位。 |
| `event_receiver` | —（Rust channel） | 取得 ShortcutTriggeredEvent 接收端。 |

### 注册代际

注册是“发出即返回”：物理热键可能晚于之后到达的 unregister / unregister-all 才生效。因此请求可以携带可选 `generation`；ArkTS 侧会拒绝代际早于该快捷键 ID 最新已服务代际（或处于最近一次 unregister-all 水位及以下）的请求。该字段在线上是可选的，旧 facade 与旧 ArkTS HAR 均可继续工作（不带 `generation` 的请求保持原有行为）。普通方法用进程级单调计数器自动打代际；若需要把计数器**与本地快捷键表的变更放在同一把锁内采样**，改用 `*_with_generation` 变体——在锁外采样可能让两个操作的顺序与本地表相反，导致本地表认为注册仍有效、而插件已拒绝该注册。

## 行为与生命周期

- 修饰键使用 `Control`、`Shift`、`Alt`、`Super`，每个组合需要 1–2 个修饰键；主键须存在于 ArkTS 实现的键名表。
- API 14 以下注册和注销直接返回成功且不执行平台操作，不能仅凭 `Ok(())` 判断已安装系统快捷键。
- 在注册前取得 `event_receiver()`，在业务 worker 中消费接收端；每次触发包含 `Pressed` 和合成的 `Released` 事件。
- ArkTS 在销毁插件时注销全部热键。多个接收者会竞争消费 channel，不能把 clone 当成事件广播。

client 绑定创建时的 bridge session；session 关闭后重新从当前 app 获取。完整契约见 [Rust 源码](src/lib.rs) 及 [插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
