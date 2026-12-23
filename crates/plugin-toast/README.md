# openharmony-ability-plugin-toast

English | [简体中文](README.zh-CN.md)

`openharmony-ability-plugin-toast` is the Rust facade for transient toast feedback, paired with
`@ohos-rs/ability-plugin-toast`. Rust sends a typed async request; ArkTS shows a plain-string
message through the calling component's `UIContext`.

## Contract

| Field | Value |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-toast` |
| ArkTS HAR | `@ohos-rs/ability-plugin-toast` |
| Plugin ID | `ohos.toast` |
| Execution | `AsyncBridge` / `invokeAsync` |
| Required context | `ui-context` |
| Action | `show` |
| Request → response | `ohos.toast.ShowToastRequest { message, durationMs? }` → `ohos.toast.Acknowledgement { accepted }` |

`message` is a non-empty plain string. `durationMs` is optional: omitting it uses the platform
default of 1500 ms, while an explicit value must be an integer from 1500 to 10000 milliseconds.
The call uses `UIContext.getPromptAction().showToast(...)`, not the deprecated global
`promptAction.showToast`.

`showToast` returns `void`. `accepted = true` only means the ArkTS call returned without throwing;
it does not prove that the toast was visible or perceived by the user.

## First-version scope

Only the `show` action with a plain-string message is supported. The following are deliberately
excluded from the first version:

- `Resource` messages;
- `openToast` and `closeToast` (API 18+), including toast IDs and programmatic dismissal;
- custom position, alignment, offset, background or text color, text style, show mode, and any
  other custom toast appearance.

The plugin has no extra permission, persistence, queueing, or retry behavior. Platform errors are
propagated to the caller.

## Integration

1. Register the Rust plugin in the `#[ability]` initializer:

   ```rust
   use openharmony_ability::OpenHarmonyApp;
   use openharmony_ability_derive::ability;
   use openharmony_ability_plugin_toast::ToastBridgePlugin;

   #[ability]
   fn configure_ability(app: OpenHarmonyApp) {
       app.register_plugin(ToastBridgePlugin)
           .expect("toast facade must be registered once");
   }
   ```

2. Add the HAR to `oh-package.json5` and install a fresh `ToastPlugin` through `LazyPlugin` in
   the `NativeAbility` subclass:

   ```ts
   import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
   import { ToastPlugin } from "@ohos-rs/ability-plugin-toast";

   export default class EntryAbility extends NativeAbility {
     public bridgePlugins = [new LazyPlugin(() => new ToastPlugin())];
   }
   ```

Both sides must be installed; adding only the crate or only the HAR fails at the bridge boundary.

## Rust usage

`ToastExt` adds `toast()` to `OpenHarmonyApp`. The client is a worker-safe async facade.

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_toast::ToastExt;

async fn confirm_saved(app: &OpenHarmonyApp) -> Result<()> {
    app.toast()?.show("Settings saved").await?;
    Ok(())
}

async fn confirm_with_duration(app: &OpenHarmonyApp) -> Result<()> {
    app.toast()?.show_with_duration("Settings saved", 2000).await?;
    Ok(())
}
```

`show` uses the default duration; `show_with_duration` requires an explicit duration in
milliseconds. Both return after the platform call is accepted, not after a display timeout.

## Behavior and errors

- Empty or whitespace-only messages are rejected before dispatch; the original message is not
  trimmed.
- An explicit duration outside 1500–10000 ms is rejected before dispatch rather than relying on
  platform clamping.
- The call needs an active `ui-context`; a missing or inactive context fails the bridge call.
- `accepted = false` or a platform exception is surfaced as an error. There is no other display
  result because `showToast` returns void.

See the [plugin development standard](../../docs/plugin-development-standard.md) and the
[HAR README](../../plugins/toast/README.md).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
