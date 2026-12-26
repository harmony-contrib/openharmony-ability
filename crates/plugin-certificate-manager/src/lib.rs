//! Typed Rust facade for read-only DeviceCertificateKit certificate-manager queries.
//!
//! This crate deliberately depends on the bridge core; the core does not depend on this crate.

use napi_derive_ohos::napi;
use napi_ohos::Result;
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement, BridgePlugin,
    BridgeRuntime, OpenHarmonyApp,
};

pub struct CertificateManagerBridgePlugin;

impl BridgePlugin for CertificateManagerBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.certificate-manager";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] = &[];
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct ListUserTrustedCertificatesRequest {}

impl_bridge_napi_type!(
    ListUserTrustedCertificatesRequest,
    "ohos.certificate-manager.ListUserTrustedCertificatesRequest"
);

#[napi(object)]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct UserTrustedCertificate {
    pub uri: String,
    pub cert_alias: String,
    pub state: bool,
    pub subject_name: String,
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct ListUserTrustedCertificatesResponse {
    pub certificates: Vec<UserTrustedCertificate>,
}

impl_bridge_napi_type!(
    ListUserTrustedCertificatesResponse,
    "ohos.certificate-manager.ListUserTrustedCertificatesResponse"
);

/// Worker-safe client for read-only DeviceCertificateKit certificate-manager queries.
#[derive(Clone)]
pub struct CertificateManagerClient {
    bridge: BridgeRuntime,
}

impl CertificateManagerClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self {
            bridge: app.bridge()?,
        })
    }

    /// Lists all user-installed trusted CA certificates.
    ///
    /// An empty vector is a valid successful result when the user has no trusted CA certificates.
    /// The consumer must declare `ohos.permission.ACCESS_CERT_MANAGER`.
    pub async fn list_user_trusted_certificates(&self) -> Result<Vec<UserTrustedCertificate>> {
        let response = self
            .bridge
            .call_async::<
                CertificateManagerBridgePlugin,
                ListUserTrustedCertificatesRequest,
                ListUserTrustedCertificatesResponse,
            >(
                "list-user-trusted-certificates",
                ListUserTrustedCertificatesRequest {},
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.certificates)
    }
}

/// Extension trait supplied by the certificate-manager plugin, never by `openharmony-ability` core.
pub trait CertificateManagerExt {
    fn certificate_manager(&self) -> Result<CertificateManagerClient>;
}

impl CertificateManagerExt for OpenHarmonyApp {
    fn certificate_manager(&self) -> Result<CertificateManagerClient> {
        CertificateManagerClient::new(self)
    }
}

#[cfg(test)]
mod tests {
    use super::{
        CertificateManagerBridgePlugin, CertificateManagerClient,
        ListUserTrustedCertificatesRequest, ListUserTrustedCertificatesResponse,
        UserTrustedCertificate,
    };
    use openharmony_ability::{BridgeNapiType, BridgePlugin};

    fn assert_send_sync_clone<T: Send + Sync + Clone>() {}

    #[test]
    fn certificate_manager_client_is_worker_safe_and_context_free() {
        assert_send_sync_clone::<CertificateManagerClient>();
        assert_eq!(
            CertificateManagerBridgePlugin::ID,
            "ohos.certificate-manager"
        );
        assert!(CertificateManagerBridgePlugin::REQUIRED_CONTEXTS.is_empty());
    }

    #[test]
    fn certificate_manager_uses_stable_named_napi_contracts() {
        assert_eq!(
            <ListUserTrustedCertificatesRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.certificate-manager.ListUserTrustedCertificatesRequest"
        );
        assert_eq!(
            <ListUserTrustedCertificatesResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.certificate-manager.ListUserTrustedCertificatesResponse"
        );
    }

    #[test]
    fn certificate_summary_preserves_all_fields() {
        let certificate = UserTrustedCertificate {
            uri: "cert-uri".into(),
            cert_alias: "Example CA".into(),
            state: true,
            subject_name: "CN=Example CA".into(),
        };
        assert_eq!(certificate.uri, "cert-uri");
        assert_eq!(certificate.cert_alias, "Example CA");
        assert!(certificate.state);
        assert_eq!(certificate.subject_name, "CN=Example CA");
    }

    #[test]
    fn empty_certificate_list_is_valid() {
        let response = ListUserTrustedCertificatesResponse {
            certificates: Vec::new(),
        };
        assert!(response.certificates.is_empty());
    }
}
