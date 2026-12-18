/**
 * Fault injection registry + bridge plugin for coverage testing.
 *
 * A regular `@ohos-rs/ability-plugin-fault-injection` HAR (paired with
 * `crates/plugin-fault-injection`), installed on demand like every other
 * plugin: apps list `new LazyPlugin(() => new FaultInjectionPlugin())` in
 * `NativeAbility#bridgePlugins` and register the Rust
 * `FaultInjectionBridgePlugin` declaration.
 *
 * Interception runs through the generic `BridgeHost` dispatch-hook seam: each
 * plugin instance owns its own rule registry (cleared along with any pending
 * delay timers on `onDispose`), registers one `BridgeDispatchHook` in
 * `onInstall`, skips self-interception for `ohos.fault-injection`, and
 * automatically enables interception when a rule is added via `"set-rule"`.
 */

import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeDispatchHook,
  BridgePluginHookContext,
  BridgeTypedValue,
  expectBridgeRequestType,
} from "@ohos-rs/ability";

const FAULT_PLUGIN_ID = "ohos.fault-injection";
const NOOP_REQUEST_TYPE = "ohos.fault-injection.NoopRequest";
const SET_RULE_REQUEST_TYPE = "ohos.fault-injection.SetRuleRequest";
const ACK_TYPE = "ohos.fault-injection.Ack";
const BRIDGE_IDENTIFIER_RE = /^[A-Za-z0-9._-]+$/;

/** Outcome descriptor — mirrors the Rust `FaultOutcomeWire` struct (camelCase via NAPI). */
interface FaultOutcome {
  kind: string; // "error" | "exception" | "delay" | "timeout"
  code?: number;
  message?: string;
  ms?: number;
}

/** Wire shape of a fault rule — mirrors Rust `FaultRuleWire` (camelCase via NAPI). */
interface FaultRuleWire {
  pluginId: string;
  action?: string;
  outcome: FaultOutcome;
  hits?: number;
}

/** Internal rule with bookkeeping fields. */
interface FaultRule {
  pluginId: string;
  action: string; // "" = match all actions of this plugin
  outcome: FaultOutcome;
  hits: number; // remaining hits; -1 = permanent until clear
  consumed: number;
}

interface PendingDelay {
  timerId: number;
  reject: (error: Error) => void;
}

class FaultInjectionRegistry {
  private rules: FaultRule[] = [];
  private enabled: boolean = false;

  disable(): void {
    this.enabled = false;
    this.rules = [];
  }

  setRule(rule: FaultRule): void {
    this.enabled = true;
    this.rules.unshift(rule);
  }

  clear(): void {
    this.rules = [];
  }

  match(pluginId: string, action: string, syncOnly: boolean): FaultOutcome | undefined {
    if (!this.enabled || pluginId === FAULT_PLUGIN_ID) {
      return undefined;
    }
    for (let i = 0; i < this.rules.length; i++) {
      const r = this.rules[i];
      if (r.pluginId !== pluginId) {
        continue;
      }
      if (r.action !== "" && r.action !== action) {
        continue;
      }
      if (syncOnly && (r.outcome.kind === "delay" || r.outcome.kind === "timeout")) {
        // Sync calls cannot await async delays/timeouts; leave the rule untouched for async callers.
        continue;
      }
      const outcome = r.outcome;
      r.consumed++;
      if (r.hits !== -1) {
        r.hits--;
        if (r.hits <= 0) {
          this.rules.splice(i, 1);
        }
      }
      return outcome;
    }
    return undefined;
  }
}

function parseFaultRule(request: BridgeTypedValue): FaultRule {
  expectBridgeRequestType(request, FAULT_PLUGIN_ID, "set-rule", SET_RULE_REQUEST_TYPE);
  const raw = request.value as FaultRuleWire;
  if (!raw || typeof raw !== "object") {
    throw new Error("Invalid fault rule: request payload must be an object");
  }
  if (typeof raw.pluginId !== "string" || !BRIDGE_IDENTIFIER_RE.test(raw.pluginId)) {
    throw new Error("Invalid fault rule: pluginId must be a non-empty bridge identifier");
  }
  if (raw.pluginId === FAULT_PLUGIN_ID) {
    throw new Error("Invalid fault rule: cannot target ohos.fault-injection itself");
  }
  const action = raw.action ?? "";
  if (typeof action !== "string" || (action.length > 0 && !BRIDGE_IDENTIFIER_RE.test(action))) {
    throw new Error(`Invalid fault rule: action '${String(raw.action)}' is invalid`);
  }
  const outcome = raw.outcome;
  if (!outcome || typeof outcome !== "object" || typeof outcome.kind !== "string") {
    throw new Error("Invalid fault rule: outcome.kind is required");
  }
  if (
    outcome.kind !== "error" &&
    outcome.kind !== "exception" &&
    outcome.kind !== "delay" &&
    outcome.kind !== "timeout"
  ) {
    throw new Error(`Invalid fault rule: unsupported outcome.kind '${outcome.kind}'`);
  }
  if (
    outcome.code !== undefined &&
    (typeof outcome.code !== "number" || !Number.isFinite(outcome.code))
  ) {
    throw new Error("Invalid fault rule: outcome.code must be a finite number");
  }
  if (outcome.message !== undefined && typeof outcome.message !== "string") {
    throw new Error("Invalid fault rule: outcome.message must be a string");
  }
  if (
    outcome.ms !== undefined &&
    (typeof outcome.ms !== "number" || !Number.isFinite(outcome.ms) || outcome.ms < 0)
  ) {
    throw new Error("Invalid fault rule: outcome.ms must be a non-negative finite number");
  }
  const hits = raw.hits ?? -1;
  if (typeof hits !== "number" || !Number.isInteger(hits) || (hits !== -1 && hits < 1)) {
    throw new Error(`Invalid fault rule: hits must be -1 or >= 1, got ${String(raw.hits)}`);
  }
  return {
    pluginId: raw.pluginId,
    action,
    outcome: {
      kind: outcome.kind,
      code: outcome.code,
      message: outcome.message,
      ms: outcome.ms,
    },
    hits,
    consumed: 0,
  };
}

