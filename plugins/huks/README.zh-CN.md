# @ohos-rs/ability-plugin-huks

[English](README.md) | 简体中文

`ohos.huks` 成对插件的 ArkTS 注册半边。它导出 `HuksPlugin` 供 `BridgeHost` 做注册
身份匹配；HUKS 操作不使用 ArkTS bridge action。

## 契约

| 项 | 值 |
| --- | --- |
| 插件 ID | `ohos.huks` |
| 执行模式 | `AsyncBridge` 注册身份 |
| 必需 context | 无 |
| bridge action | 无 |

`invokeAsync` 会拒绝未知 action，并说明 HUKS 使用 native Rust facade。所有 HUKS 调用
都由 `openharmony-ability-plugin-huks` 的 `HuksClient` 通过 `ohos-huks-binding`
直接完成。

## 接入

```ts
import { LazyPlugin } from "@ohos-rs/ability";
import { HuksPlugin } from "@ohos-rs/ability-plugin-huks";

const plugin = new LazyPlugin(() => new HuksPlugin());
```

在 Rust 中注册对应的 `HuksBridgePlugin`。插件不需要 Context，也不需要权限。Rust
API 见 [crate README](../../crates/plugin-huks/README.zh-CN.md)。

另见[插件开发规范](../../docs/plugin-development-standard.md)。

## License

可在 [MIT](LICENSE-MIT) 和 [Apache-2.0](LICENSE-APACHE) 之间选择。
