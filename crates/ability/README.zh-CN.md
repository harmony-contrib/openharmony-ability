# openharmony-ability

[English](README.md) | 简体中文

## 简介

`openharmony-ability` 是本仓库的 Rust runtime crate，为 OpenHarmony/HarmonyNext native 应用提供生命周期和运行时辅助能力。

## 运行时上下文

`NativeAbility` 在任何组件渲染前打开 module/session 桥接，并向 native 传入 ArkTS init context。
Rust 的 `OpenHarmonyApp` 通过 `init_context()`、`module_name()`、`base_path()`、`cache_path()`、
`temp_path()`、`pref_path()`、`preferred_locales()` 读取 `moduleName`、`basePath`（`filesDir`）、
`cachePath`（`cacheDir`）、`tempPath`（`tempDir`）、`prefPath`（`preferencesDir`）、`preferredLocales`。
当前 registry 注册的 `ResourceBridgePlugin` 持有原生 `resourceManager`
指针，应用通过 `OpenHarmonyApp` 上的 `ResourceExt` 访问。

## 在 Rust 中访问 ArkTS 对象

可以从任意线程发起调用并使用 `.await` 等待结果。运行时将同步回调排到 N-API/UI 线程，
在执行时获取对象。`Env` 和 ArkTS 对象仅供回调内使用。请返回 Rust 自有数据，避免阻塞 UI 线程。

| OpenHarmonyApp 方法 | 回调接收的对象 |
| --- | --- |
| `with_ability_context` | 会话所属的 UIAbilityContext，Ability 激活后即可使用 |
| `with_window_stage` | 当前 Ability 的有效 WindowStage |
| `with_window`、`with_window_for` | 组件所在窗口或指定托管窗口的 ArkTS Window |
| `with_ui_context`、`with_ui_context_for` | 组件所在窗口或指定托管窗口的 UIContext |

逻辑 ID `0` 代表当前模块组件所在的窗口，也适用于组件挂在子窗口的情况。
其他窗口使用 `create_os_window` 返回的逻辑 ID，也可以从 `Event::SubWindowSurfaceCreate(id)`
获取。宿主不存在、窗口属于其他模块、会话结束或 HAR 缺少对应绑定时，调用会返回错误。

```rust
use openharmony_ability::{
    napi_ohos::{bindgen_prelude::{Function, JsObjectValue, Object}, Result},
    OpenHarmonyApp,
};

async fn show_saved(app: &OpenHarmonyApp) -> Result<()> {
    app.with_ui_context(|env, ui| {
        let get_prompt: Function<'_, (), Object<'_>> = ui.get_named_property("getPromptAction")?;
        let prompt = get_prompt.apply(ui, ())?;
        let show: Function<'_, Object<'_>, ()> = prompt.get_named_property("showToast")?;
        let mut options = Object::new(env)?;
        options.set_named_property("message", "Saved")?;
        show.apply(prompt, options)
    })
    .await
}
```

调用返回 Promise 的接口时，使用 `with_ui_context_promise(callback)` 或
`with_ui_context_promise_for(id, callback)`。同步回调返回 `Result<PromiseRaw<'_, T>>`，
等待 Rust Future 得到 `Result<T>`。Promise 拒绝会转换为错误。会话结束时 Rust 停止等待，
平台已启动的操作仍可能完成。

## 渲染面就绪与节点句柄

窗口创建完成时，渲染面可能尚未就绪。使用 `app.wait_for_surface(id).await?` 等待渲染面激活，
无需轮询。丢弃 Future 会移除对应的等待者。如果已有 `raw_window_handle::RawWindowHandle`，
可以用 `app.window_id_for_handle(handle)` 反查该应用当前挂载的逻辑窗口 ID。

组件根节点挂载后，可通过 `with_root_frame_node`（主组件窗口 `0`）或
`with_root_frame_node_for(id, ...)` 使用当前会话的节点接口和根节点句柄操作子节点。
这里的 Rust 闭包在调用方的执行器上运行，支持异步等待节点操作。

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

使用同一会话的 `nodes.dispose(child).await?` 移除容器。借用的根节点不能移动或销毁。
根节点卸载后，关联句柄失效。

## XComponent 输入

`Event::Input` 区分原始 XComponent 输入与 Rust 自有的 ArkUI 语义事件：

- `InputEvent::XComponent` 包含原始按键、鼠标和可选触摸事件。
- `InputEvent::ArkUi` 包含独立持有数据的轴事件与系统识别手势。callback 范围内的 ArkUI 指针不会逃逸到业务状态；
  每个事件快照包括位置、设备/工具信息、时间戳、触点数和主指针 ID。
- 渲染前通过 `OpenHarmonyApp::set_touch_input_delivery` 选择原始触摸、ArkUI 手势或两者。
  鼠标/按键与轴事件投递独立于触摸选择。

Pan 事件提供累计偏移、每次回调的增量和速度，渲染框架无需自行从原始触点识别手势。

手势 handle 由活动 render 持有，随 render 一起移除和释放。

## 可选鼠标、键盘与拖放支持

默认 feature 提供原始 XComponent 键盘和指针输入。`mouse` 转发
`ohos-xcomponent-binding/api-18`，通过
`openharmony_ability::xcomponent::MouseAction::Cancel` 暴露原生鼠标取消事件。
它为显式启用项，不会同时启用 `keyboard`、`stylus` 或 `drag`。
使用重导出的类型即可，无需直接依赖 binding：

```toml
openharmony-ability = { version = "1.0.0-beta.3", features = ["mouse"] }
```

通过 `keyboard` 显式启用增强 ArkUI 键盘输入：

```toml
openharmony-ability = { version = "1.0.0-beta.3", features = ["keyboard"] }
```

`keyboard` 提供 `KeyboardInputDelivery::ArkUi`、`KeyboardEventData`、
`KeyboardEventResponse` 和 `ArkUiInputEvent::Key`，转发
`ohos-arkui-binding/api-15`，不在默认 feature 中。
默认仍投递原始 XComponent 输入；渲染前调用
`OpenHarmonyApp::set_keyboard_input_delivery(KeyboardInputDelivery::ArkUi)`，
即可接收单次按键事件（含 Unicode、按住状态和 `ime_consumed`）。
`api-19` 可选启用 API 19 键盘锁定状态查询，`api-26` 可选启用 API 26 原生 IME 按键消费。
运行时低于 API 14 时选择 ArkUI 投递会返回错误。`drag` 不会自动启用 `keyboard`。

原生文件拖放也需显式启用：

```toml
openharmony-ability = { version = "1.0.0-beta.3", features = ["drag"] }
```

`drag` 提供 `ArkUiInputEvent::Drag`、`DragInputData`、`DragPhase`、
`DragResponse`、`NativeFileDrag`，注册原生拖放回调，并启用 ArkUI UDMF/image bindings。
它不在默认 feature 中。

`NativeFileDrag::node_handle` 返回具名 XComponent view。在源 surface 存活时取得它，
再释放 surface 锁后调用 `start`，因为启动原生拖放可能同步重入输入分发。
保持源 surface 存活至操作结束，并在释放 surface 前 drop drag。
binding 负责 action 释放、监听移除，以及数据与预览的生命周期。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