/** Throws the injected outcome for the error/exception kinds; no-op otherwise. */
const throwIfImmediate = (fault: FaultOutcome): void => {
  if (fault.kind === "error") {
    const message = fault.message ?? "fault-injected";
    throw new Error(fault.code !== undefined ? `${fault.code}:${message}` : message);
  }
  if (fault.kind === "exception") {
    throw new Error(fault.message ?? "fault-injected exception");
  }
};

/**
 * Fault injection bridge plugin for ArkTS.
 *
 * Actions: `"set-rule"` (implicitly enables), `"clear"`, `"disable"`. `requires: []` — no
 * context dependency, available immediately after installation.
 */
export class FaultInjectionPlugin extends AsyncPluginBase {
  readonly id = FAULT_PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = [];

  private readonly registry: FaultInjectionRegistry = new FaultInjectionRegistry();
  private readonly pendingDelays: Set<PendingDelay> = new Set();
  private disposed: boolean = false;

  private readonly hook: BridgeDispatchHook = {
    onDispatchAsync: (pluginId: string, action: string): void | Promise<void> => {
      if (this.disposed || pluginId === FAULT_PLUGIN_ID) {
        return undefined;
      }
      const fault = this.registry.match(pluginId, action, false);
      if (fault === undefined) {
        return undefined;
      }
      if (fault.kind === "delay") {
        // Delay falls through to normal invokeAsync after the wait; cancelled on dispose.
        return new Promise<void>((resolve, reject) => {
          const entry: PendingDelay = {
            timerId: -1,
            reject,
          };
          entry.timerId = setTimeout(() => {
            this.pendingDelays.delete(entry);
            resolve();
          }, fault.ms ?? 0);
          this.pendingDelays.add(entry);
        });
      }
      if (fault.kind === "timeout") {
        throw new Error(`Bridge call '${pluginId}.${action}' timed out after injected timeout`);
      }
      throwIfImmediate(fault);
      return undefined;
    },
    onDispatchSync: (pluginId: string, action: string): void => {
      if (this.disposed || pluginId === FAULT_PLUGIN_ID) {
        return;
      }
      const fault = this.registry.match(pluginId, action, true);
      if (fault === undefined) {
        return;
      }
      throwIfImmediate(fault);
    },
  };

  override onInstall(context: BridgePluginHookContext): void {
    this.disposed = false;
    context.registerDispatchHook(this.hook);
  }

  override onDispose(): void {
    if (this.disposed) {
      return;
    }
    this.disposed = true;
    this.registry.disable();
    const pending = Array.from(this.pendingDelays);
    this.pendingDelays.clear();
    for (const entry of pending) {
      try {
        clearTimeout(entry.timerId);
        entry.reject(new Error("Fault injection plugin disposed while delay was pending"));
      } catch {
        // Dispose must not block remaining plugin teardown.
      }
    }
  }

  async invokeAsync(
    action: string,
    request: BridgeTypedValue,
    ctx: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (this.disposed || !ctx.isActive()) {
      throw new Error("Ability is no longer active");
    }
    if (action === "disable" || action === "clear") {
      expectBridgeRequestType(request, FAULT_PLUGIN_ID, action, NOOP_REQUEST_TYPE);
      if (action === "disable") {
        this.registry.disable();
      } else {
        this.registry.clear();
      }
      return { typeName: ACK_TYPE, value: new BridgeAcknowledgement(true) };
    }
    if (action === "set-rule") {
      const rule = parseFaultRule(request);
      this.registry.setRule(rule);
      return { typeName: ACK_TYPE, value: new BridgeAcknowledgement(true) };
    }
    throw new Error(`Unsupported ohos.fault-injection action '${action}'`);
  }
}
