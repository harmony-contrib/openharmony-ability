//! Fault injection facade for coverage testing.
//!
//! This crate is the Rust half of the `ohos.fault-injection` test tooling. Its
//! ArkTS half is the [`plugins/fault-injection`] HAR
//! (`@ohos-rs/ability-plugin-fault-injection`), installed on demand like every
//! other plugin: the app lists a `FaultInjectionPlugin` factory in
//! `NativeAbility#bridgePlugins` and registers the [`FaultInjectionBridgePlugin`]
//! declaration here. Interception runs through the generic `BridgeHost`
//! dispatch-hook seam: each plugin instance owns its own rule registry (cleared
//! on `onDispose`), registers one hook on install, skips self-interception for
//! `ohos.fault-injection`, and automatically enables injection on `"set-rule"`.

use napi_derive_ohos::napi;
use napi_ohos::{Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement,
    BridgeNapiType, BridgePlugin, BridgeRuntime, OpenHarmonyApp,
};

// ── Plugin identity ────────────────────────────────────────────────────────

/// Bridge plugin identity for the ArkTS `FaultInjectionPlugin`
/// (`plugins/fault-injection`, `@ohos-rs/ability-plugin-fault-injection`).
pub struct FaultInjectionBridgePlugin;

impl BridgePlugin for FaultInjectionBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.fault-injection";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] = &[];
}

// ── Request / Response contracts ────────────────────────────────────────────

/// Empty request marker for the `"disable"` / `"clear"` actions.
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct FaultNoopRequest {}

impl_bridge_napi_type!(FaultNoopRequest, "ohos.fault-injection.NoopRequest");

/// Outcome descriptor — napi-derive emits camelCase keys (`kind`, `code`,
/// `message`, `ms`) matching the ArkTS `FaultOutcome` interface.
///
/// `kind` is one of: `"error"`, `"exception"`, `"delay"`, `"timeout"`.
/// `code`/`message` are used by error/exception; `ms` by delay; timeout uses none.
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct FaultOutcomeWire {
    pub kind: String,
    pub code: Option<i32>,
    pub message: Option<String>,
    pub ms: Option<u32>,
}

/// Wire format for a fault rule — sent via the `"set-rule"` action.
/// napi-derive emits camelCase keys (`pluginId`, `action`, `outcome`, `hits`).
#[napi(object)]
#[derive(Clone, Debug)]
pub struct FaultRuleWire {
    pub plugin_id: String,
    pub action: Option<String>,
    pub outcome: FaultOutcomeWire,
    pub hits: Option<i32>,
}

fn is_valid_bridge_identifier(value: &str) -> bool {
    !value.is_empty()
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'_' | b'-'))
}

impl FaultRuleWire {
    /// Validates the rule before crossing the N-API bridge.
    pub fn validate(&self) -> Result<()> {
        if !is_valid_bridge_identifier(&self.plugin_id) {
            return Err(Error::from_reason(
                "Fault rule plugin_id must be a non-empty bridge identifier",
            ));
        }
        if self.plugin_id == FaultInjectionBridgePlugin::ID {
            return Err(Error::from_reason(
                "Fault rule cannot target ohos.fault-injection itself",
            ));
        }
        if let Some(action) = self.action.as_deref() {
            if !action.is_empty() && !is_valid_bridge_identifier(action) {
                return Err(Error::from_reason(format!(
                    "Fault rule action '{action}' is not a valid bridge identifier"
                )));
            }
        }
        if !matches!(
            self.outcome.kind.as_str(),
            "error" | "exception" | "delay" | "timeout"
        ) {
            return Err(Error::from_reason(format!(
                "Unsupported fault outcome kind '{}'; expected error, exception, delay, or timeout",
                self.outcome.kind
            )));
        }
        if let Some(hits) = self.hits {
            if hits != -1 && hits < 1 {
                return Err(Error::from_reason(format!(
                    "Fault rule hits must be -1 (permanent) or >= 1, got {hits}"
                )));
            }
        }
        Ok(())
    }
}

impl_bridge_napi_type!(FaultRuleWire, "ohos.fault-injection.SetRuleRequest");

/// Acknowledgement response — mirrors the ArkTS `BridgeAcknowledgement` class.
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct FaultInjectionAck {
    pub accepted: bool,
}

impl_bridge_napi_type!(FaultInjectionAck, "ohos.fault-injection.Ack");

// ── Facade client ───────────────────────────────────────────────────────────

/// Coverage-testing facade for the fault-injection plugin.
#[derive(Clone)]
pub struct FaultInjectionClient {
    bridge: BridgeRuntime,
}

