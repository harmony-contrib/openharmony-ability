# openharmony-ability-plugin-account

[English](README.md) | 简体中文

账号认证桥接 Rust facade，通过 ArkTS 侧注入的 `AccountPlatformProvider` 完成交互式登录、静默登录和取消应用授权。

## 契约

| 项目 | 值 |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-account` |
| ArkTS HAR | `@ohos-rs/ability-plugin-account`（HarmonyOS 上选配 `@ohos-rs/ability-plugin-account-hms`） |
| 插件 ID | `ohos.account` |
| 执行模式 | `AsyncBridge` / `invokeAsync` |
| 前置 context | `["ability"]` |

## 接入

在已有 `openharmony-ability` 应用中添加依赖，并在 `#[ability]` 初始化时注册 Rust facade：

```toml
[dependencies]
openharmony-ability-plugin-account = "1.0.0-beta.3"
```

```rust
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_account::AccountBridgePlugin;

#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(AccountBridgePlugin)
        .expect("register the plugin once");
}
```

应用还需安装对应 HAR，将 factory 合入已有 `NativeAbility.bridgePlugins`，保留 native module 和页面配置：

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { AccountPlugin } from "@ohos-rs/ability-plugin-account";
import { HmsAccountProvider } from "@ohos-rs/ability-plugin-account-hms";

export default class EntryAbility extends NativeAbility {
  // 纯 OpenHarmony 可注入自定义 AccountPlatformProvider 或使用无参默认构造（返回 Unsupported）。
  public bridgePlugins = [new LazyPlugin(() => new AccountPlugin(new HmsAccountProvider()))];
}
```

HAR 依赖、纯 OpenHarmony 默认行为与自定义 Provider 说明见 [ArkTS README](../../plugins/account/README.zh-CN.md)。

## Rust 使用方式

在应用已有的 Rust executor/worker 中调用异步函数；不要在 N-API 主线程 `block_on` 等待桥接 future。

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_account::{AccountExt, AccountLoginResponse};

async fn login(app: &OpenHarmonyApp) -> Result<AccountLoginResponse> {
    app.account()?.login().await
}
```

| Rust API | action | 行为 |
| --- | --- | --- |
| `login` | `login` | 显示登录面板，返回 `AccountLoginResponse`。 |
| `silent_login` | `silent-login` | 不显示面板的登录。 |
| `logout` | `logout` | 取消当前应用的 Huawei Account 授权。 |

## 行为与生命周期

- 无参构造（`new AccountPlugin()`）默认使用 `UnsupportedAccountPlatformProvider` 并抛出 `Unsupported` 错误；HarmonyOS 上请注入 `@ohos-rs/ability-plugin-account-hms` 的 `HmsAccountProvider`（需具备 Huawei Account Kit 与应用侧配置），或传入自定义 `AccountPlatformProvider`。
- 交互登录使用 `BridgeCallOptions::for_user_interaction()`（不设固定墙钟超时，session 关闭时取消）；静默登录不显示 UI，设备登录或应用授权条件不满足时会失败。
- `AccountLoginResponse` 包含 `open_id`、`union_id`、`authorization_code` 和可选 `id_token`。
- `logout` 取消的是应用授权，不代表注销设备上的系统账号。

client 绑定创建时的 bridge session；session 关闭后重新从当前 app 获取。完整契约见 [Rust 源码](src/lib.rs) 及 [插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
