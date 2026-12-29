# openharmony-ability-plugin-updater

[English](README.md) | 简体中文

应用更新桥接 Rust facade，通过 ArkTS 侧注入的 `UpdaterPlatformProvider` 查询更新并触发下载安装。

## 契约

| 项目 | 值 |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-updater` |
| ArkTS HAR | `@ohos-rs/ability-plugin-updater`（HarmonyOS 上选配 `@ohos-rs/ability-plugin-updater-hms`） |
| 插件 ID | `ohos.updater` |
| 执行模式 | `AsyncBridge` / `invokeAsync` |
| 前置 context | `["ability"]` |

## 接入

在已有 `openharmony-ability` 应用中添加依赖，并在 `#[ability]` 初始化时注册 Rust facade：

```toml
[dependencies]
openharmony-ability-plugin-updater = "1.0.0-beta.3"
```

```rust
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_updater::UpdaterBridgePlugin;

#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(UpdaterBridgePlugin)
        .expect("register the plugin once");
}
```

应用还需安装对应 HAR，将 factory 合入已有 `NativeAbility.bridgePlugins`，保留 native module 和页面配置：

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { UpdaterPlugin } from "@ohos-rs/ability-plugin-updater";
import { HmsUpdaterProvider } from "@ohos-rs/ability-plugin-updater-hms";

export default class EntryAbility extends NativeAbility {
  // 纯 OpenHarmony 可注入自定义 UpdaterPlatformProvider 或使用无参默认构造（返回 Unsupported）。
  public bridgePlugins = [new LazyPlugin(() => new UpdaterPlugin(new HmsUpdaterProvider()))];
}
```

HAR 依赖、纯 OpenHarmony 默认行为与自定义 Provider 说明见 [ArkTS README](../../plugins/updater/README.zh-CN.md)。

## Rust 使用方式

在应用已有的 Rust executor/worker 中调用异步函数；不要在 N-API 主线程 `block_on` 等待桥接 future。

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_updater::{UpdaterCheckResponse, UpdaterExt};

async fn check_update(app: &OpenHarmonyApp) -> Result<UpdaterCheckResponse> {
    app.updater()?.check().await
}
```

| Rust API | action | 行为 |
| --- | --- | --- |
| `check` | `check` | 查询更新，返回 `UpdaterCheckResponse`，不弹框。 |
| `download_and_install` | `download-and-install` | 显示系统更新面板，后续流程由平台驱动。 |

## 行为与生命周期

- 无参构造（`new UpdaterPlugin()`）默认使用 `UnsupportedUpdaterPlatformProvider` 并抛出 `Unsupported` 错误；HarmonyOS 上请注入 `@ohos-rs/ability-plugin-updater-hms` 的 `HmsUpdaterProvider`（需具备 AppGallery Kit 与应用市场分发配置），或传入自定义 `UpdaterPlatformProvider`。
- `UpdaterCheckResponse` 返回 `available: bool` 及可选的 `version`、`version_code`；平台调用失败会返回错误。
- `download_and_install` 使用 `BridgeCallOptions::for_user_interaction()`；成功表示系统面板已显示，不代表应用已完成安装。

client 绑定创建时的 bridge session；session 关闭后重新从当前 app 获取。完整契约见 [Rust 源码](src/lib.rs) 及 [插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
