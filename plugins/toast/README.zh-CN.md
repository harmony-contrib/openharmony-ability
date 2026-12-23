# @ohos-rs/ability-plugin-toast

[English](README.md) | 简体中文

`ohos.toast` 成对插件的 ArkTS 半边。它导出 `ToastPlugin`，通过调用方组件的 `UIContext`
prompt API 处理 `show` action。

## 契约

| 项 | 值 |
| --- | --- |
| 插件 ID | `ohos.toast` |
| 执行模式 | `AsyncBridge` / `invokeAsync` |
| 必需 context | `ui-context` |
| action | `show` |
| request | `ohos.toast.ShowToastRequest { message, durationMs? }` |
| response | `ohos.toast.Acknowledgement { accepted }` |

请求必须是带精确 request typeName 的具名 N-API 值。`message` 是非空 plain string。
`durationMs` 出现时必须是 1500 到 10000 之间的整数；省略时不传 duration 调用
`showToast`，使用平台默认值。

实现使用 `context.getUIContext().getPromptAction().showToast(...)`，不使用已废弃的全局
`promptAction.showToast`。

## 范围

首版只接受 plain string。`Resource` 消息、API 18+ 的 `openToast` / `closeToast`、
自定义位置或样式、持久化和 toast 队列都不在支持范围内。

`showToast` 返回 `void`：`accepted = true` 表示方法没有抛异常而返回，不表示用户已经看到
像素。

## 注册

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { ToastPlugin } from "@ohos-rs/ability-plugin-toast";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new ToastPlugin())];
}
```

在 Rust module 中注册 `openharmony-ability-plugin-toast` 的 `ToastBridgePlugin`。
Rust facade 提供 `ToastExt::toast()`、`ToastClient::show()` 和
`ToastClient::show_with_duration()`。

另见 [Rust crate README](../../crates/plugin-toast/README.md) 和
[插件开发规范](../../docs/plugin-development-standard.md)。

## License

可在 [MIT](LICENSE-MIT) 和 [Apache-2.0](LICENSE-APACHE) 之间选择。
