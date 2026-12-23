# @ohos-rs/ability-plugin-toast

English | [简体中文](README.zh-CN.md)

ArkTS half of the paired `ohos.toast` plugin. It exports `ToastPlugin`, which handles the
`show` action by calling the calling component's `UIContext` prompt API.

## Contract

| Field | Value |
| --- | --- |
| Plugin ID | `ohos.toast` |
| Execution | `AsyncBridge` / `invokeAsync` |
| Required context | `ui-context` |
| Action | `show` |
| Request | `ohos.toast.ShowToastRequest { message, durationMs? }` |
| Response | `ohos.toast.Acknowledgement { accepted }` |

The request must carry a named N-API value with the exact request typeName. `message` is a
non-empty plain string. `durationMs`, when present, is an integer from 1500 to 10000. Omitting
it calls `showToast` without a duration, using the platform default.

The implementation uses `context.getUIContext().getPromptAction().showToast(...)` and does not
use the deprecated global `promptAction.showToast`.

## Scope

The first version only accepts a plain string. `Resource` messages, `openToast`/`closeToast`
(API 18+), custom position or style, persistence, and toast queues are not supported.

`showToast` returns `void`: `accepted = true` means the method returned without throwing, not
that its pixels were visible to the user.

## Registration

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { ToastPlugin } from "@ohos-rs/ability-plugin-toast";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new ToastPlugin())];
}
```

Register the matching `ToastBridgePlugin` from `openharmony-ability-plugin-toast` in the Rust
module. The Rust facade exposes `ToastExt::toast()`, `ToastClient::show()`, and
`ToastClient::show_with_duration()`.

See the [Rust crate README](../../crates/plugin-toast/README.md) and the
[plugin development standard](../../docs/plugin-development-standard.md).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
