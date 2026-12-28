# @ohos-rs/ability-plugin-certificate-manager

English | [简体中文](README.zh-CN.md)

ArkTS half of the paired `ohos.certificate-manager` plugin. It exports
`CertificateManagerPlugin`, which handles the read-only
`list-user-trusted-certificates` action through `certificateManager.getAllUserTrustedCertificates`.

## Install

```bash
ohpm install @ohos-rs/ability-plugin-certificate-manager
```

## Contract

| Field | Value |
| --- | --- |
| Plugin ID | `ohos.certificate-manager` |
| Execution | `AsyncBridge` / `invokeAsync` |
| Required context | none |
| Action | `list-user-trusted-certificates` |
| Request | `ohos.certificate-manager.ListUserTrustedCertificatesRequest {}` |
| Response | `ohos.certificate-manager.ListUserTrustedCertificatesResponse { certificates }` |

Each `certificates` entry has `uri`, `certAlias`, `state`, and `subjectName`. The response
does not include certificate bytes or private keys. An empty array is a valid success when no
user trusted CA certificates are installed. The platform resolves `undefined` for a zero
count; that becomes an empty list. A non-`undefined` result missing an array `certList` is
reported as an error.

## Permission and API level

`getAllUserTrustedCertificates()` is API 12 and requires
`ohos.permission.ACCESS_CERT_MANAGER`. The consuming module must declare that permission.
The plugin checks the API level and active bridge state, and formats platform errors with
their code and message.

## First-version scope

Only the user trusted CA list is available. Detail lookup, private certificate/credential
access, install/remove, signing, `getCertificateStorePath`, the API 13+ certificate manager
dialog UI, UKey APIs (API 22+), all `cert` X.509/CRL/CMS/PKCS#12 processing, and system root
CA enumeration are out of scope.

## Registration

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { CertificateManagerPlugin } from "@ohos-rs/ability-plugin-certificate-manager";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new CertificateManagerPlugin())];
}
```

Register the matching `CertificateManagerBridgePlugin` from
`openharmony-ability-plugin-certificate-manager` in the Rust module, and declare
`ohos.permission.ACCESS_CERT_MANAGER` in the entry module manifest. The Rust facade exposes
`CertificateManagerExt::certificate_manager()` and
`CertificateManagerClient::list_user_trusted_certificates()`.

See the [Rust crate README](../../crates/plugin-certificate-manager/README.md) and the
[plugin development standard](../../docs/plugin-development-standard.md).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
