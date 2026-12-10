# openharmony-ability-plugin-app-control

[English](README.md) | 简体中文

`openharmony-ability-plugin-app-control` 提供应用进程控制的 Rust facade。下文以 `terminate` 为例：它请求优雅结束 Ability，传入的退出码仅作参考。它与 ArkTS HAR `@ohos-rs/ability-plugin-app-control` 成对使用，并且是严格的主线程同步插件。

## 契约

| 项目 | 值 |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-app-control` |
| ArkTS HAR | `@ohos-rs/ability-plugin-app-control` |
| 插件 ID | `ohos.app-control` |
| 执行模式 | 主线程同步：`MainThreadSyncBridge` / `invokeSync` |
| 前置 context | `ability` |
| action | `terminate`、`restart`、`hide-ability`、`show-ability`、`set-color-mode`（同步）；`start-ui-ability`（同步派发，异步 facade） |
| request → response | `ohos.app_control.TerminateRequest { code }` → `ohos.app_control.TerminateResponse { accepted }`；`ohos.app_control.RestartRequest {}` → `ohos.app_control.RestartResponse { accepted }`；`ohos.app_control.SetColorModeRequest { colorMode }`；`ohos.app_control.HideAbilityRequest {}`；`ohos.app_control.ShowAbilityRequest {}`；`ohos.app_control.StartUiAbilityRequest { window_id, label, url, transparent, width?, height?, left?, top? }` → `ohos.app_control.StartUiAbilityResponse { accepted }` |

## 接入

Rust facade 和 ArkTS factory 都必须在应用启动期装配：

```rust
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_app_control::AppControlBridgePlugin;

#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(AppControlBridgePlugin)
        .expect("app-control facade must be registered once");
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { AppControlPlugin } from "@ohos-rs/ability-plugin-app-control";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new AppControlPlugin())];
}
```

同时在应用 `oh-package.json5` 添加 `@ohos-rs/ability-plugin-app-control`。HAR 的具体依赖和 plugin 说明见
[ArkTS README](../../plugins/app-control/README.zh-CN.md)。

## Rust 使用方式

`AppControlExt::terminate` 只能在导出的 N-API callback 中调用，并且必须传入该 callback 当前持有的
`Env`：

```rust
use napi_ohos::{Env, Result};
use openharmony_ability_plugin_app_control::AppControlExt;

#[napi]
pub fn terminate_application(env: Env, code: i32) -> Result<()> {
    current_app()?.terminate(&env, code)
}
```

`current_app()` 代表应用在 `#[ability]` 初始化时保存并按需读取的 `OpenHarmonyApp`。示例重点是 `Env`
只能来自当前 N-API callback，不能缓存、clone 或跨线程转移。

## worker 线程可用的 restart

`AppControlExt::app_control` 返回绑定到创建时活跃 bridge session 的 `AppControlClient`。与需要 `Env`
的方法不同，它可以跨 `.await` 在 Rust worker 上持有：`AppControlClient::restart` 通过
`BridgeRuntime::call_sync_from_worker` 分发 `restart` action，ArkTS 处理函数仍在 N-API 主线程同步执行。
这是已移除的 `ohos.process` 异步 facade 的替代路径；bridge session 关闭后须重新获取 client。

```rust
use openharmony_ability_plugin_app_control::AppControlExt;

current_app()?.app_control()?.restart().await?;
```

`Ok(())` 只表示平台已接受重启请求，不表示进程已完成重启：ArkTS 处理函数同步调用
`ApplicationContext.restartApp`，平台在该调用中报告的错误（目标无效、Ability 不在 UI 顶层 —
16000053，或距上次重启不足 3 秒 — 16000064）会作为 `Err` 返回。重启被接受后系统就会回收进程，
调用后不应再执行其它工作。

### 从已移除的 `ohos.process` 插件迁移

| | `ohos.process`（已移除） | `ohos.app-control`（替代） |
| --- | --- | --- |
| Rust API | `ProcessExt::process()?.restart() -> Result<i32>` | `AppControlExt::app_control()?.restart().await -> Result<()>`（worker 线程）；`AppControlExt::restart_application(env)`（主线程） |
| 成功 | `Ok(0)` | `Ok(())` |
| 失败 | 负的 code（`-2`） | `Err`（平台报告的重启失败；见上） |
| 目标 | 通过 `appRecovery.restartApp()` 重启整个应用 | 由 `bundleName`/`moduleName`/`abilityName` 构造的 `Want` 指向调用方 Ability；该 Ability 须处于前台 |
| 配置 | `module.json5` 目标 Ability 需 `recoverable: true`，插件还会调用 `appRecovery.enableAppRecovery(...)` | 不需要 `recoverable` 配置，也不调用 `enableAppRecovery`；不走故障恢复 |
| 线程 | `AsyncBridge`，任意线程可调 | `MainThreadSyncBridge`；worker-safe client 拒绝主线程调用，主线程使用需要 `Env` 的方法 |

