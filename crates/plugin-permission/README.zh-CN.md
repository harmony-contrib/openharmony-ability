# openharmony-ability-plugin-permission

[English](README.md) | 简体中文

`openharmony-ability-plugin-permission` 是 OpenHarmony 运行时权限能力的 Rust facade。它与
ArkTS HAR `@ohos-rs/ability-plugin-permission` 成对使用：Rust 发起强类型异步请求，ArkTS 使用
`abilityAccessCtrl` 展示系统授权界面并返回结果。

## 契约

| 项目 | 值 |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-permission` |
| ArkTS HAR | `@ohos-rs/ability-plugin-permission` |
| 插件 ID | `ohos.permission` |
| 执行模式 | 异步：`AsyncBridge` / `invokeAsync` |
| 前置 context | `ability` |
| actions | `request`、`get-status`、`request-in-settings` |
| request → response | `ohos.permission.PermissionRequest` → `ohos.permission.PermissionResponse { codes }`（`request` / `request-in-settings`）；`ohos.permission.PermissionRequest` → `ohos.permission.PermissionStatusResponse { statuses }`（`get-status`） |

所有调用使用具名 N-API object，而不是 JSON 字符串。Rust 的 `permissions` 字段在 ArkTS 中对应
`permissions`，返回的 `codes` 与输入权限列表按相同索引对齐。

`get-status` 用应用自身的 `accessTokenId` 调用 `checkAccessTokenSync`，按输入顺序返回原始授权状态，
不显示 UI。`request-in-settings` 在 API 12+ 调用 `requestPermissionOnSetting`，返回与 `request`
相同顺序和错误语义的授权码。平台策略错误保留给调用方；插件不会绕过 manifest 声明或伪造授权结果。

## 接入

1. 在 native Rust 模块中添加该 crate，并在 `#[ability]` 初始化器内注册 Rust facade：

   ```rust
   use openharmony_ability::OpenHarmonyApp;
   use openharmony_ability_derive::ability;
   use openharmony_ability_plugin_permission::PermissionBridgePlugin;

   #[ability]
   fn configure_ability(app: OpenHarmonyApp) {
       app.register_plugin(PermissionBridgePlugin)
           .expect("permission facade must be registered once");
   }
   ```

2. 在应用的 `oh-package.json5` 中加入 `@ohos-rs/ability-plugin-permission`，并在继承
   `NativeAbility` 的入口通过 `LazyPlugin` 显式装配 `PermissionPlugin`：

   ```ts
   import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
   import { PermissionPlugin } from "@ohos-rs/ability-plugin-permission";

   export default class EntryAbility extends NativeAbility {
     public bridgePlugins = [new LazyPlugin(() => new PermissionPlugin())];
   }
   ```

3. 在应用的 `module.json5` 声明需要请求的 OpenHarmony 权限。插件只负责运行时请求，不能绕过
   manifest 声明或系统授权策略。

两侧均已装配后才可调用；只添加 Rust crate 或只添加 HAR 都会在桥接边界失败。

## Rust 使用方式

`PermissionExt` 为 `OpenHarmonyApp` 提供 `request_permission`。它接受单个 `&str` / `String`，也接受
`Vec<String>` 或 `Vec<&str>`；返回 `Vec<PermissionRequestCode>`。

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_permission::PermissionExt;

async fn request_camera(app: &OpenHarmonyApp) -> Result<()> {
    let results = app
        .request_permission(vec![
            "ohos.permission.CAMERA",
            "ohos.permission.MICROPHONE",
        ])
        .await?;

    for result in results {
        // result.permission is the requested name; result.code is the system result.
        tracing::info!(permission = %result.permission, code = result.code);
    }
    Ok(())
}
```

首次申请麦克风权限时，由用户点击按钮触发 `Request`。用户拒绝或撤销授权后，可在 API 12+
提供单独的 `RequestInSettings` 按钮。两个入口都会先检查当前状态，已经授权时直接返回。
`-1` 也可能表示从未申请过，此时直接走设置页会收到 `12100012`。

```rust
use napi_ohos::{Error, Result};
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_permission::PermissionExt;

enum MicrophoneAction {
    Request,
    RequestInSettings,
}

fn is_granted(code: i32) -> Result<bool> {
    match code {
        0 => Ok(true),
        -1 => Ok(false),
        _ => Err(Error::from_reason(format!("Unexpected GrantStatus {code}"))),
    }
}

async fn on_microphone_action(app: &OpenHarmonyApp, action: MicrophoneAction) -> Result<bool> {
    const MIC: &str = "ohos.permission.MICROPHONE";
    let client = app.permission()?;
    if is_granted(client.check_status(MIC).await?[0].code)? {
        return Ok(true);
    }
    match action {
        MicrophoneAction::Request => client.request_permission(MIC).await?,
        MicrophoneAction::RequestInSettings => client.request_permission_in_settings(MIC).await?,
    };
    is_granted(client.check_status(MIC).await?[0].code)
}
```

这是 worker-safe 的异步 API：调用可以来自 Rust worker，桥接层通过 TSFN 回到 ArkTS，等待系统弹窗完成后
再把 Rust 所有权数据返回给 future。不要在调用侧人为 `block_on` 或占用 ArkTS 主线程。

## 行为与错误语义

- 空权限列表或只含空白名称会在 Rust/ArkTS 边界前被拒绝。
- 状态查询使用桥接层默认的 15 秒超时。两个交互式请求都等待用户操作，Ability 或会话销毁时停止等待。
- 系统调用抛出的异常会返回给调用方。系统正常返回的结果数组缺项时，插件在对应位置补 `-1`。
- 系统授权弹窗完成后，ArkTS 会检查 `context.isActive()`；如果 Ability 已销毁，调用以错误结束，不返回
  已失效的结果。
- `get-status` 按输入顺序返回原始 `GrantStatus`（`-1` 未授权，`0` 已授权）；它不能区分从未申请和
  曾经拒绝，也不会触发弹窗。
- `request-in-settings` 仅 API 12+ 可用，低版本返回明确错误；`12100011` / `12100012` 等平台拒绝码
  保留给调用方。

## 开发与排查

ArkTS 侧必须校验输入 `typeName === "ohos.permission.PermissionRequest"`，并返回
`"ohos.permission.PermissionResponse"` 或
`"ohos.permission.PermissionStatusResponse"`。新增 action 或修改字段时，Rust 和 ArkTS 的
typeName、插件 ID、`requires`、执行模式必须同步更新；不得使用 JSON 序列化 API 传输 payload。

完整的线程、生命周期、契约升级和验收要求见
[插件开发规范](../../docs/plugin-development-standard.md)。ArkTS 实现与装配细节见
[对应 HAR README](../../plugins/permission/README.zh-CN.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
