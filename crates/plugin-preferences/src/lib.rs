//! Asynchronous preferences bridge plugin facade.
//!
//! Persist string, bool, and number values with HarmonyOS `@ohos.data.preferences`.
//! `put` and `delete` modify the in-memory preferences; call `flush` to persist them.
//! Requests use named N-API values and platform objects remain in ArkTS.

use napi_derive_ohos::napi;
use napi_ohos::{Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement,
    BridgeNapiType, BridgePlugin, BridgeRuntime, OpenHarmonyApp,
};

const MAX_NAME_CHARS: usize = 256;
const MAX_KEY_CHARS: usize = 256;

// ── Bridge plugin declaration ────────────────────────────────────────────────

pub struct PreferencesBridgePlugin;

impl BridgePlugin for PreferencesBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.preferences";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::Ability];
}

// ── Named N-API contracts ────────────────────────────────────────────────────

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct PreferencesGetRequest {
    pub name: String,
    pub key: String,
    /// One of `string`, `bool`, or `number`; selects the matching default field.
    pub kind: String,
    pub string_default: Option<String>,
    pub bool_default: Option<bool>,
    pub number_default: Option<f64>,
}

impl_bridge_napi_type!(PreferencesGetRequest, "ohos.preferences.GetRequest");

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct PreferencesPutRequest {
    pub name: String,
    pub key: String,
    /// One of `string`, `bool`, or `number`; selects the matching value field.
    pub kind: String,
    pub string_value: Option<String>,
    pub bool_value: Option<bool>,
    pub number_value: Option<f64>,
}

impl_bridge_napi_type!(PreferencesPutRequest, "ohos.preferences.PutRequest");

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct PreferencesFlushRequest {
    pub name: String,
}

impl_bridge_napi_type!(PreferencesFlushRequest, "ohos.preferences.FlushRequest");

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct PreferencesDeleteRequest {
    pub name: String,
    pub key: String,
}

impl_bridge_napi_type!(PreferencesDeleteRequest, "ohos.preferences.DeleteRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct PreferencesGetResponse {
    pub kind: String,
    pub string_value: Option<String>,
    pub bool_value: Option<bool>,
    pub number_value: Option<f64>,
}

impl_bridge_napi_type!(PreferencesGetResponse, "ohos.preferences.GetResponse");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct PreferencesAcknowledgement {
    pub accepted: bool,
}

impl_bridge_napi_type!(
    PreferencesAcknowledgement,
    "ohos.preferences.Acknowledgement"
);

impl PreferencesAcknowledgement {
    fn ensure(self) -> Result<()> {
        if self.accepted {
            Ok(())
        } else {
            Err(Error::from_reason(
                "Preferences plugin rejected the requested operation",
            ))
        }
    }
}

/// A typed value accepted by the Preferences facade.
#[derive(Clone, Debug, PartialEq)]
pub enum PreferenceValue {
    String(String),
    Bool(bool),
    Number(f64),
}

fn validate_text(field: &str, value: &str, max_chars: usize) -> Result<()> {
    if value.trim().is_empty() {
        return Err(Error::from_reason(format!(
            "Invalid preferences {field}: value must not be empty"
        )));
    }
    if value.chars().count() > max_chars {
        return Err(Error::from_reason(format!(
            "Invalid preferences {field}: value is too long"
        )));
    }
    if value.chars().any(char::is_control) {
        return Err(Error::from_reason(format!(
            "Invalid preferences {field}: control characters are not allowed"
        )));
    }
    Ok(())
}

fn validate_value(value: &PreferenceValue) -> Result<()> {
    if let PreferenceValue::Number(number) = value {
        if !number.is_finite() {
            return Err(Error::from_reason(
                "Invalid preferences number: value must be finite",
            ));
        }
    }
    Ok(())
}

fn get_request(name: &str, key: &str, default: PreferenceValue) -> PreferencesGetRequest {
    let (kind, string_default, bool_default, number_default) = match default {
        PreferenceValue::String(value) => ("string", Some(value), None, None),
        PreferenceValue::Bool(value) => ("bool", None, Some(value), None),
        PreferenceValue::Number(value) => ("number", None, None, Some(value)),
    };
    PreferencesGetRequest {
        name: name.into(),
        key: key.into(),
        kind: kind.into(),
        string_default,
        bool_default,
        number_default,
    }
}

fn put_request(name: &str, key: &str, value: PreferenceValue) -> PreferencesPutRequest {
    let (kind, string_value, bool_value, number_value) = match value {
        PreferenceValue::String(value) => ("string", Some(value), None, None),
        PreferenceValue::Bool(value) => ("bool", None, Some(value), None),
        PreferenceValue::Number(value) => ("number", None, None, Some(value)),
    };
    PreferencesPutRequest {
        name: name.into(),
        key: key.into(),
        kind: kind.into(),
        string_value,
        bool_value,
        number_value,
    }
}

