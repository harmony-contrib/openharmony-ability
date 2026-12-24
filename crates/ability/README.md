# openharmony-ability

English | [简体中文](README.zh-CN.md)

## Introduce

openharmony-ability is the Rust runtime crate in this repository. It provides lifecycle and runtime helpers for OpenHarmony/HarmonyNext native applications.

## Runtime Context

`NativeAbility` opens the module/session bridge and passes the ArkTS init context into native code before any component render. In the Rust runtime, `OpenHarmonyApp` can read `moduleName`, `basePath` (`filesDir`), `cachePath` (`cacheDir`), `tempPath` (`tempDir`), `prefPath` (`preferencesDir`), and `preferredLocales` via `init_context()`, `module_name()`, `base_path()`, `cache_path()`, `temp_path()`, `pref_path()`, and `preferred_locales()`. For native resource access, the `ResourceBridgePlugin` registered in the current bridge registry owns its native pointer. Access it through the `ResourceExt` extension trait on `OpenHarmonyApp`.

## Using ArkTS objects from Rust

Call from any thread and await the result. The runtime queues the synchronous callback
on the N-API/UI thread and resolves the object there. Keep `Env` and ArkTS objects
inside the callback. Return owned Rust data and avoid blocking the UI thread.

| OpenHarmonyApp method | Object available to the callback |
| --- | --- |
| `with_ability_context` | Session UIAbilityContext, available after Ability activation |
| `with_ability_context_for(id, ...)` | Host context of the selected UIContext |
| `with_window_stage` | Current Ability's active WindowStage |
| `with_window`, `with_window_for` | Component or managed ArkTS Window |
| `with_ui_context`, `with_ui_context_for` | Component or managed UIContext |
| `with_prompt_action`, `with_prompt_action_for` | PromptAction of that UIContext |
| `with_resource_manager` | Session Ability's ArkTS resourceManager |

Logical ID `0` selects the module's mounted component, including when hosted in a subwindow.
For other windows use the logical ID from `create_os_window` or `Event::SubWindowSurfaceCreate(id)`.
A missing host, foreign window, closed session or unsupported HAR binding returns an error.

```rust
use openharmony_ability::{
    napi_ohos::{bindgen_prelude::{Function, JsObjectValue, Object}, Result},
    OpenHarmonyApp,
};

async fn show_saved(app: &OpenHarmonyApp) -> Result<()> {
    app.with_prompt_action(|env, prompt| {
        let show: Function<'_, Object<'_>, ()> = prompt.get_named_property("showToast")?;
        let mut options = Object::new(env)?;
        options.set_named_property("message", "Saved")?;
        show.apply(prompt, options)
    })
    .await
}
```

For Promise-based APIs use `with_ui_context_promise(callback)` or
`with_ui_context_promise_for(id, callback)`. The synchronous callback returns
`Result<PromiseRaw<'_, T>>` and awaiting the Rust future yields `Result<T>`.
Rejections become errors. Ending the session cancels the wait. An operation already
started on the platform may still complete.

## Surface readiness and node handles

`app.wait_for_surface(id).await?` waits for an active render surface without polling.
Window creation can finish before a surface exists. Dropping the future removes its
observer. `app.window_id_for_handle(handle)` looks up an attached
`raw_window_handle::RawWindowHandle` in the current app and returns its logical ID.

Once the component root is attached, use the session's node facade and an opaque parent
handle. The Rust closure runs on the caller's executor and can await node operations.

```rust
async fn mount(app: &OpenHarmonyApp, id: i64) -> Result<u32> {
    app.with_root_frame_node_for(id, move |nodes, root| async move {
        let child = nodes.create_container_for(id).await?;
        if let Err(error) = nodes.append_child(root, child).await {
            let _ = nodes.dispose(child).await;
            return Err(error);
        }
        Ok(child)
    })
    .await
}
```

Use `nodes.dispose(child).await?` on the same session to remove the container.
A borrowed root cannot be moved or disposed. Detaching the root invalidates its handles.

## XComponent Input

`Event::Input` separates raw XComponent input from owned ArkUI semantics:

- `InputEvent::XComponent` contains the original key, mouse, and optionally touch events.
- `InputEvent::ArkUi` contains self-contained axis and system-recognized gesture events. The
  callback-scoped ArkUI pointer never escapes into application state; every event snapshots the
  pointer position, device/tool metadata, timestamp, contact count, and primary pointer ID.
- `OpenHarmonyApp::set_touch_input_delivery` selects raw XComponent touch, ArkUI gestures, or both
  before rendering. Mouse/key and axis delivery are independent of this touch-only selection.

Pan events include cumulative offsets, per-callback deltas, and velocity, so rendering frameworks
do not need to derive gesture recognition from XComponent touch points.

Gesture handles are owned by the active render and are detached and disposed with that render.

## Optional mouse, keyboard, and drag/drop support

Raw XComponent keyboard and pointer input are available with the default features.
The `mouse` feature forwards `ohos-xcomponent-binding/api-18`, exposing
`openharmony_ability::xcomponent::MouseAction::Cancel` for native mouse
cancellation. It is opt-in and does not enable `keyboard`, `stylus`, or `drag`.
Consumers can use the re-exported XComponent types without a direct binding dependency:

```toml
openharmony-ability = { version = "1.0.0-beta.3", features = ["mouse"] }
```

The feature also forwards ArkUI `api-17` for native wheel-step queries.
`AxisEventData::scroll_step` is zero when the platform cannot report a discrete
step; callers must not interpret zero as one detent. `AxisEventData` is
non-exhaustive: consume framework snapshots and include `..` in destructuring
patterns instead of constructing public struct literals.

Enhanced ArkUI keyboard delivery is opt-in through the `keyboard` feature:

```toml
openharmony-ability = { version = "1.0.0-beta.3", features = ["keyboard"] }
```

`keyboard` enables `KeyboardInputDelivery::ArkUi`, `KeyboardEventData`,
`KeyboardEventResponse`, and `ArkUiInputEvent::Key`. It forwards
`ohos-arkui-binding/api-15` and is not part of the default feature set. The
default stream remains raw XComponent input; select
`OpenHarmonyApp::set_keyboard_input_delivery(KeyboardInputDelivery::ArkUi)`
before rendering to receive each physical transition once, including Unicode,
held-key state and `ime_consumed`. Update key state even when consumed, but do not
dispatch the consumed key as a shortcut or hardware text. Input and wakes share
the UI-thread FIFO; do not deduplicate timestamps. Lock state is opt-in through
`api-19` (API 19).
Selecting ArkUI delivery on a runtime below API 14
returns an error. Enabling `drag` does not enable `keyboard`.

The breaking input contract removes `KeyPreIme` and
`ArkUiWithTextInput`. Configure API-26 native key consumption explicitly through
`with_ime_for` and `api-26` before attachment. Editor lifetime changes
emit `TextInputReadyChanged` independently of EGL surface readiness.

Native file drag/drop is opt-in:

```toml
openharmony-ability = { version = "1.0.0-beta.3", features = ["drag"] }
```

The `drag` feature enables `ArkUiInputEvent::Drag`, `DragInputData`, `DragPhase`,
`DragResponse` and `NativeFileDrag`, registers native drag/drop callbacks, and enables
the ArkUI UDMF/image bindings. It is not part of the default feature set.

`NativeFileDrag::node_handle` returns a typed XComponent view. Capture it while the
source surface is retained, then release the surface lock before `start`: starting
a native drag can synchronously reenter input dispatch. Keep the source surface
alive until completion, and drop the drag before releasing the surface. The binding
owns native action disposal, listener removal, data and preview lifetimes.

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
