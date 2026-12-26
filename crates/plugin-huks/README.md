# openharmony-ability-plugin-huks

English | [简体中文](README.zh-CN.md)

`openharmony-ability-plugin-huks` is a native-only HUKS key lifecycle facade for
Rust applications. It calls the OHOS HUKS C API through `ohos-huks-binding`;
the paired HAR exists only for plugin registration compatibility.

## Contract

| Field | Value |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-huks` |
| ArkTS HAR | `@ohos-rs/ability-plugin-huks` |
| Plugin ID | `ohos.huks` |
| Execution mode | `AsyncBridge` registration identity |
| Required context | none |
| Bridge actions | none |
| Transport | native `OH_Huks_*` through `ohos-huks-binding` |

`HuksBridgePlugin` is registered with the core so the native facade has its
paired HAR identity. `HuksClient` calls HUKS directly and does not use a bridge
request/response typeName. No HUKS platform object, private key, or session
handle crosses N-API.

## Public API

`HuksExt::huks()` attaches the facade to `OpenHarmonyApp`.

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

`HuksClient` methods:

- `is_key_exist(alias)` -> `Result<bool>`
- `generate_key(&GenerateKeyRequest)` -> `Result<()>`
- `delete_key(alias)` -> `Result<()>`
- `export_public_key(alias)` -> `Result<Vec<u8>>`

`GenerateKeyRequest` accepts typed HUKS enums (`HuksKeyAlg`, `HuksKeyPurpose`,
`HuksKeyDigest`, `HuksKeyPadding`, `HuksCipherMode`) and optional key size,
digest, padding, and block mode. It does not expose raw `ParamSet` objects or
arbitrary tags. HUKS remains the authority on whether a combination is valid.

Aliases are app-scoped HUKS aliases: non-empty and at most 64 bytes.
`export_public_key` uses an empty native parameter set; this was verified on
API26. Only public-key bytes leave the client. Private keys and symmetric key
material are never exported by this API.

Errors are `HuksError::InvalidRequest` for local validation, or
`HuksError::Native` carrying the original HUKS code and message. The error type
converts to `napi_ohos::Error` for N-API entry points.

## Dependency note

This first version depends on published `ohos-huks-binding 0.1.3`.
Its convenience `ParamSetBuilder::algorithm` / `purposes` / `digest` /
`padding` / `block_mode` setters cast Rust enum discriminants instead of using
the native `OH_Huks_*` constants. The upstream issue is
[ohos-rs/ohos-native-bindings#252](https://github.com/ohos-rs/ohos-native-bindings/issues/252)
with fix
[#253](https://github.com/ohos-rs/ohos-native-bindings/pull/253).

The plugin's internal parameter builder therefore converts every enum through
the generated `From` implementation while adding tags (`u32::from(...)`). Do
not replace this with the 0.1.3 convenience setters until a fixed release is
available. Once it is released, the workaround can be removed without changing
the public API.

## First-version scope

Supported: key existence, RSA/AES/etc. key generation through the typed request,
deletion, and public-key export.

Out of scope: import, sign/verify, encrypt/decrypt, multi-step sessions,
attestation, wrapped-key operations, list aliases, key properties, UKey, and
user-authentication flows. No permission is needed for the exposed operations;
`ATTEST_KEY` is not requested.

## Integration

1. Register the Rust plugin:

   ```rust
   app.register_plugin(HuksBridgePlugin)
       .expect("huks facade must be registered once");
   ```

2. Add the HAR and register `HuksPlugin` through `LazyPlugin` (see the
   [HAR README](../../plugins/huks/README.md)).

3. Use `app.huks()` from Rust. There are no ArkTS bridge actions to call.

The plugin is `AsyncBridge` for registration compatibility, but its methods are
blocking native HUKS calls; callers choose their worker/executor.

## Verification and limits

Host unit tests cover plugin identity/context, purpose bitmask aggregation, and
generate-request validation. They do not call HUKS. Real generation, existence,
public-key export, and deletion require a device and are exercised by demo
PLATFORM-25 on API26.

See the [plugin development standard](../../docs/plugin-development-standard.md).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
