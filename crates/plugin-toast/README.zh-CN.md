# openharmony-ability-plugin-toast

[English](README.md) | 简体中文

`openharmony-ability-plugin-toast` 是 transient toast 反馈的 Rust facade，与
`@ohos-rs/ability-plugin-toast` 成对使用。Rust 发起具名异步请求，ArkTS 通过调用方组件的
`UIContext` 显示 plain-string 消息。

## 契约

| 项 | 值 |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-toast` |
| ArkTS HAR | `@ohos-rs/ability-plugin-toast` |
| 插件 ID | `ohos.toast` |
| 执行模式 | `AsyncBridge` / `invokeAsync` |
| 必需 context | `ui-context` |
| action | `show` |
| request → response | `ohos.toast.ShowToastRequest { message, durationMs? }` → `ohos.toast.Acknowledgement { accepted }` |

`message` 必须是非空 plain string。`durationMs` 可省略，省略时使用平台默认的 1500 ms；
显式值必须是 1500 到 10000 毫秒之间的整数。调用的是
`UIContext.getPromptAction().showToast(...)`，不使用已废弃的全局
`promptAction.showToast`。

`showToast` 返回 `void`。`accepted = true` 只表示 ArkTS 调用没有抛出异常而返回；
不证明用户看到了 toast，也不代表视觉展示已经完成。

## 首版范围

只支持带 plain-string 消息的 `show` action。以下能力明确不在首版范围：

- `Resource` 消息；
- API 18+ 的 `openToast` / `closeToast`，包括 toast ID 和程序化关闭；
- 自定义位置、对齐、偏移、背景/文字颜色、文字样式、show mode 以及其他 toast 外观。

插件没有额外权限、持久化、排队或重试行为。平台异常会传播给调用方。

## 接入

1. 在 `#[ability]` initializer 中注册 Rust 插件：

   ```rust
   use openharmony_ability::OpenHarmonyApp;
   use openharmony_ability_derive::ability;
   use openharmony_ability_plugin_toast::ToastBridgePlugin;

   #[ability]
   fn configure_ability(app: OpenHarmonyApp) {
       app.register_plugin(ToastBridgePlugin)
           .expect("toast facade must be registered once");
   }
   ```

2. 把 HAR 加入 `oh-package.json5`，并在 `NativeAbility` 子类中通过 `LazyPlugin` 实例化
   `ToastPlugin`：

   ```ts
   import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
   import { ToastPlugin } from "@ohos-rs/ability-plugin-toast";

   export default class EntryAbility extends NativeAbility {
     public bridgePlugins = [new LazyPlugin(() => new ToastPlugin())];
   }
   ```

两侧必须同时安装；只加 crate 或只加 HAR 都会在桥接边界失败。

## Rust 用法

`ToastExt` 在 `OpenHarmonyApp` 上提供 `toast()`。客户端是 worker-safe 的 async facade。

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_toast::ToastExt;

async fn confirm_saved(app: &OpenHarmonyApp) -> Result<()> {
    app.toast()?.show("Settings saved").await?;
    Ok(())
}

async fn confirm_with_duration(app: &OpenHarmonyApp) -> Result<()> {
    app.toast()?.show_with_duration("Settings saved", 2000).await?;
    Ok(())
}
```

`show` 使用默认时长；`show_with_duration` 需要显式的毫秒时长。两者都在平台调用被接受后
返回，不会等到 toast 显示结束。

## 行为与错误

- 空消息或只有空白字符的消息会在分发前被拒绝；原始消息不会被 trim。
- 显式 duration 不在 1500–10000 ms 时在分发前被拒绝，不依赖平台钳制。
- 调用需要活跃的 `ui-context`；缺少 context 或会话失效会使桥接调用失败。
- `accepted = false` 或平台异常会作为错误返回。`showToast` 返回 void，因此没有其他展示结果。

另见[插件开发规范](../../docs/plugin-development-standard.md)及
[HAR README](../../plugins/toast/README.md)。

## License

可在 [MIT](LICENSE-MIT) 和 [Apache-2.0](LICENSE-APACHE) 之间选择。