fn decode_get_response(response: PreferencesGetResponse) -> Result<PreferenceValue> {
    let missing = || {
        Error::from_reason(format!(
            "Preferences response kind '{}' did not include its value",
            response.kind
        ))
    };
    match response.kind.as_str() {
        "string" => response
            .string_value
            .map(PreferenceValue::String)
            .ok_or_else(missing),
        "bool" => response
            .bool_value
            .map(PreferenceValue::Bool)
            .ok_or_else(missing),
        "number" => response
            .number_value
            .map(PreferenceValue::Number)
            .ok_or_else(missing),
        _ => Err(Error::from_reason(format!(
            "Preferences response has unsupported kind '{}'",
            response.kind
        ))),
    }
}

// ── Client facade ────────────────────────────────────────────────────────────

/// Worker-safe facade for application preferences.
#[derive(Clone)]
pub struct PreferencesClient {
    bridge: BridgeRuntime,
}

impl PreferencesClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self {
            bridge: app.bridge()?,
        })
    }

    async fn call<Request, Response>(&self, action: &str, request: Request) -> Result<Response>
    where
        Request: BridgeNapiType,
        Response: BridgeNapiType,
    {
        self.bridge
            .call_async::<PreferencesBridgePlugin, Request, Response>(
                action,
                request,
                BridgeCallOptions::default(),
            )
            .await
    }

    /// Reads a string value, returning `default` when the key is missing or not a string.
    pub async fn get_string(&self, name: &str, key: &str, default: &str) -> Result<String> {
        match self
            .get(name, key, PreferenceValue::String(default.into()))
            .await?
        {
            PreferenceValue::String(value) => Ok(value),
            _ => Err(Error::from_reason(
                "Preferences string lookup returned another value type",
            )),
        }
    }

    /// Reads a bool value, returning `default` when the key is missing or not a bool.
    pub async fn get_bool(&self, name: &str, key: &str, default: bool) -> Result<bool> {
        match self.get(name, key, PreferenceValue::Bool(default)).await? {
            PreferenceValue::Bool(value) => Ok(value),
            _ => Err(Error::from_reason(
                "Preferences bool lookup returned another value type",
            )),
        }
    }

    /// Reads a number value, returning `default` when the key is missing or not a number.
    pub async fn get_number(&self, name: &str, key: &str, default: f64) -> Result<f64> {
        match self
            .get(name, key, PreferenceValue::Number(default))
            .await?
        {
            PreferenceValue::Number(value) => Ok(value),
            _ => Err(Error::from_reason(
                "Preferences number lookup returned another value type",
            )),
        }
    }

    /// Reads a value, returning `default` when the key is missing or has another type.
    pub async fn get(
        &self,
        name: &str,
        key: &str,
        default: PreferenceValue,
    ) -> Result<PreferenceValue> {
        validate_text("name", name, MAX_NAME_CHARS)?;
        validate_text("key", key, MAX_KEY_CHARS)?;
        validate_value(&default)?;
        let response = self
            .call::<PreferencesGetRequest, PreferencesGetResponse>(
                "get",
                get_request(name, key, default),
            )
            .await?;
        decode_get_response(response)
    }

    /// Stages a string value. Call [`Self::flush`] to persist the change.
    pub async fn put_string(&self, name: &str, key: &str, value: &str) -> Result<()> {
        self.put(name, key, PreferenceValue::String(value.into()))
            .await
    }

    /// Stages a bool value. Call [`Self::flush`] to persist the change.
    pub async fn put_bool(&self, name: &str, key: &str, value: bool) -> Result<()> {
        self.put(name, key, PreferenceValue::Bool(value)).await
    }

    /// Stages a number value. Call [`Self::flush`] to persist the change.
    pub async fn put_number(&self, name: &str, key: &str, value: f64) -> Result<()> {
        self.put(name, key, PreferenceValue::Number(value)).await
    }

    /// Stages a value. Call [`Self::flush`] to persist the change.
    pub async fn put(&self, name: &str, key: &str, value: PreferenceValue) -> Result<()> {
        validate_text("name", name, MAX_NAME_CHARS)?;
        validate_text("key", key, MAX_KEY_CHARS)?;
        validate_value(&value)?;
        let response = self
            .call::<PreferencesPutRequest, PreferencesAcknowledgement>(
                "put",
                put_request(name, key, value),
            )
            .await?;
        response.ensure()
    }

    /// Persists all staged changes for the named preferences file.
    pub async fn flush(&self, name: &str) -> Result<()> {
        validate_text("name", name, MAX_NAME_CHARS)?;
        let response = self
            .call::<PreferencesFlushRequest, PreferencesAcknowledgement>(
                "flush",
                PreferencesFlushRequest { name: name.into() },
            )
            .await?;
        response.ensure()
    }

    /// Marks a key for deletion. Call [`Self::flush`] to persist the deletion.
    pub async fn delete(&self, name: &str, key: &str) -> Result<()> {
        validate_text("name", name, MAX_NAME_CHARS)?;
        validate_text("key", key, MAX_KEY_CHARS)?;
        let response = self
            .call::<PreferencesDeleteRequest, PreferencesAcknowledgement>(
                "delete",
                PreferencesDeleteRequest {
                    name: name.into(),
                    key: key.into(),
                },
            )
            .await?;
        response.ensure()
    }
}

