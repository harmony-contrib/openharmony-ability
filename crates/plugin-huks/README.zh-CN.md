# openharmony-ability-plugin-huks

[English](README.md) | 简体中文

`openharmony-ability-plugin-huks` 是面向 Rust 应用的 native-only HUKS 密钥生命周期
facade。它通过 `ohos-huks-binding` 调用 OHOS HUKS C API；配套 HAR 只用于保持插件注册兼容。

## 契约

| 项 | 值 |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-huks` |
| ArkTS HAR | `@ohos-rs/ability-plugin-huks` |
| 插件 ID | `ohos.huks` |
| 执行模式 | `AsyncBridge` 注册身份 |
| 必需 context | 无 |
| bridge action | 无 |
| 传输 | 通过 `ohos-huks-binding` 直接调用 native `OH_Huks_*` |

注册 `HuksBridgePlugin` 只是为了让 native facade 具备匹配的 HAR 注册身份。
`HuksClient` 直接调用 HUKS，不使用桥接 request/response typeName。HUKS 平台对象、
私钥和会话 handle 都不会跨 N-API。

## 公开 API

`HuksExt::huks()` 把 facade 挂到 `OpenHarmonyApp` 上。

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_huks::{
    GenerateKeyRequest, HuksExt, HuksKeyAlg, HuksKeyDigest, HuksKeyPadding, HuksKeyPurpose,
};

fn make_key(app: &OpenHarmonyApp) -> Result<()> {
    let huks = app.huks()?;
    let request = GenerateKeyRequest {
        alias: "app-signing-key".into(),
        algorithm: HuksKeyAlg::Rsa,
        purposes: vec![HuksKeyPurpose::Sign, HuksKeyPurpose::Verify],
        key_size: Some(2048),
        digest: Some(HuksKeyDigest::Sha256),
        padding: Some(HuksKeyPadding::Pss),
        block_mode: None,
    };
    huks.generate_key(&request)?;
    let public_key = huks.export_public_key("app-signing-key")?;
    println!("public key bytes: {}", public_key.len());
    Ok(())
}
```

`HuksClient` 方法：

- `is_key_exist(alias)` -> `Result<bool>`
- `generate_key(&GenerateKeyRequest)` -> `Result<()>`
- `delete_key(alias)` -> `Result<()>`
- `export_public_key(alias)` -> `Result<Vec<u8>>`

`GenerateKeyRequest` 接收 typed HUKS 枚举（`HuksKeyAlg`、`HuksKeyPurpose`、
`HuksKeyDigest`、`HuksKeyPadding`、`HuksCipherMode`）以及可选的 key size、
digest、padding、block mode，不暴露原始 `ParamSet` 或任意 tag。组合是否合法仍由
HUKS 决定。

alias 是应用隔离的 HUKS alias，必须非空且不超过 64 字节。`export_public_key`
使用空 native 参数集，已在 API26 验证。客户端只返回公钥字节，不会导出私钥或对称
密钥内容。

错误分为本地校验的 `HuksError::InvalidRequest` 和保留 HUKS 原始错误码/消息的
`HuksError::Native`；错误类型可按需转换为 `napi_ohos::Error`。

## 依赖说明

首版依赖已发布的 `ohos-huks-binding 0.1.3`。它的 convenience
`ParamSetBuilder::algorithm` / `purposes` / `digest` / `padding` /
`block_mode` 用 Rust discriminant 代替 native `OH_Huks_*` 常量。上游 issue 是
[ohos-rs/ohos-native-bindings#252](https://github.com/ohos-rs/ohos-native-bindings/issues/252)，
修复 PR 是
[#253](https://github.com/ohos-rs/ohos-native-bindings/pull/253)。

因此本插件的内部参数构造器通过生成的 `From` 转换并用 `u32::from(...)` 添加每个
enum tag。在修复版发布前，不要替换成 0.1.3 的 convenience setter。修复版发布后
可以去掉这个 workaround，公开 API 不变。

## 首版范围

支持：key 存在性检查、通过 typed request 生成 RSA/AES 等密钥、删除、导出公钥。

不包含：import、sign/verify、encrypt/decrypt、多段 session、attestation、wrapped-key
操作、alias 列表、key properties、UKey、用户认证流程。暴露的操作不需要权限，也
不会请求 `ATTEST_KEY`。

## 接入

1. 注册 Rust 插件：

   ```rust
   app.register_plugin(HuksBridgePlugin)
       .expect("huks facade must be registered once");
   ```

2. 添加 HAR 并通过 `LazyPlugin` 注册 `HuksPlugin`（见
   [HAR README](../../plugins/huks/README.zh-CN.md)）。

3. 在 Rust 中调用 `app.huks()`。没有 ArkTS bridge action 需要调用。

插件为注册兼容使用 `AsyncBridge`，但方法是阻塞的 native HUKS 调用，由调用方选择
worker/executor。

## 验证与限制

host 单测覆盖插件身份/context、purpose 位掩码聚合和 generate request 校验，不调用
HUKS。真实生成、存在性、公钥导出和删除需要设备，由 API26 demo PLATFORM-25 验证。

另见[插件开发规范](../../docs/plugin-development-standard.md)。

## License

可在 [MIT](LICENSE-MIT) 和 [Apache-2.0](LICENSE-APACHE) 之间选择。
