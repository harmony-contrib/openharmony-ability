//! Named N-API wire types, identifier validation, and per-call options for the bridge.

use napi_ohos::{
    bindgen_prelude::{FromNapiValue, ToNapiValue, Uint8Array, Unknown},
    Env, Error, Result,
};

pub(crate) const DEFAULT_TIMEOUT_MS: u32 = 15_000;
/// Upper bound for per-call timeouts (individual calls opt in via
/// `BridgeCallOptions::with_timeout_ms`). User-driven dialogs can instead use
/// `BridgeCallOptions::for_user_interaction`; ordinary calls retain the 15s default.
pub(crate) const MAX_TIMEOUT_MS: u32 = 300_000;

/// A named value that can cross the Rust ↔ ArkTS bridge through N-API.
///
/// The type name is a compatibility contract, independent from the N-API runtime shape. For
/// example, `String` is named `std.string` and `Vec<u8>` is `std.bytes`. Application types
/// normally use `#[napi(object)]` plus [`impl_bridge_napi_type!`], so ArkTS receives a real
/// object with a stable type name.
///
/// Values are encoded and decoded only while the ArkTS/N-API callback owns its `Env`. The async
/// transport keeps Rust-owned input/output values across threads; it never retains a JS object on
/// a worker.
pub trait BridgeNapiType: Send + Sized + 'static {
    const TYPE_NAME: &'static str;

    fn into_bridge_value<'env>(self, env: &'env Env) -> Result<Unknown<'env>>;
    fn from_bridge_value(value: Unknown<'_>) -> Result<Self>;
}

/// Implements [`BridgeNapiType`] for a `#[napi(object)]` or another owned N-API-convertible type.
///
/// ```ignore
/// #[napi(object)]
/// #[derive(Clone)]
/// struct LoginToken { user_id: String, expires_at_ms: i64 }
///
/// openharmony_ability::impl_bridge_napi_type!(LoginToken, "account.LoginToken");
/// ```
#[macro_export]
macro_rules! impl_bridge_napi_type {
    ($type:ty, $type_name:literal) => {
        impl $crate::BridgeNapiType for $type {
            const TYPE_NAME: &'static str = $type_name;

            fn into_bridge_value<'env>(
                self,
                env: &'env $crate::napi_ohos::Env,
            ) -> $crate::napi_ohos::Result<$crate::napi_ohos::bindgen_prelude::Unknown<'env>> {
                <$type as $crate::napi_ohos::bindgen_prelude::ToNapiValue>::into_unknown(self, env)
            }

            fn from_bridge_value(
                value: $crate::napi_ohos::bindgen_prelude::Unknown<'_>,
            ) -> $crate::napi_ohos::Result<Self> {
                <$type as $crate::napi_ohos::bindgen_prelude::FromNapiValue>::from_unknown(value)
            }
        }
    };
}

macro_rules! impl_builtin_napi_type {
    ($type:ty, $type_name:literal) => {
        impl BridgeNapiType for $type {
            const TYPE_NAME: &'static str = $type_name;

            fn into_bridge_value<'env>(self, env: &'env Env) -> Result<Unknown<'env>> {
                <$type as ToNapiValue>::into_unknown(self, env)
            }

            fn from_bridge_value(value: Unknown<'_>) -> Result<Self> {
                <$type as FromNapiValue>::from_unknown(value)
            }
        }
    };
}

impl_builtin_napi_type!(String, "std.string");
impl_builtin_napi_type!(bool, "std.bool");
impl_builtin_napi_type!(i32, "std.i32");
impl_builtin_napi_type!(f64, "std.f64");

impl BridgeNapiType for Vec<u8> {
    const TYPE_NAME: &'static str = "std.bytes";

    fn into_bridge_value<'env>(self, env: &'env Env) -> Result<Unknown<'env>> {
        Uint8Array::from(self).into_unknown(env)
    }

    fn from_bridge_value(value: Unknown<'_>) -> Result<Self> {
        let value = Uint8Array::from_unknown(value)?;
        Ok(value.as_ref().to_vec())
    }
}

/// Per-call policy enforced by the ArkTS host.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct BridgeCallOptions {
    timeout_ms: u32,
}

impl BridgeCallOptions {
    /// Waits for a user decision without a wall-clock deadline. Session teardown still cancels
    /// the call. Use only for interactive platform UI, never for ordinary platform operations.
    pub fn for_user_interaction() -> Self {
        Self { timeout_ms: 0 }
    }

    pub fn with_timeout_ms(mut self, timeout_ms: u32) -> Self {
        self.timeout_ms = timeout_ms.clamp(1, MAX_TIMEOUT_MS);
        self
    }

    pub fn timeout_ms(self) -> u32 {
        self.timeout_ms
    }
}

impl Default for BridgeCallOptions {
    fn default() -> Self {
        Self {
            timeout_ms: DEFAULT_TIMEOUT_MS,
        }
    }
}

pub(crate) fn validate_wire_call(
    plugin_id: &str,
    action: &str,
    request_type_name: &str,
    response_type_name: &str,
) -> Result<()> {
    validate_identifier("plugin id", plugin_id)?;
    validate_identifier("action", action)?;
    validate_identifier("request type", request_type_name)?;
    validate_identifier("response type", response_type_name)?;
    Ok(())
}

pub(crate) fn validate_identifier(label: &str, value: &str) -> Result<()> {
    if value.is_empty()
        || !value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'_' | b'-'))
    {
        return Err(Error::from_reason(format!(
            "Bridge {label} must contain only ASCII letters, digits, '.', '_' or '-'"
        )));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{
        validate_identifier, validate_wire_call, BridgeCallOptions, BridgeNapiType, MAX_TIMEOUT_MS,
    };

    #[test]
    fn accepts_stable_plugin_identifiers() {
        assert!(validate_identifier("plugin id", "auth.login_v2").is_ok());
        assert!(validate_identifier("action", "publish-session").is_ok());
    }

    #[test]
    fn rejects_unroutable_identifiers() {
        assert!(validate_identifier("plugin id", "").is_err());
        assert!(validate_identifier("plugin id", "auth/login").is_err());
        assert!(validate_identifier("action", "login action").is_err());
    }

    #[test]
    fn named_napi_types_share_one_transport_contract() {
        assert_eq!(<String as BridgeNapiType>::TYPE_NAME, "std.string");
        assert_eq!(<Vec<u8> as BridgeNapiType>::TYPE_NAME, "std.bytes");
        assert!(validate_wire_call("test.plugin", "echo", "std.string", "demo.Profile").is_ok());
    }

    #[test]
    fn clamps_bridge_timeout() {
        assert_eq!(BridgeCallOptions::for_user_interaction().timeout_ms(), 0);
        assert_eq!(
            BridgeCallOptions::default().with_timeout_ms(0).timeout_ms(),
            1
        );
        assert_eq!(
            BridgeCallOptions::default()
                .with_timeout_ms(MAX_TIMEOUT_MS + 1)
                .timeout_ms(),
            MAX_TIMEOUT_MS
        );
    }
}
