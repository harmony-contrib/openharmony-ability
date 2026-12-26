# openharmony-ability-plugin-certificate-manager

English | [简体中文](README.zh-CN.md)

`openharmony-ability-plugin-certificate-manager` is the read-only Rust facade for user-installed
trusted CA certificates, paired with `@ohos-rs/ability-plugin-certificate-manager`. ArkTS calls
`certificateManager.getAllUserTrustedCertificates()` and returns plain metadata to Rust.

## Contract

| Field | Value |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-certificate-manager` |
| ArkTS HAR | `@ohos-rs/ability-plugin-certificate-manager` |
| Plugin ID | `ohos.certificate-manager` |
| Execution | `AsyncBridge` / `invokeAsync` |
| Required context | none |
| Action | `list-user-trusted-certificates` |
| Request → response | `ohos.certificate-manager.ListUserTrustedCertificatesRequest {}` → `ListUserTrustedCertificatesResponse { certificates }` |

Each certificate summary contains:

- `uri`: the platform certificate URI;
- `certAlias`: the certificate alias;
- `state`: the platform certificate state;
- `subjectName`: the certificate subject name.

The list comes from the API 12 `certificateManager.getAllUserTrustedCertificates()` method.
An empty vector is a valid successful result when the user has not installed a trusted CA
certificate. The platform resolves `undefined` when the count is zero; the plugin maps that
to an empty list. A non-`undefined` result whose `certList` is missing or not an array is
treated as an error rather than silently converted to an empty list.

## Permission

Consumers must declare `ohos.permission.ACCESS_CERT_MANAGER` in the entry module manifest:

```json5
{
  "module": {
    "requestPermissions": [
      { "name": "ohos.permission.ACCESS_CERT_MANAGER" },
    ],
  },
}
```

This is a normal `system_grant` permission available to applications; the plugin does not
grant permissions or bypass system policy. Platform errors such as `201` are returned to the
caller.

## First-version scope

Only the read-only user trusted CA listing is supported. The following are deliberately
excluded from the first version:

- `getUserTrustedCertificate` detail lookup and certificate binary bodies;
- private certificate or credential access, installation/removal, signing operations, and
  `getCertificateStorePath`;
- `certificateManagerDialog` system UI (API 13+), UKey APIs (API 22+), and all `cert`
  X.509/CRL/CMS/PKCS#12 parsing or validation;
- enumerating system root CA certificates.

The plugin does not expose private keys and does not manage certificates or system trust
settings.

## Integration

1. Register the Rust plugin in the `#[ability]` initializer:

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

2. Add the HAR to `oh-package.json5` and install a fresh `CertificateManagerPlugin` through
   `LazyPlugin` in the `NativeAbility` subclass:

   ```ts
   import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
   import { CertificateManagerPlugin } from "@ohos-rs/ability-plugin-certificate-manager";

   export default class EntryAbility extends NativeAbility {
     public bridgePlugins = [new LazyPlugin(() => new CertificateManagerPlugin())];
   }
   ```

Both sides must be installed; adding only the crate or only the HAR fails the bridge call.

## Rust usage

`CertificateManagerExt` adds `certificate_manager()` to `OpenHarmonyApp`.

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

The client is a worker-safe async facade. `count=0` is valid; callers must handle an empty
list without treating it as an error.

## Development and troubleshooting

ArkTS validates the request typeName
`ohos.certificate-manager.ListUserTrustedCertificatesRequest`, checks API 12, and returns
`ohos.certificate-manager.ListUserTrustedCertificatesResponse`. Platform errors are formatted
with their `code: message` before being thrown so the bridge preserves the error text.

See the [plugin development standard](../../docs/plugin-development-standard.md) and the
[HAR README](../../plugins/certificate-manager/README.md).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
