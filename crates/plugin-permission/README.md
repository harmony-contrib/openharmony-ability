# openharmony-ability-plugin-permission

English | [简体中文](README.zh-CN.md)

`openharmony-ability-plugin-permission` is the Rust runtime-permission facade, paired with
`@ohos-rs/ability-plugin-permission`. Rust sends typed async requests; ArkTS uses
`abilityAccessCtrl` to show system authorization UI and return results.

## Contract

| Field | Value |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-permission` |
| ArkTS HAR | `@ohos-rs/ability-plugin-permission` |
| Plugin ID | `ohos.permission` |
| Execution | `AsyncBridge` / `invokeAsync` |
| Required context | `ability` |
| actions | `request`, `get-status`, `request-in-settings` |
| request → response | `ohos.permission.PermissionRequest` → `ohos.permission.PermissionResponse { codes }` (`request` / `request-in-settings`); `ohos.permission.PermissionRequest` → `ohos.permission.PermissionStatusResponse { statuses }` (`get-status`) |

Calls use named N-API objects rather than JSON strings. The Rust/ArkTS field is `permissions`;
returned `codes` match input permission indices.

`get-status` calls `checkAccessTokenSync` with the application's own `accessTokenId` and returns
the raw grant statuses in input order without showing UI. `request-in-settings` calls
`requestPermissionOnSetting` on API 12+ and returns grant codes with the same ordering and
error semantics as `request`. Platform policy errors are preserved; the plugin does not bypass
manifest declarations or synthesize grants.

## Integration

1. Add the crate to the native module and register it in the `#[ability]` initializer:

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

2. Add the HAR to `oh-package.json5` and explicitly install a fresh `PermissionPlugin` through
   `LazyPlugin` in the `NativeAbility` subclass:

   ```ts
   import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
   import { PermissionPlugin } from "@ohos-rs/ability-plugin-permission";

   export default class EntryAbility extends NativeAbility {
     public bridgePlugins = [new LazyPlugin(() => new PermissionPlugin())];
   }
   ```

3. Declare the required OpenHarmony permissions in `module.json5`. Runtime requests cannot
   bypass manifest declarations or system authorization policy.

Both sides must be installed; adding only the crate or only the HAR fails at the bridge boundary.

## Rust usage

`PermissionExt` adds `request_permission` to `OpenHarmonyApp`.
It accepts a single `&str`/`String`, `Vec<String>` or `Vec<&str>`, returning
`Vec<PermissionRequestCode>`.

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

Use `Request` for the first microphone prompt. After denial or revocation, offer a separate
`RequestInSettings` button on API 12 or later. Both buttons check the current grant first.
A status of `-1` can also mean the permission has never been requested. Opening the settings
prompt in that case can return `12100012`.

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

The worker-safe async API transfers through TSFN to ArkTS, waits for authorization UI, then
returns owned Rust data. Do not block the ArkTS main thread or add a caller-side `block_on`.

## Behavior and errors

- Empty permission lists or whitespace-only names are rejected before dispatch.
- Status checks use the default 15-second bridge timeout. Both interactive requests wait for the
  user's decision without a deadline. Ability or session teardown cancels the wait.
- Platform exceptions propagate to the caller. If a successful response omits entries, the plugin
  fills the missing positions with `-1`.
- After authorization, ArkTS checks `context.isActive()`. A destroyed Ability returns an error
  rather than stale results.
- `get-status` returns the raw `GrantStatus` values (`-1` not granted, `0` granted) in input order;
  it does not distinguish never-requested from previously denied, and it never shows a prompt.
- `request-in-settings` is gated to API 12+. On lower APIs it returns an explicit error; platform
  rejection codes such as `12100011` / `12100012` remain available to the caller.

## Development and troubleshooting

ArkTS checks `typeName === "ohos.permission.PermissionRequest"` and returns
`"ohos.permission.PermissionResponse"` or
`"ohos.permission.PermissionStatusResponse"`. Update both implementations, tests and demo
together when changing actions/fields. Keep plugin ID, execution and contexts aligned; do not
serialize payloads with JSON APIs.

See the [plugin development standard](../../docs/plugin-development-standard.md) and the
[HAR README](../../plugins/permission/README.md).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
