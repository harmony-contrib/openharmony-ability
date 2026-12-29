# @ohos-rs/ability-plugin-account

[English](README.md) | 简体中文

纯 OpenHarmony 账号认证桥接插件（零 `@hms.*` 导入），通过注入的 `AccountPlatformProvider`
完成交互式登录、静默登录与取消应用授权。

这是 [`openharmony-ability-plugin-account`](../../crates/plugin-account/README.zh-CN.md) 的 ArkTS 平台实现。
默认使用 `UnsupportedAccountPlatformProvider`；在 HarmonyOS 上可安装
`@ohos-rs/ability-plugin-account-hms` 并注入 `new HmsAccountProvider()`，或在纯 OpenHarmony 上注入自定义
`AccountPlatformProvider`。

## Install

```bash
ohpm install @ohos-rs/ability-plugin-account
```

## 装配

在应用 `oh-package.json5` 中添加同版本依赖；仓库内部依赖继续使用 `workspace:*`：

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.3",
    "@ohos-rs/ability-plugin-account": "1.0.0-beta.3"
  }
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { AccountPlugin } from "@ohos-rs/ability-plugin-account";
import { HmsAccountProvider } from "@ohos-rs/ability-plugin-account-hms";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new AccountPlugin(new HmsAccountProvider()))];
}
```

在纯 OpenHarmony 目标上，可传入自定义 `AccountPlatformProvider`（`new AccountPlugin(customProvider)` 或
`new AccountPlugin({ provider: customProvider })`）；无参构造默认回退到
`UnsupportedAccountPlatformProvider`。

将 factory 合入已有 Ability，保留 native module 与页面配置。每个 session 创建新实例，不跨 Host 复用。Rust 侧还需在 `#[ability]` 中注册 `AccountBridgePlugin`，完整示例见 [Rust facade README](../../crates/plugin-account/README.zh-CN.md)。

## Plugin 契约

| 字段 | 值 |
| --- | --- |
| `id` | `ohos.account` |
| `execution` | `async` |
| `requires` | `["ability"]` |

| Rust API | action | 行为 |
| --- | --- | --- |
| `login` | `login` | 显示登录面板，返回 `AccountLoginResponse`。 |
| `silent_login` | `silent-login` | 不显示面板的登录。 |
| `logout` | `logout` | 取消当前应用的 Huawei Account 授权。 |

业务通过 Rust facade 调用，Host 分发具名 N-API 请求和响应；平台对象留在 ArkTS。

## 运行限制

- 默认无参构造（`new AccountPlugin()`）使用 `UnsupportedAccountPlatformProvider` 并抛出 `Unsupported` 错误；HarmonyOS 上请注入 `@ohos-rs/ability-plugin-account-hms` 的 `HmsAccountProvider`（需具备 Huawei Account Kit 及应用侧配置），或注入自定义 `AccountPlatformProvider`。
- 交互登录使用 `BridgeCallOptions::for_user_interaction()`；静默登录不显示 UI，设备登录或应用授权条件不满足时会失败。
- `AccountLoginResponse` 包含 `open_id`、`union_id`、`authorization_code` 和可选 `id_token`。
- `logout` 取消的是应用授权，不代表注销设备上的系统账号。

当前实现见 [插件源码](src/main/ets/AccountPlugin.ets)，完整规范见 [插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
