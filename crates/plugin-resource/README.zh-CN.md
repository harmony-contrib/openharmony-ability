# openharmony-ability-plugin-resource

[English](README.md) | 简体中文

`openharmony-ability-plugin-resource` 是 HarmonyOS `resourceManager` 能力的 Rust facade。它与
ArkTS HAR `@ohos-rs/ability-plugin-resource` 成对使用：ArkTS wrapper 在 Ability-scoped `onInstall`
经入站事件推送平台对象，Rust 在同一 N-API callback 内把它转成 native 指针，存入匹配 bridge
registry 注册的 `ResourceBridgePlugin` instance；之后所有
读取（raw file、media、drawable 等）通过 `ohos-resource-manager-binding` 直连 OpenHarmony C API，
不经过 ArkTS。

## 契约

| 项目 | 值 |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-resource` |
| ArkTS HAR | `@ohos-rs/ability-plugin-resource` |
| 插件 ID | `ohos.resource` |
| 执行模式 | 异步（`AsyncBridge` / `invokeAsync`，无出站 action） |
| 前置 context | `ability` |
| 入站事件 | `resource-manager-ready`：`ohos.resource.ResourceManagerRef`（ArkTS 直接传 `resourceManager` 对象）→ `ohos.resource.ResourceManagerReadyResponse { accepted }` |

`ResourceManagerRef` 是 inbound-only 类型：解码时立即调用
`OH_ResourceManager_InitNativeResourceManager` 转成 `NonNull<NativeResourceManager>`，绝不保留
ArkTS 对象引用跨线程。

## 接入

1. 在 native Rust 模块中添加该 crate，并在 `#[ability]` 初始化器内注册 Rust facade：

   ```rust
   use openharmony_ability::OpenHarmonyApp;
   use openharmony_ability_derive::ability;
   use openharmony_ability_plugin_resource::{ResourceBridgePlugin, ResourceExt};

   #[ability]
   fn configure_ability(app: OpenHarmonyApp) {
       app.register_plugin(ResourceBridgePlugin::new())
           .expect("resource Rust facade must be registered exactly once");
   }
   ```

2. ArkTS 侧为每个 Host/session 创建独立 wrapper；native pointer 由匹配的 Rust plugin registry
   instance 持有：

   ```ts
   import { LazyPlugin } from "@ohos-rs/ability";
   import { ResourcePlugin } from "@ohos-rs/ability-plugin-resource";

   // in NativeAbility subclass:
   public bridgePlugins = [
     new LazyPlugin(() => new ResourcePlugin()),
   ];
   ```

3. 业务侧读取：

   ```rust
   use openharmony_ability_plugin_resource::ResourceExt;

   if let Some(manager) = app.resource_manager() {
       let dir = manager.with(|rm| rm.open_dir("", false));
       // ...
   }
   ```

## 时序说明

`OpenHarmonyApp` 在 `module.init` 阶段即从 `initContext` 预置同步化的原生资源管理器，因此只要注册了
`ResourceBridgePlugin`，`app.resource_manager()` 在 `Event::Create` 回调中即可使用；ArkTS wrapper 也会在
`onInstall` 经入站事件刷新该句柄，不依赖 WindowStage 或 DefaultXComponent。

## 线程安全

底层 C API 的 `NativeResourceManager` 读取方法非线程安全，因此 `ResourceManager` 内部持有
`Arc<Mutex<NativeResourceManager>>`，通过 `lock()`、`with(...)` 与 `read_raw_file_into(...)`
自动串行化并发访问。Ability 重建时 plugin 会先清空旧 manager，再接收新 wrapper 的 handle。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
