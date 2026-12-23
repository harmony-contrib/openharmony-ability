# openharmony-ability-plugin-preferences

[English](README.md) | 简体中文

使用 HarmonyOS 应用偏好设置持久化字符串、布尔值和数字。

## 契约

| 字段 | 值 |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-preferences` |
| ArkTS HAR | `@ohos-rs/ability-plugin-preferences` |
| 插件 ID | `ohos.preferences` |
| 执行模式 | `AsyncBridge` / `invokeAsync` |
| 必需上下文 | `ability` |

## 集成

在现有 `openharmony-ability` 应用中加入依赖，并在 `#[ability]` 初始化器中注册 Rust facade：

```toml
[dependencies]
openharmony-ability-plugin-preferences = "1.0.0-beta.12"
```

```rust
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_preferences::PreferencesBridgePlugin;

#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(PreferencesBridgePlugin)
        .expect("register the plugin once");
}
```

安装配套 HAR，并把 factory 合并到现有 `NativeAbility.bridgePlugins` 中，保留应用的 native module 和页面配置：

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { PreferencesPlugin } from "@ohos-rs/ability-plugin-preferences";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new PreferencesPlugin())];
}
```

HAR 依赖和平台实现见 [ArkTS README](../../plugins/preferences/README.zh-CN.md)。

## Rust 用法

请从应用的 Rust executor/worker 调用异步函数；不要在 N-API 主线程上 `block_on` 桥接 future。

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_preferences::PreferencesExt;

async fn remember_tab(app: &OpenHarmonyApp) -> Result<()> {
    let preferences = app.preferences()?;
    preferences
        .put_string("bridge-lab-demo", "last_tab", "platform")
        .await?;
    preferences.flush("bridge-lab-demo").await?;
    let tab = preferences
        .get_string("bridge-lab-demo", "last_tab", "bridge")
        .await?;
    tracing::info!(last_tab = %tab);
    Ok(())
}
```

| Rust API | action | 行为 |
| --- | --- | --- |
| `get`、`get_string`、`get_bool`、`get_number` | `get` | 读取值；键不存在或类型不匹配时返回传入的默认值。 |
| `put`、`put_string`、`put_bool`、`put_number` | `put` | 暂存字符串、布尔值或有限数字；调用 `flush` 后持久化。 |
| `flush` | `flush` | 把指定偏好设置文件的暂存修改持久化。 |
| `delete` | `delete` | 暂存删除某个键；调用 `flush` 后持久化。 |

## 行为与生命周期

- 值仅支持 `string`、`bool` 和 `number`（`PreferenceValue`）。文件名必须为 1–255 UTF-8 字节且
  不能包含 `/`；键必须为 1–1024 UTF-8 字节；字符串值上限 16 MB；数字必须有限。
- 本插件在 API 12+ 使用 ArkTS Preferences 默认的 XML 存储模式，不选择 GSKV（API 18+），也
  不使用 native C API。XML 修改在 `flush` 前只存在内存中，不支持多进程并发写入。
- `get` 遵循 HarmonyOS Preferences 语义：缺失的键或其他类型的值返回传入的默认值。类型化 helper 还会拒绝返回类型不符的响应。
- `put` 和 `delete` 在 `flush(name)` 成功前只修改内存中的 Preferences 对象。平台调用失败会保留数字错误码和消息。
- 不需要额外权限。每次调用通过 Ability 上下文获取平台 Preferences 对象，不缓存 ArkTS 对象或上下文；插件不保存 per-session 状态。
- 偏好设置文件位于应用沙箱内，由显式 `name` 参数指定。

Client 绑定构造时活跃的 bridge session；session 结束后应重新获取 client。完整契约见
[Rust 源码](src/lib.rs) 和 [插件开发规范](../../docs/plugin-development-standard.md)。

## License

可在 [MIT](LICENSE-MIT) 和 [Apache-2.0](LICENSE-APACHE) 之间选择。
