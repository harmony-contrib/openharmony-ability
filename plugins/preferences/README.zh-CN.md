# @ohos-rs/ability-plugin-preferences

[English](README.md) | 简体中文

在 HarmonyOS 应用偏好设置中持久化字符串、布尔值和数字。

这是与 [`openharmony-ability-plugin-preferences`](../../crates/plugin-preferences/README.zh-CN.md) 配对的 ArkTS 实现。

## 安装

```bash
ohpm install @ohos-rs/ability-plugin-preferences
```

## 装配

在应用的 `oh-package.json5` 中加入匹配版本；仓库内依赖继续使用 `workspace:*`：

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.12",
    "@ohos-rs/ability-plugin-preferences": "1.0.0-beta.12"
  }
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { PreferencesPlugin } from "@ohos-rs/ability-plugin-preferences";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new PreferencesPlugin())];
}
```

把 factory 合并到现有 Ability，并保留 native module 和页面配置。每个 session 创建新实例，
不要跨 host 复用；在 Rust `#[ability]` 初始化器中注册 `PreferencesBridgePlugin`，见
[Rust facade README](../../crates/plugin-preferences/README.zh-CN.md)。

## 插件契约

| 字段 | 值 |
| --- | --- |
| `id` | `ohos.preferences` |
| `execution` | `async` |
| `requires` | `["ability"]` |
| `actions` | `get`、`put`、`flush`、`delete` |

| Rust API | action | 行为 |
| --- | --- | --- |
| `get`、`get_string`、`get_bool`、`get_number` | `get` | 读取值；缺失或类型不匹配时返回传入的默认值。 |
| `put`、`put_string`、`put_bool`、`put_number` | `put` | 暂存字符串、布尔值或有限数字。 |
| `flush` | `flush` | 持久化指定偏好设置文件的暂存修改。 |
| `delete` | `delete` | 暂存删除某个键。 |

业务通过 Rust facade 调用。Host 分发具名 N-API 请求和响应；平台对象留在 ArkTS。

## 运行限制

- 仅支持 `string`、`bool` 和 `number`。值由 `kind` 和匹配的可选字段表示；非法组合会被拒绝。
- 文件名必须为 1–255 UTF-8 字节且不能包含 `/`；键必须为 1–1024 UTF-8 字节；字符串值上限
  16 MB。平台 `get`、`put`、`delete` 操作作用于内存中的 Preferences 对象；调用 `flush` 后才
  保存到偏好设置文件。
- 基线是 API 12+ 的 ArkTS Preferences 默认 XML 存储模式，不选择 GSKV（API 18+），不使用
  native C API，也不支持多进程并发写入。
- 不需要额外权限。插件每次调用使用 `preferences.getPreferences(context.abilityContext, name)`，
  调用结束后不保留 Preferences、上下文或 Env 对象。
- 平台错误保留数字错误码和消息。键不存在或存储值类型不匹配时，`get` 返回传入的默认值。

见 [插件源码](src/main/ets/PreferencesPlugin.ets) 和 [插件开发规范](../../docs/plugin-development-standard.md)。

## License

可在 [MIT](LICENSE-MIT) 和 [Apache-2.0](LICENSE-APACHE) 之间选择。
