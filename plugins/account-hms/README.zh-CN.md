# @ohos-rs/ability-plugin-account-hms

[English](README.md) | 简体中文

[`@ohos-rs/ability-plugin-account`](../account/README.zh-CN.md) 的 HarmonyOS HMS 伴生 Provider 包。
它导出 `HmsAccountProvider`，基于 `@kit.AccountKit`（`authentication.HuaweiIDProvider` 与
`AuthenticationController`）实现 `AccountPlatformProvider`。

纯 OpenHarmony 应用可零 `@hms.*` 导入地使用 `@ohos-rs/ability-plugin-account`，并注入任意自定义
`AccountPlatformProvider`（例如自建 OAuth）。仅在 `"runtimeOS": "HarmonyOS"` 且需要华为账号登录时安装本包。

## 安装

```bash
ohpm install @ohos-rs/ability-plugin-account-hms
```

## 使用方式

在 `NativeAbility` 中将 `HmsAccountProvider` 注入 `AccountPlugin`：

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { AccountPlugin } from "@ohos-rs/ability-plugin-account";
import { HmsAccountProvider } from "@ohos-rs/ability-plugin-account-hms";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new AccountPlugin(new HmsAccountProvider()))];
}
```

## 运行要求

- 构建目标为 `runtimeOS: "HarmonyOS"` 并提供 HMS SDK（`@kit.AccountKit`）。
- 运行设备需支持 `SystemCapability.AuthenticationServices.HuaweiID.Auth`，且应用已完成华为账号服务配置。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