迁移时从 `Cargo.toml` 和 `oh-package.json5` 删除
`openharmony-ability-plugin-process` / `@ohos-rs/ability-plugin-process`，从 `#[ability]` 初始化中
去掉 `ProcessBridgePlugin`、从 `bridgePlugins` 中删除 `ProcessPlugin`，并确保已装配
`AppControlBridgePlugin` / `AppControlPlugin`。

## 线程与生命周期限制

- 需要 `Env` 的方法是同步 API：禁止在 Rust worker、`async` future、`spawn` 任务或 `block_on` 中调用；
  只有 `AppControlClient::restart` 可在 worker 线程使用。

## 派生 UIAbility 窗口

`start_ui_ability` 为调用方的窗口 id 派发一个新的 UIAbility 实例。该 id 必须由宿主预分配，并在调用
前登记到 pending 窗口注册表；启动结果通过 `register_ui_ability_stage` 握手观察，而不是该函数的返回
值：

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_app_control::start_ui_ability;

async fn spawn_secondary_window(app: &OpenHarmonyApp, window_id: i64) -> Result<()> {
    start_ui_ability(
        app,
        window_id,
        "secondary".into(),
        "https://example.com".into(),
        false,
        Some((900, 640)),   // 窗口内容尺寸，物理像素；None 保持系统默认
        Some((120, 80)),    // 窗口位置，物理像素；None 保持系统默认
    )
    .await
}
```

与同步的 `AppControlExt` 方法不同，该 facade 是 `async` 的，必须在 N-API 主线程之外 await（例如
tao 的 `BridgeExecutor` worker）；`call_sync_from_worker` 会直接拒绝主线程调用以避免自死锁。
`Ok(())` 只表示 ArkTS 已校验载荷并排队 `startAbility`；若平台随后拒绝该 want，插件会发送
`ui-ability-start-failed` 反向事件，回滚 pending 窗口与 label 注册表。

## 反向事件

插件在 N-API 主线程上通过 `BridgeMainThreadEvent` 处理两个 ArkTS → Rust 事件：

| 事件 | 载荷 | 用途 |
| --- | --- | --- |
| `ui-ability-start-failed` | `ohos.app_control.UiAbilityStartFailedEvent { window_id, label? }` | 延迟 `startAbility` 失败：恢复被顶替的 label 绑定，并回滚该 id 的 pending 握手条目。 |
| `set-color-mode-completed` | `ohos.app_control.SetColorModeCompletedEvent { success, code, message }` | 延迟 `setColorMode` 已完成，回填带外颜色模式结果。 |

## 线程与生命周期限制

- 需要 `Env` 的方法是同步 API：禁止在 Rust worker、`async` future、`spawn` 任务或 `block_on` 中调用；
  只有 `AppControlClient::restart` 与 `start_ui_ability` 可在 worker 线程使用；后者还必须在
  N-API 主线程之外 await。
- `BridgeMainThread` 会校验活跃 N-API environment；bridge transport 在 native module session 初始化时
  建立，不依赖 `DefaultXComponent`。若 Ability context 未就绪、session 已关闭或 `Env` 不匹配，调用会
  立即报错。
- ArkTS 把 `AbilityContext.terminateSelf()` 推迟到下一个事件循环 tick，让 bridge 应答先返回；这里刻意不使用同步的 `process.ProcessManager.exit(code)`，因为 appspawn 会把它转换成 SIGABRT。终止被排入后不应再依赖后续业务逻辑，并且其他 UIAbility 实例仍可能让进程继续运行。
- `accepted = false` 会被 Rust facade 转换为错误，不能静默忽略。

## 开发约束

`terminate` 的 request/response 都是具名 N-API object，不允许 JSON 或 Promise 包装。若未来新增控制能力，
必须仍使用 `MainThreadSyncBridge`（仅当平台要求立即决定）或单独定义异步插件 action；不能把同步 API
伪装成异步后再阻塞等待。

完整规范见 [插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