impl FaultInjectionClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self {
            bridge: app.bridge()?,
        })
    }

    pub fn from_bridge(bridge: BridgeRuntime) -> Self {
        Self { bridge }
    }

    async fn call<Request, Response>(&self, action: &str, request: Request) -> Result<Response>
    where
        Request: BridgeNapiType,
        Response: BridgeNapiType,
    {
        self.bridge
            .call_async::<FaultInjectionBridgePlugin, Request, Response>(
                action,
                request,
                BridgeCallOptions::default(),
            )
            .await
    }

    /// Validates and installs one fault rule, automatically enabling the session registry.
    pub async fn set_fault_rule(&self, rule: FaultRuleWire) -> Result<()> {
        rule.validate()?;
        let ack = self
            .call::<FaultRuleWire, FaultInjectionAck>("set-rule", rule)
            .await?;
        if !ack.accepted {
            return Err(Error::from_reason("Fault injection rule was not accepted"));
        }
        Ok(())
    }

    /// Clears all installed rules for this session.
    pub async fn clear_fault_rules(&self) -> Result<()> {
        let ack = self
            .call::<FaultNoopRequest, FaultInjectionAck>("clear", FaultNoopRequest {})
            .await?;
        if !ack.accepted {
            return Err(Error::from_reason("Fault injection clear was not accepted"));
        }
        Ok(())
    }

    /// Disables fault injection and clears all rules for this session.
    pub async fn disable(&self) -> Result<()> {
        let ack = self
            .call::<FaultNoopRequest, FaultInjectionAck>("disable", FaultNoopRequest {})
            .await?;
        if !ack.accepted {
            return Err(Error::from_reason(
                "Fault injection disable was not accepted",
            ));
        }
        Ok(())
    }
}

pub trait FaultInjectionExt {
    /// Coverage-testing fault injection against the `ohos.fault-injection`
    /// plugin. The plugin must be registered
    /// (`register_plugin(FaultInjectionBridgePlugin)`) and its ArkTS factory
    /// listed in `NativeAbility#bridgePlugins`.
    fn fault_injection(&self) -> Result<FaultInjectionClient>;
}

impl FaultInjectionExt for OpenHarmonyApp {
    fn fault_injection(&self) -> Result<FaultInjectionClient> {
        FaultInjectionClient::new(self)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_rule() -> FaultRuleWire {
        FaultRuleWire {
            plugin_id: "ohos.clipboard".to_owned(),
            action: Some("read-text".to_owned()),
            outcome: FaultOutcomeWire {
                kind: "error".to_owned(),
                code: Some(42),
                message: Some("injected".to_owned()),
                ms: None,
            },
            hits: Some(3),
        }
    }

    #[test]
    fn bridge_plugin_contract_is_stable() {
        assert_eq!(FaultInjectionBridgePlugin::ID, "ohos.fault-injection");
        assert!(FaultInjectionBridgePlugin::REQUIRED_CONTEXTS.is_empty());
    }

    #[test]
    fn wire_types_have_stable_named_napi_contracts() {
        assert_eq!(
            <FaultNoopRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.fault-injection.NoopRequest"
        );
        assert_eq!(
            <FaultRuleWire as BridgeNapiType>::TYPE_NAME,
            "ohos.fault-injection.SetRuleRequest"
        );
        assert_eq!(
            <FaultInjectionAck as BridgeNapiType>::TYPE_NAME,
            "ohos.fault-injection.Ack"
        );
    }

    #[test]
    fn fault_rule_validation_accepts_valid_rules_and_rejects_invalid_ones() {
        assert!(sample_rule().validate().is_ok());

        let mut permanent = sample_rule();
        permanent.hits = Some(-1);
        permanent.action = None;
        assert!(permanent.validate().is_ok());

        let mut self_target = sample_rule();
        self_target.plugin_id = "ohos.fault-injection".to_owned();
        assert!(self_target.validate().is_err());

        let mut empty_plugin = sample_rule();
        empty_plugin.plugin_id = String::new();
        assert!(empty_plugin.validate().is_err());

        let mut bad_action = sample_rule();
        bad_action.action = Some("bad action".to_owned());
        assert!(bad_action.validate().is_err());

        let mut bad_kind = sample_rule();
        bad_kind.outcome.kind = "crash".to_owned();
        assert!(bad_kind.validate().is_err());

        let mut zero_hits = sample_rule();
        zero_hits.hits = Some(0);
        assert!(zero_hits.validate().is_err());

        let mut neg_hits = sample_rule();
        neg_hits.hits = Some(-2);
        assert!(neg_hits.validate().is_err());
    }
}
