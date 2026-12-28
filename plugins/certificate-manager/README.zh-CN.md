# @ohos-rs/ability-plugin-certificate-manager

[English](README.md) | 简体中文

`ohos.certificate-manager` 成对插件的 ArkTS 半边。它导出 `CertificateManagerPlugin`，通过
`certificateManager.getAllUserTrustedCertificates` 处理只读的
`list-user-trusted-certificates` action。

## 安装

```bash
ohpm install @ohos-rs/ability-plugin-certificate-manager
```

## 契约

| 项 | 值 |
| --- | --- |
| 插件 ID | `ohos.certificate-manager` |
| 执行模式 | `AsyncBridge` / `invokeAsync` |
| 必需 context | 无 |
| action | `list-user-trusted-certificates` |
| request | `ohos.certificate-manager.ListUserTrustedCertificatesRequest {}` |
| response | `ohos.certificate-manager.ListUserTrustedCertificatesResponse { certificates }` |

每个 `certificates` 条目包含 `uri`、`certAlias`、`state` 和 `subjectName`。响应不包含证书
二进制或私钥。没有安装用户受信任 CA 证书时，空数组是有效成功结果。平台在数量为 0 时会
resolve 为 `undefined`，插件将它映射为空列表；非 `undefined` 响应如果缺少数组类型的
`certList`，插件会报错。

## 权限与 API 级别

`getAllUserTrustedCertificates()` 属于 API 12，需要
`ohos.permission.ACCESS_CERT_MANAGER`。调用方的模块必须声明该权限。插件会检查 API 级别与
桥接会话是否活跃，并把平台异常格式化为 `code: message`。

## 首版范围

只提供用户受信任 CA 列表。详情查询、私有证书/凭据访问、安装/卸载、签名、
`getCertificateStorePath`、API 13+ 的证书管理对话框 UI、UKey API（API 22+）、所有 `cert`
的 X.509/CRL/CMS/PKCS#12 处理，以及系统根 CA 枚举都不在范围内。

## 注册

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { CertificateManagerPlugin } from "@ohos-rs/ability-plugin-certificate-manager";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new CertificateManagerPlugin())];
}
```

在 Rust module 中注册 `openharmony-ability-plugin-certificate-manager` 的
`CertificateManagerBridgePlugin`，并在 entry module 清单中声明
`ohos.permission.ACCESS_CERT_MANAGER`。Rust facade 提供
`CertificateManagerExt::certificate_manager()` 和
`CertificateManagerClient::list_user_trusted_certificates()`。

另见 [Rust crate README](../../crates/plugin-certificate-manager/README.md) 和
[插件开发规范](../../docs/plugin-development-standard.md)。

## License

可在 [MIT](LICENSE-MIT) 和 [Apache-2.0](LICENSE-APACHE) 之间选择。
