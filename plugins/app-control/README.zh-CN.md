# @ohos-rs/ability-plugin-app-control

[English](README.md) | 简体中文

这是应用进程控制的 ArkTS HAR，对应 Rust crate
`openharmony-ability-plugin-app-control`。它实现主线程同步的 `terminate`（在下一个事件循环
tick 通过 `AbilityContext.terminateSelf()` 请求优雅结束 Ability；传入的退出码仅作参考、只写日志，
因为 OHOS 的 Ability 终止没有进程退出码通道）、`restart`（`ApplicationContext.restartApp(want)`
重启到调用方 Ability）、`set-color-mode`、`hide-ability` 和 `show-ability`。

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
| 支持 action | `restart`、`terminate`、`set-color-mode`、`hide-ability`、`show-ability` |
| request → response | `ohos.app_control.TerminateRequest { code }` → `TerminateResponse { accepted }`；`RestartRequest {}` → `RestartResponse { accepted }`；`SetColorModeRequest { colorMode, requestId? }` → `SetColorModeResponse { accepted }`；`HideAbilityRequest {}`；`ShowAbilityRequest {}` |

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
- 该 HAR 不提供业务层的“确认退出” UI；确认、保存状态和风险提示必须由业务在调用 Rust facade 前完成。
- request/response 是具名 N-API object，禁止 JSON transport。

更多主线程同步约束与验收标准见
[插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
