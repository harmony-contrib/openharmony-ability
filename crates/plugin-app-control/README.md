# openharmony-ability-plugin-app-control

English | [简体中文](README.zh-CN.md)

`openharmony-ability-plugin-app-control` provides application control through a Rust facade.
Its `terminate` operation requests graceful ability termination; the supplied exit code is
advisory. Use it with the `@ohos-rs/ability-plugin-app-control` HAR; it is a strictly
synchronous main-thread plugin.

## Contract

| Field | Value |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-app-control` |
| ArkTS HAR | `@ohos-rs/ability-plugin-app-control` |
| Plugin ID | `ohos.app-control` |
| Execution | `MainThreadSyncBridge` / `invokeSync` |
| Required context | `ability` |
| actions | `terminate`, `restart`, `hide-ability`, `show-ability`, `set-color-mode` (sync); `start-ui-ability` (sync dispatch, async facade) |
| request → response | `ohos.app_control.TerminateRequest { code }` → `ohos.app_control.TerminateResponse { accepted }`; `ohos.app_control.RestartRequest {}` → `ohos.app_control.RestartResponse { accepted }`; `ohos.app_control.SetColorModeRequest { colorMode }`; `ohos.app_control.HideAbilityRequest {}`; `ohos.app_control.ShowAbilityRequest {}`; `ohos.app_control.StartUiAbilityRequest { window_id, label, url, transparent, width?, height?, left?, top? }` → `ohos.app_control.StartUiAbilityResponse { accepted }` |

## Integration

Register the Rust facade and ArkTS factory during application startup:

```rust
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_app_control::AppControlBridgePlugin;

#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(AppControlBridgePlugin)
        .expect("app-control facade must be registered once");
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { AppControlPlugin } from "@ohos-rs/ability-plugin-app-control";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new AppControlPlugin())];
}
```

Add `@ohos-rs/ability-plugin-app-control` to the application's `oh-package.json5`.
See the [ArkTS README](../../plugins/app-control/README.md) for HAR dependencies and setup.

## Rust usage

Call `AppControlExt::terminate` only from an exported N-API callback, passing the callback's
current `Env`:

```rust
use napi_ohos::{Env, Result};
use openharmony_ability_plugin_app_control::AppControlExt;

#[napi]
pub fn terminate_application(env: Env, code: i32) -> Result<()> {
    current_app()?.terminate(&env, code)
}
```

`current_app()` represents the application's saved `OpenHarmonyApp` from `#[ability]`
initialization. Obtain `Env` from the current N-API callback; do not cache, clone or move it
between threads.

## Worker-safe restart

`AppControlExt::app_control` returns an `AppControlClient` bound to the bridge session active at
construction. Unlike the `Env`-based methods it can be held across `.await` points on a Rust
worker: `AppControlClient::restart` dispatches the `restart` action through
`BridgeRuntime::call_sync_from_worker`, and the ArkTS handler still runs on the N-API main
thread. This is the replacement for the removed `ohos.process` async facade. Re-obtain the
client if the bridge session closes.

```rust
use openharmony_ability_plugin_app_control::AppControlExt;

current_app()?.app_control()?.restart().await?;
```

`Ok(())` reports acceptance, not completion: the ArkTS handler calls
`ApplicationContext.restartApp` synchronously, so platform failures reported there (an invalid
target, an Ability that is not on top of the UI — 16000053, or a restart within 3 seconds —
16000064) surface as `Err`. The system reclaims the process once the restart is accepted, so
stop doing work after the call.

### Migrating from the removed `ohos.process` plugin

| | `ohos.process` (removed) | `ohos.app-control` (replacement) |
| --- | --- | --- |
| Rust API | `ProcessExt::process()?.restart() -> Result<i32>` | `AppControlExt::app_control()?.restart().await -> Result<()>` (worker), `AppControlExt::restart_application(env)` (main thread) |
| Success | `Ok(0)` | `Ok(())` |
| Failure | negative code (`-2`) | `Err` (platform-reported restart failures; see above) |
| Target | whole application via `appRecovery.restartApp()` | the calling Ability, passed as a `Want` built from its `bundleName`/`moduleName`/`abilityName`; the Ability must be in the foreground |
| Config | `module.json5` needed `recoverable: true` for the target Ability and the plugin called `appRecovery.enableAppRecovery(...)` | no `recoverable` config and no `enableAppRecovery` call; recovery is not involved |
| Threading | `AsyncBridge`, callable from any thread | `MainThreadSyncBridge`; the worker-safe client rejects main-thread calls, use the `Env`-based method there |

