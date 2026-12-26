# openharmony-ability-plugin-certificate-manager

[English](README.md) | 简体中文

`openharmony-ability-plugin-certificate-manager` 是用户已安装受信任 CA 证书的只读 Rust
facade，与 `@ohos-rs/ability-plugin-certificate-manager` 成对使用。ArkTS 调用
`certificateManager.getAllUserTrustedCertificates()`，只把纯元数据返回给 Rust。

## 契约

| 项 | 值 |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-certificate-manager` |
| ArkTS HAR | `@ohos-rs/ability-plugin-certificate-manager` |
| 插件 ID | `ohos.certificate-manager` |
| 执行模式 | `AsyncBridge` / `invokeAsync` |
| 必需 context | 无 |
| action | `list-user-trusted-certificates` |
| request → response | `ohos.certificate-manager.ListUserTrustedCertificatesRequest {}` → `ListUserTrustedCertificatesResponse { certificates }` |

每个证书摘要包含：

- `uri`：平台证书 URI；
- `certAlias`：证书别名；
- `state`：平台证书状态；
- `subjectName`：证书 subject 名称。

列表来自 API 12 的 `certificateManager.getAllUserTrustedCertificates()`。用户没有安装受信任
CA 证书时，空数组是有效成功结果。平台在数量为 0 时会 resolve 为 `undefined`，插件将它
映射为空列表；非 `undefined` 响应如果缺少 `certList` 或它不是数组，才会报错，而不是静默
当成空列表。

## 权限

调用方必须在 entry module 清单中声明 `ohos.permission.ACCESS_CERT_MANAGER`：

```json5
{
  "module": {
    "requestPermissions": [
      { "name": "ohos.permission.ACCESS_CERT_MANAGER" },
    ],
  },
}
```

这是普通应用可用的 `system_grant` normal 权限；插件不授予权限，也不绕过系统策略。平台
异常（例如 `201`）会返回给调用方。

## 首版范围

只支持只读的用户受信任 CA 列表。以下能力明确不在首版范围：

- `getUserTrustedCertificate` 详情查询和证书二进制内容；
- 私有证书/凭据访问、安装/卸载、签名操作和 `getCertificateStorePath`；
- `certificateManagerDialog` 系统 UI（API 13+）、UKey API（API 22+），以及所有 `cert`
  的 X.509/CRL/CMS/PKCS#12 解析或验证；
- 枚举系统根 CA 证书。

插件不暴露私钥，也不管理证书或系统信任设置。

## 接入

1. 在 `#[ability]` initializer 中注册 Rust 插件：

   ```rust
   use openharmony_ability::OpenHarmonyApp;
   use openharmony_ability_derive::ability;
   use openharmony_ability_plugin_certificate_manager::CertificateManagerBridgePlugin;

   #[ability]
   fn configure_ability(app: OpenHarmonyApp) {
       app.register_plugin(CertificateManagerBridgePlugin)
           .expect("certificate-manager facade must be registered once");
   }
   ```

2. 把 HAR 加入 `oh-package.json5`，并在 `NativeAbility` 子类中通过 `LazyPlugin` 实例化
   `CertificateManagerPlugin`：

   ```ts
   import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
   import { CertificateManagerPlugin } from "@ohos-rs/ability-plugin-certificate-manager";

   export default class EntryAbility extends NativeAbility {
     public bridgePlugins = [new LazyPlugin(() => new CertificateManagerPlugin())];
   }
   ```

两侧必须同时安装；只加 crate 或只加 HAR 会导致桥接调用失败。

## Rust 用法

`CertificateManagerExt` 在 `OpenHarmonyApp` 上提供 `certificate_manager()`。

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_certificate_manager::CertificateManagerExt;

async fn list_user_cas(app: &OpenHarmonyApp) -> Result<()> {
    let certificates = app
        .certificate_manager()?
        .list_user_trusted_certificates()
        .await?;
    println!("count={}", certificates.len());
    for certificate in certificates {
        println!(
            "{} | {} | {}",
            certificate.cert_alias, certificate.subject_name, certificate.state
        );
    }
    Ok(())
}
```

客户端是 worker-safe async facade。`count=0` 是有效结果；调用方必须把空列表当成正常情况，
不要视为错误。

## 开发与排查

ArkTS 校验 request typeName
`ohos.certificate-manager.ListUserTrustedCertificatesRequest`、检查 API 12，并返回
`ohos.certificate-manager.ListUserTrustedCertificatesResponse`。平台异常在抛出前会格式化为
`code: message`，由桥接保留错误文本。

另见[插件开发规范](../../docs/plugin-development-standard.md)和
[HAR README](../../plugins/certificate-manager/README.md)。

## License

可在 [MIT](LICENSE-MIT) 和 [Apache-2.0](LICENSE-APACHE) 之间选择。
