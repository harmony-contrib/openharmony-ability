# @ohos-rs/ability-plugin-account-hms

English | [简体中文](README.zh-CN.md)

HarmonyOS HMS companion provider for [`@ohos-rs/ability-plugin-account`](../account/README.md).
It exports `HmsAccountProvider`, which implements `AccountPlatformProvider` using
`@kit.AccountKit` (`authentication.HuaweiIDProvider` and `AuthenticationController`).

Pure OpenHarmony applications can use `@ohos-rs/ability-plugin-account` with zero `@hms.*`
imports and inject any custom `AccountPlatformProvider` (e.g. OAuth). Install this HAR on
`"runtimeOS": "HarmonyOS"` builds that sign in with HUAWEI ID.

## Install

```bash
ohpm install @ohos-rs/ability-plugin-account-hms
```

## Usage

Inject `HmsAccountProvider` into `AccountPlugin` in your `NativeAbility`:

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { AccountPlugin } from "@ohos-rs/ability-plugin-account";
import { HmsAccountProvider } from "@ohos-rs/ability-plugin-account-hms";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new AccountPlugin(new HmsAccountProvider()))];
}
```

## Requirements

- Target `runtimeOS: "HarmonyOS"` with HMS SDK (`@kit.AccountKit`).
- Runtime device with `SystemCapability.AuthenticationServices.HuaweiID.Auth` and configured
  HUAWEI ID application credentials.

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
