//! Native-only HUKS key lifecycle facade.
//!
//! The paired HAR supplies registration identity, not a second data transport.
//! HUKS operations execute in Rust through `ohos-huks-binding`; no HUKS
//! platform object, private key, or session handle crosses the bridge.

use std::fmt;

use ohos_huks_binding::{HuksAlias, HuksError as NativeHuksError, HuksTag, ParamSet};
use openharmony_ability::{AsyncBridge, BridgeContextRequirement, BridgePlugin, OpenHarmonyApp};

pub use ohos_huks_binding::{
    HuksCipherMode, HuksKeyAlg, HuksKeyDigest, HuksKeyPadding, HuksKeyPurpose,
};

#[derive(Default)]
pub struct HuksBridgePlugin;

impl BridgePlugin for HuksBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.huks";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] = &[];
}

/// A HUKS failure, preserving the native error code and message in [`Self::Native`].
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum HuksError {
    InvalidRequest(String),
    Native(NativeHuksError),
}

impl fmt::Display for HuksError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidRequest(message) => f.write_str(message),
            Self::Native(error) => write!(f, "{error}"),
        }
    }
}

impl std::error::Error for HuksError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Native(error) => Some(error),
            Self::InvalidRequest(_) => None,
        }
    }
}

impl From<NativeHuksError> for HuksError {
    fn from(error: NativeHuksError) -> Self {
        Self::Native(error)
    }
}

impl From<HuksError> for napi_ohos::Error {
    fn from(error: HuksError) -> Self {
        Self::from_reason(error.to_string())
    }
}

pub type Result<T> = std::result::Result<T, HuksError>;

/// Typed parameters for [`HuksClient::generate_key`].
///
/// The optional fields are added to the native parameter set only when set.
/// HUKS remains the authority on which algorithm, purpose, digest, padding,
/// and key size combinations are valid.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GenerateKeyRequest {
    pub alias: String,
    pub algorithm: HuksKeyAlg,
    pub purposes: Vec<HuksKeyPurpose>,
    pub key_size: Option<u32>,
    pub digest: Option<HuksKeyDigest>,
    pub padding: Option<HuksKeyPadding>,
    pub block_mode: Option<HuksCipherMode>,
}

#[derive(Clone, Copy, Debug, Default)]
pub struct HuksClient;

impl HuksClient {
    pub fn new(_app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self)
    }

    pub fn is_key_exist(&self, alias: &str) -> Result<bool> {
        let alias = HuksAlias::new(alias.as_bytes())?;
        Ok(alias.exists()?)
    }

    pub fn generate_key(&self, request: &GenerateKeyRequest) -> Result<()> {
        validate_generate_request(request)?;
        let alias = HuksAlias::new(request.alias.as_bytes())?;
        let params = generate_params(request)?;
        alias.generate(&params)?;
        Ok(())
    }

    pub fn delete_key(&self, alias: &str) -> Result<()> {
        let alias = HuksAlias::new(alias.as_bytes())?;
        alias.delete()?;
        Ok(())
    }

    pub fn export_public_key(&self, alias: &str) -> Result<Vec<u8>> {
        let alias = HuksAlias::new(alias.as_bytes())?;
        let params = ParamSet::empty()?;
        Ok(alias.export_public_key(&params)?)
    }
}

pub trait HuksExt {
    fn huks(&self) -> Result<HuksClient>;
}

impl HuksExt for OpenHarmonyApp {
    fn huks(&self) -> Result<HuksClient> {
        HuksClient::new(self)
    }
}

fn purpose_bits(purposes: &[HuksKeyPurpose]) -> u32 {
    purposes
        .iter()
        .copied()
        .fold(0, |bits, purpose| bits | u32::from(purpose))
}

fn validate_generate_request(request: &GenerateKeyRequest) -> Result<()> {
    if request.purposes.is_empty() {
        return Err(HuksError::InvalidRequest(
            "generate_key requires at least one key purpose".into(),
        ));
    }
    if request.key_size == Some(0) {
        return Err(HuksError::InvalidRequest(
            "generate_key key_size must be greater than zero".into(),
        ));
    }
    Ok(())
}

fn generate_params(request: &GenerateKeyRequest) -> Result<ParamSet> {
    // ohos-huks-binding 0.1.3's convenience setters cast Rust enum
    // discriminants instead of native constants. Convert through the
    // generated From impls until a fixed binding release is available.
    let mut builder = ParamSet::builder()
        .add(HuksTag::Algorithm, u32::from(request.algorithm))
        .add(HuksTag::Purpose, purpose_bits(&request.purposes));
    if let Some(key_size) = request.key_size {
        builder = builder.add(HuksTag::KeySize, key_size);
    }
    if let Some(digest) = request.digest {
        builder = builder.add(HuksTag::Digest, u32::from(digest));
    }
    if let Some(padding) = request.padding {
        builder = builder.add(HuksTag::Padding, u32::from(padding));
    }
    if let Some(block_mode) = request.block_mode {
        builder = builder.add(HuksTag::BlockMode, u32::from(block_mode));
    }
    Ok(builder.build()?)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn assert_send_sync_clone<T: Send + Sync + Clone>() {}

    #[test]
    fn plugin_identity_is_native_and_context_free() {
        assert_eq!(HuksBridgePlugin::ID, "ohos.huks");
        assert!(HuksBridgePlugin::REQUIRED_CONTEXTS.is_empty());
        assert_send_sync_clone::<HuksClient>();
    }

    #[test]
    fn purposes_are_combined_as_native_bitmask() {
        assert_eq!(
            purpose_bits(&[HuksKeyPurpose::Sign, HuksKeyPurpose::Verify]),
            12
        );
        assert_eq!(purpose_bits(&[HuksKeyPurpose::Mac]), 128);
        assert_eq!(purpose_bits(&[]), 0);
    }

    #[test]
    fn invalid_generate_requests_are_rejected() {
        let mut request = valid_request();
        request.purposes.clear();
        assert!(matches!(
            validate_generate_request(&request),
            Err(HuksError::InvalidRequest(_))
        ));

        let mut request = valid_request();
        request.key_size = Some(0);
        assert!(matches!(
            validate_generate_request(&request),
            Err(HuksError::InvalidRequest(_))
        ));
    }

    #[test]
    fn valid_generate_request_passes_validation() {
        assert!(validate_generate_request(&valid_request()).is_ok());
    }

    fn valid_request() -> GenerateKeyRequest {
        GenerateKeyRequest {
            alias: "test-key".into(),
            algorithm: HuksKeyAlg::Rsa,
            purposes: vec![HuksKeyPurpose::Sign, HuksKeyPurpose::Verify],
            key_size: Some(2048),
            digest: Some(HuksKeyDigest::Sha256),
            padding: Some(HuksKeyPadding::Pss),
            block_mode: None,
        }
    }
}
