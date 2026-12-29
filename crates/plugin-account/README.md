# openharmony-ability-plugin-account

English | [简体中文](README.zh-CN.md)

Account authentication bridge facade for interactive login, silent login, and revoking application authorization through an injected ArkTS `AccountPlatformProvider`.

## Contract

| Field | Value |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-account` |
| ArkTS HAR | `@ohos-rs/ability-plugin-account` (optional `@ohos-rs/ability-plugin-account-hms` on HarmonyOS) |
| Plugin ID | `ohos.account` |
| Execution | `AsyncBridge` / `invokeAsync` |
| Required contexts | `["ability"]` |

## Integration

Add the dependency to an existing `openharmony-ability` application and register the Rust facade in its `#[ability]` initializer:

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

Install the matching HAR and merge the factory into the existing `NativeAbility.bridgePlugins`, retaining the application's native-module and page configuration:

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { AccountPlugin } from "@ohos-rs/ability-plugin-account";
import { HmsAccountProvider } from "@ohos-rs/ability-plugin-account-hms";

export default class EntryAbility extends NativeAbility {
  // On pure OpenHarmony, inject a custom AccountPlatformProvider or use new AccountPlugin() (Unsupported default).
  public bridgePlugins = [new LazyPlugin(() => new AccountPlugin(new HmsAccountProvider()))];
}
```

See the HAR dependencies and pure-OpenHarmony / custom provider setup in [ArkTS README](../../plugins/account/README.md).

## Rust usage

Call asynchronous functions from the application's Rust executor/worker. Do not `block_on` a bridge future on the N-API main thread.

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_account::{AccountExt, AccountLoginResponse};

async fn login(app: &OpenHarmonyApp) -> Result<AccountLoginResponse> {
    app.account()?.login().await
}
```

| Rust API | action | Behavior |
| --- | --- | --- |
| `login` | `login` | Show the login panel and return `AccountLoginResponse`. |
| `silent_login` | `silent-login` | Log in without showing a panel. |
| `logout` | `logout` | Revoke this application's Huawei Account authorization. |

## Behavior and lifecycle

- By default (`new AccountPlugin()`), `UnsupportedAccountPlatformProvider` throws an `Unsupported` error. Inject `HmsAccountProvider` from `@ohos-rs/ability-plugin-account-hms` on HarmonyOS devices with Account Kit configured, or pass a custom `AccountPlatformProvider`.
- Interactive login uses `BridgeCallOptions::for_user_interaction()` (no fixed wall-clock timeout; cancelled if the session closes). Silent login shows no UI and fails when device login or application authorization requirements are not met.
- `AccountLoginResponse` contains `open_id`, `union_id`, `authorization_code`, and optional `id_token`.
- `logout` revokes application authorization; it does not sign the device out of its system account.

Clients bind to the bridge session active at construction; obtain a new client after that session closes. See the [Rust source](src/lib.rs) and [plugin development standard](../../docs/plugin-development-standard.md) for complete contracts.

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
