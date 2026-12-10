# @ohos-rs/ability-plugin-app-control

[English](README.md) | 简体中文

这是应用进程控制的 ArkTS HAR，对应 Rust crate
`openharmony-ability-plugin-app-control`。它实现主线程同步的 `terminate`（在下一个事件循环
tick 通过 `AbilityContext.terminateSelf()` 请求优雅结束 Ability；传入的退出码仅作参考、只写日志，
因为 OHOS 的 Ability 终止没有进程退出码通道）、`restart`（`ApplicationContext.restartApp(want)`
重启到调用方 Ability）、`set-color-mode`、`hide-ability`、`show-ability` 和 `start-ui-ability`。

## Install

```bash
ohpm install @ohos-rs/ability-plugin-app-control
```

## 装配

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.3",
    "@ohos-rs/ability-plugin-app-control": "1.0.0-beta.3"
  }
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { AppControlPlugin } from "@ohos-rs/ability-plugin-app-control";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new AppControlPlugin())];
}
```

Rust 必须同时注册 `AppControlBridgePlugin`，并只在当前 N-API callback 的 `Env` 中调用
`AppControlExt::terminate`。完整 Rust 用法见
[Rust facade README](../../crates/plugin-app-control/README.zh-CN.md)。

## Plugin 契约

| 字段 | 值 |
| --- | --- |
| `id` | `ohos.app-control` |
| `execution` | `sync-main-thread` |
| `requires` | `["ability"]` |
| 支持 action | `terminate`、`restart`、`set-color-mode`、`hide-ability`、`show-ability`、`start-ui-ability` |
| request → response | `ohos.app_control.TerminateRequest { code }` → `ohos.app_control.TerminateResponse { accepted }`；`ohos.app_control.RestartRequest {}` → `ohos.app_control.RestartResponse { accepted }`；`ohos.app_control.SetColorModeRequest { colorMode }`；`ohos.app_control.HideAbilityRequest {}`；`ohos.app_control.ShowAbilityRequest {}`；`ohos.app_control.StartUiAbilityRequest { windowId, label, url, transparent, width?, height?, left?, top? }` → `ohos.app_control.StartUiAbilityResponse { accepted }` |

`restart` 对调用方 Ability 同步调用 `ApplicationContext.restartApp(want)` 并立即返回 `accepted`；
平台在该调用中报告的错误（如 Ability 不在 UI 顶层 — 16000053，或距上次重启不足 3 秒 — 16000064）
会直接失败本次请求。此路径不要求 `recoverable: true` 配置，也不调用
`appRecovery.enableAppRecovery`。

该 plugin 的 `invokeSync` 不能返回 Promise、不能 `await`，也不能等待 context。Host 在 Ability 未就绪、
plugin 未安装或调用方走错异步入口时立即报错。

## 行为与安全边界

- `code` 必须是整数；类型或 action 不匹配直接抛错。
- `terminate` 只是请求而非保证：调用在终止被排入事件循环后即返回，其他 UIAbility 实例仍存活时进程会继续运行。调用方不得假设后续 UI 或 Rust 逻辑仍会运行。
- 这里刻意不使用同步的 `process.ProcessManager.exit(code)`：appspawn 会把它转换成 SIGABRT，导致每次调用都留下 cppcrash 记录。
- `restart` 是“发出即返回”：只表示平台已接受请求，不表示重启完成，也不会触发 `onDestroy`；
  同步 `restartApp` 调用报告的平台错误会直接使请求失败。
- `start-ui-ability` 校验宿主预分配的正整数 `windowId`、非空 `label`、字符串 `url`、布尔
  `transparent` 和可选的整数几何（`width`/`height` 必须为正，`left`/`top` 可为负以支持多显示器），
  然后在下一个事件循环 tick 调用 `context.startAbility`：在 N-API callback 内同步调用会丢失
  `want.parameters`。want 参数全部以字符串形式经 `openharmony.ability.*` 传递（`windowId`、
  `windowLabel`、`windowUrl`、`transparent`），因为 AMS 跨 binder 会重新解析标量类型；可选几何
  通过 `StartOptions`（`windowWidth`/`windowHeight`/`windowLeft`/`windowTop`，物理像素）转发。
- `start-ui-ability` 的 `accepted = true` 只表示“已派发”，不代表实例已创建：Rust 调用方通过
  `register_ui_ability_stage` 握手观察启动结果。若 `startAbility` 在响应返回后失败，延迟 catch 会
  上报 `ui-ability-start-failed`（`ohos.app_control.UiAbilityStartFailedEvent { windowId, label? }`），
  由 Rust 回滚 pending 窗口与 label 注册表，避免 id 永久挂起。
- `set-color-mode` 同样延迟到下一 tick；其结果经
  `set-color-mode-completed`（`ohos.app_control.SetColorModeCompletedEvent { success, code, message }`）单独上报。
- 该 HAR 不提供业务层的“确认退出” UI；确认、保存状态和风险提示必须由业务在调用 Rust facade 前完成。
- request/response 是具名 N-API object，禁止 JSON transport。

更多主线程同步约束与验收标准见
[插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
