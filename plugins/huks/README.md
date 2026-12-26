# @ohos-rs/ability-plugin-huks

English | [简体中文](README.zh-CN.md)

ArkTS registration half of the paired `ohos.huks` plugin. It exports
`HuksPlugin` for `BridgeHost` identity matching; no HUKS operation uses an
ArkTS bridge action.

## Contract

| Field | Value |
| --- | --- |
| Plugin ID | `ohos.huks` |
| Execution mode | `AsyncBridge` registration identity |
| Required context | none |
| Bridge actions | none |

`invokeAsync` rejects unknown actions with the message that HUKS uses the
native Rust facade. All HUKS calls are made by `HuksClient` in
`openharmony-ability-plugin-huks` through `ohos-huks-binding`.

## Integration

```ts
import { LazyPlugin } from "@ohos-rs/ability";
import { HuksPlugin } from "@ohos-rs/ability-plugin-huks";

const bridgePlugins = [new LazyPlugin(() => new HuksPlugin())];
```

Register the matching `HuksBridgePlugin` from the Rust crate. The plugin needs
no Context and no permission. Use the
[crate README](../../crates/plugin-huks/README.md) for the Rust API.

See the [plugin development standard](../../docs/plugin-development-standard.md).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
