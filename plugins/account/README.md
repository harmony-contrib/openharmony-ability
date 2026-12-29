# @ohos-rs/ability-plugin-account

English | [简体中文](README.zh-CN.md)

Pure OpenHarmony account authentication bridge plugin (zero `@hms.*` imports) for interactive
login, silent login, and revoking application authorization through an injected
`AccountPlatformProvider`.

This is the ArkTS implementation paired with [`openharmony-ability-plugin-account`](../../crates/plugin-account/README.md).
Without an injected provider it defaults to `UnsupportedAccountPlatformProvider`. On HarmonyOS,
install `@ohos-rs/ability-plugin-account-hms` and pass `new HmsAccountProvider()` (or inject a
custom provider on pure OpenHarmony).

## Install

```bash
ohpm install @ohos-rs/ability-plugin-account
```

## Assembly

Add matching versions to the application's `oh-package.json5`. Internal repository dependencies continue to use `workspace:*`:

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

On pure OpenHarmony targets, pass a custom `AccountPlatformProvider` (`new AccountPlugin(customProvider)`
or `new AccountPlugin({ provider: customProvider })`), or omit the argument to fall back to
`UnsupportedAccountPlatformProvider`.

Merge the factory into the existing Ability and retain native-module/page configuration. Create a fresh instance for each session; do not reuse it across hosts. Register `AccountBridgePlugin` in the Rust `#[ability]` initializer; see the [Rust facade README](../../crates/plugin-account/README.md).

## Plugin contract

| Field | Value |
| --- | --- |
| `id` | `ohos.account` |
| `execution` | `async` |
| `requires` | `["ability"]` |

| Rust API | action | Behavior |
| --- | --- | --- |
| `login` | `login` | Show the login panel and return `AccountLoginResponse`. |
| `silent_login` | `silent-login` | Log in without showing a panel. |
| `logout` | `logout` | Revoke this application's Huawei Account authorization. |

Call through the Rust facade. The host dispatches named N-API requests/responses; platform objects remain in ArkTS.

## Runtime constraints

- By default (`new AccountPlugin()`), `UnsupportedAccountPlatformProvider` throws an `Unsupported` error. Inject `HmsAccountProvider` from `@ohos-rs/ability-plugin-account-hms` on HarmonyOS devices with Account Kit configured, or inject a custom `AccountPlatformProvider`.
- Interactive login uses `BridgeCallOptions::for_user_interaction()`. Silent login shows no UI and fails when device login or application authorization requirements are not met.
- `AccountLoginResponse` contains `open_id`, `union_id`, `authorization_code`, and optional `id_token`.
- `logout` revokes application authorization; it does not sign the device out of its system account.

See the [plugin source](src/main/ets/AccountPlugin.ets) and the [plugin development standard](../../docs/plugin-development-standard.md).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
