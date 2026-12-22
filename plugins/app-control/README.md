# @ohos-rs/ability-plugin-app-control

English | [简体中文](README.zh-CN.md)

This ArkTS HAR implements the synchronous main-thread actions for `openharmony-ability-plugin-app-control`: `terminate` (graceful exit through `AbilityContext.terminateSelf()` on the next event-loop tick; the supplied exit code is advisory and logged only, since OHOS ability termination has no process exit-code channel), `restart` (`ApplicationContext.restartApp(want)` into the calling Ability), `set-color-mode`, `hide-ability` and `show-ability`.

## Install

```bash
ohpm install @ohos-rs/ability-plugin-app-control
```

## Assembly

Add the HAR to the application's `oh-package.json5`:

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.3",
    "@ohos-rs/ability-plugin-app-control": "1.0.0-beta.3"
  }
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { AppControlPlugin } from "@ohos-rs/ability-plugin-app-control";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new AppControlPlugin())];
}
```

Register `AppControlBridgePlugin` in Rust and call `AppControlExt::terminate` only with the current N-API callback's `Env`. See the [Rust facade README](../../crates/plugin-app-control/README.md).

## Plugin contract

| Field | Value |
| --- | --- |
| `id` | `ohos.app-control` |
| `execution` | `sync-main-thread` |
| `requires` | `["ability"]` |
| Actions | `restart`, `terminate`, `set-color-mode`, `hide-ability`, `show-ability` |
| request → response | `ohos.app_control.TerminateRequest { code }` → `TerminateResponse { accepted }`; `RestartRequest {}` → `RestartResponse { accepted }`; `SetColorModeRequest { colorMode, requestId? }` → `SetColorModeResponse { accepted }`; `HideAbilityRequest {}`; `ShowAbilityRequest {}` |

`restart` calls `ApplicationContext.restartApp(want)` for the calling Ability and returns
`accepted` immediately. The call is synchronous: platform errors such as an Ability that is not
on top of the UI (16000053) or a restart within 3 seconds (16000064) fail the request instead of
returning `accepted`. No `recoverable: true` config or `appRecovery.enableAppRecovery` call is
involved.

`invokeSync` cannot return a Promise, await or wait for context. The host fails immediately if the Ability is not ready, the plugin is not installed or the caller uses the async entry point.

## Behavior and safety boundaries

- `code` must be an integer. Unsupported actions or mismatched types throw.
- `terminate` is a request, not a guarantee: the call returns once termination is scheduled, and the process keeps running while other UIAbility instances are alive. Do not assume UI/Rust code continues.
- Synchronous `process.ProcessManager.exit(code)` is deliberately not used: appspawn converts it into SIGABRT, leaving a cppcrash record on every call.
- `restart` is fire-and-forget: it reports acceptance, not completion, and triggers no
  `onDestroy`. Platform errors reported by the synchronous `restartApp` call fail the request.
- The HAR does not show a quit-confirmation UI. Handle confirmation and save state before calling the Rust facade.
- Requests/responses are named N-API objects, without JSON transport.

See the [plugin development standard](../../docs/plugin-development-standard.md) for threading,
lifecycle and contract acceptance rules.

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