Remove `openharmony-ability-plugin-process` / `@ohos-rs/ability-plugin-process` from
`Cargo.toml` and `oh-package.json5`, drop `ProcessBridgePlugin` from the `#[ability]`
initializer and `ProcessPlugin` from `bridgePlugins`, then register `AppControlBridgePlugin` /
`AppControlPlugin` if they are not already assembled.

## Threading and lifecycle constraints

- The `Env`-based methods are sync APIs. Do not call them from a Rust worker, async future,
  spawned task or `block_on`. Only `AppControlClient::restart` is worker-safe.

## Spawning a UIAbility window

`start_ui_ability` dispatches a new UIAbility instance for the caller's window id. The id must
be pre-allocated by the host and registered with the pending-window registry *before* the call;
the spawn result is observed through the `register_ui_ability_stage` handshake, not the
return value:

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_app_control::start_ui_ability;

async fn spawn_secondary_window(app: &OpenHarmonyApp, window_id: i64) -> Result<()> {
    start_ui_ability(
        app,
        window_id,
        "secondary".into(),
        "https://example.com".into(),
        false,
        Some((900, 640)),   // inner size, physical px; None keeps the OS default
        Some((120, 80)),    // position, physical px; None keeps the OS default
    )
    .await
}
```

Unlike the synchronous `AppControlExt` methods, this facade is `async` and must be awaited off
the N-API main thread (for example on tao's `BridgeExecutor` worker); `call_sync_from_worker`
rejects main-thread callers outright to avoid a self-deadlock. `Ok(())` means ArkTS validated
the payload and queued `startAbility`; if the platform later rejects the want, the plugin sends
the `ui-ability-start-failed` reverse event so the pending-window and label registries roll back.

## Reverse events

The plugin handles two ArkTS-to-Rust events through `BridgeMainThreadEvent` on the N-API main
thread:

| Event | Payload | Purpose |
| --- | --- | --- |
| `ui-ability-start-failed` | `ohos.app_control.UiAbilityStartFailedEvent { window_id, label? }` | Deferred `startAbility` failure: restores a displaced label binding and rolls back the pending handshake entry for that id. |
| `set-color-mode-completed` | `ohos.app_control.SetColorModeCompletedEvent { success, code, message }` | Deferred `setColorMode` finished; completes the out-of-band color-mode result. |

## Threading and lifecycle constraints

- The `Env`-based methods are sync APIs. Do not call them from a Rust worker, async future,
  spawned task or `block_on`. Only `AppControlClient::restart` is worker-safe.
- `start_ui_ability` is the exception among the async facades: it must be awaited off the
  N-API main thread.
- `BridgeMainThread` validates the active N-API environment. Session initialization opens the
  transport independently of `DefaultXComponent`. An unavailable Ability, closed session or
  mismatched `Env` fails immediately.
- ArkTS defers `AbilityContext.terminateSelf()` to the next event-loop tick so the bridge
  acknowledgement returns first; synchronous `process.ProcessManager.exit(code)` is deliberately
  avoided because appspawn converts it into SIGABRT. Do not rely on code continuing once
  termination is scheduled, and note that other UIAbility instances can keep the process alive.
- The Rust facade converts `accepted = false` into an error.

## Development constraints

The `terminate` request/response are named N-API objects, without JSON or Promise wrappers.
`start-ui-ability` uses the same named-object pairing from a worker-safe async facade.
Keep immediately deciding operations in `MainThreadSyncBridge`; define separate async actions
for async capabilities rather than blocking on them.

See the [plugin development standard](../../docs/plugin-development-standard.md).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