pub trait PreferencesExt {
    fn preferences(&self) -> Result<PreferencesClient>;
}

impl PreferencesExt for OpenHarmonyApp {
    fn preferences(&self) -> Result<PreferencesClient> {
        PreferencesClient::new(self)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preferences_plugin_targets_ability_context() {
        assert_eq!(PreferencesBridgePlugin::ID, "ohos.preferences");
        assert_eq!(
            PreferencesBridgePlugin::REQUIRED_CONTEXTS,
            &[BridgeContextRequirement::Ability]
        );
    }

    #[test]
    fn preferences_types_have_stable_named_napi_contracts() {
        assert_eq!(
            <PreferencesGetRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.preferences.GetRequest"
        );
        assert_eq!(
            <PreferencesPutRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.preferences.PutRequest"
        );
        assert_eq!(
            <PreferencesFlushRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.preferences.FlushRequest"
        );
        assert_eq!(
            <PreferencesDeleteRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.preferences.DeleteRequest"
        );
        assert_eq!(
            <PreferencesGetResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.preferences.GetResponse"
        );
        assert_eq!(
            <PreferencesAcknowledgement as BridgeNapiType>::TYPE_NAME,
            "ohos.preferences.Acknowledgement"
        );
    }

    #[test]
    fn values_are_encoded_and_decoded_with_one_matching_field() {
        let string = PreferenceValue::String("value".into());
        let request = put_request("file", "key", string.clone());
        assert_eq!(request.kind, "string");
        assert_eq!(request.string_value.as_deref(), Some("value"));
        assert_eq!(request.bool_value, None);
        assert_eq!(request.number_value, None);
        let decoded = decode_get_response(PreferencesGetResponse {
            kind: request.kind,
            string_value: request.string_value,
            bool_value: request.bool_value,
            number_value: request.number_value,
        })
        .unwrap();
        assert_eq!(decoded, string);

        let bool_value = PreferenceValue::Bool(false);
        let request = get_request("file", "key", bool_value.clone());
        assert_eq!(request.kind, "bool");
        assert_eq!(request.bool_default, Some(false));
        let decoded = decode_get_response(PreferencesGetResponse {
            kind: request.kind,
            string_value: None,
            bool_value: request.bool_default,
            number_value: None,
        })
        .unwrap();
        assert_eq!(decoded, bool_value);

        let number = PreferenceValue::Number(42.5);
        let request = put_request("file", "key", number.clone());
        let decoded = decode_get_response(PreferencesGetResponse {
            kind: request.kind,
            string_value: None,
            bool_value: None,
            number_value: request.number_value,
        })
        .unwrap();
        assert_eq!(decoded, number);
    }

    #[test]
    fn responses_reject_missing_or_unknown_value_fields() {
        assert!(decode_get_response(PreferencesGetResponse {
            kind: "string".into(),
            string_value: None,
            bool_value: None,
            number_value: None,
        })
        .is_err());
        assert!(decode_get_response(PreferencesGetResponse {
            kind: "unknown".into(),
            string_value: Some("value".into()),
            bool_value: None,
            number_value: None,
        })
        .is_err());
    }

    #[test]
    fn validation_rejects_empty_names_keys_and_non_finite_numbers() {
        assert!(validate_text("name", "", MAX_NAME_CHARS).is_err());
        assert!(validate_text("name", " ", MAX_NAME_CHARS).is_err());
        assert!(validate_text("key", "bad\nkey", MAX_KEY_CHARS).is_err());
        assert!(validate_value(&PreferenceValue::Number(f64::NAN)).is_err());
        assert!(validate_value(&PreferenceValue::Number(f64::INFINITY)).is_err());
        assert!(validate_value(&PreferenceValue::Number(0.0)).is_ok());
        assert!(validate_text("name", "bridge-lab-demo", MAX_NAME_CHARS).is_ok());
    }

    #[test]
    fn acknowledgement_ensure_rejects_false() {
        assert!(PreferencesAcknowledgement { accepted: false }
            .ensure()
            .is_err());
        assert!(PreferencesAcknowledgement { accepted: true }
            .ensure()
            .is_ok());
    }
}
