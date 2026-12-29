# @ohos-rs/ability-plugin-updater

[English](README.md) | 简体中文

纯 OpenHarmony 应用更新桥接插件（零 `@hms.*` 导入），通过注入的 `UpdaterPlatformProvider`
查询更新并触发下载安装。

这是 [`openharmony-ability-plugin-updater`](../../crates/plugin-updater/README.zh-CN.md) 的 ArkTS 平台实现。
默认使用 `UnsupportedUpdaterPlatformProvider`；在 HarmonyOS 上可安装
`@ohos-rs/ability-plugin-updater-hms` 并注入 `new HmsUpdaterProvider()`，或在纯 OpenHarmony 上注入自定义
`UpdaterPlatformProvider`。

## Install

```bash
ohpm install @ohos-rs/ability-plugin-updater
```

## 装配

在应用 `oh-package.json5` 中添加同版本依赖；仓库内部依赖继续使用 `workspace:*`：

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.3",
    "@ohos-rs/ability-plugin-updater": "1.0.0-beta.3"
  }
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { UpdaterPlugin } from "@ohos-rs/ability-plugin-updater";
import { HmsUpdaterProvider } from "@ohos-rs/ability-plugin-updater-hms";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new UpdaterPlugin(new HmsUpdaterProvider()))];
}
```

在纯 OpenHarmony 目标上，可传入自定义 `UpdaterPlatformProvider`（`new UpdaterPlugin(customProvider)` 或
`new UpdaterPlugin({ provider: customProvider })`）；无参构造默认回退到
`UnsupportedUpdaterPlatformProvider`。

将 factory 合入已有 Ability，保留 native module 与页面配置。每个 session 创建新实例，不跨 Host 复用。Rust 侧还需在 `#[ability]` 中注册 `UpdaterBridgePlugin`，完整示例见 [Rust facade README](../../crates/plugin-updater/README.zh-CN.md)。

## Plugin 契约

| 字段 | 值 |
| --- | --- |
| `id` | `ohos.updater` |
| `execution` | `async` |
| `requires` | `["ability"]` |

| Rust API | action | 行为 |
| --- | --- | --- |
| `check` | `check` | 查询更新，返回 `UpdaterCheckResponse`，不弹框。 |
| `download_and_install` | `download-and-install` | 显示系统更新面板，后续流程由平台驱动。 |

业务通过 Rust facade 调用，Host 分发具名 N-API 请求和响应；平台对象留在 ArkTS。

## 运行限制

- 默认无参构造（`new UpdaterPlugin()`）使用 `UnsupportedUpdaterPlatformProvider` 并抛出 `Unsupported` 错误；HarmonyOS 上请注入 `@ohos-rs/ability-plugin-updater-hms` 的 `HmsUpdaterProvider`（需具备 AppGallery Kit 与应用市场分发配置），或注入自定义 `UpdaterPlatformProvider`。
- `UpdaterCheckResponse` 返回 `available: bool` 及可选的 `version`、`version_code`；平台调用失败会返回错误。
- `download_and_install` 使用 `BridgeCallOptions::for_user_interaction()`；成功表示系统面板已显示，不代表应用已完成安装。

当前实现见 [插件源码](src/main/ets/UpdaterPlugin.ets)，完整规范见 [插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
