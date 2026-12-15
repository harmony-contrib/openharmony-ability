import {
  BridgeContextRequirement,
  BridgePlugin,
  BridgePluginDeclaration,
  BridgePluginFactory,
  BridgeTypedValue,
} from "../ability/type";

// Upper bound for per-call timeouts (callers opt in via bridgeInvoke's timeoutMs).
// User-driven dialogs can explicitly use zero to wait for a decision; ordinary calls
// retain the Rust-side default of 15s and this upper bound for custom deadlines.
export const MAX_TIMEOUT_MS = 300_000;
export const MAX_PAYLOAD_BYTES = 512 * 1024;
export const MAX_LIFECYCLE_HISTORY = 16;
export const PLUGIN_HOOK_TIMEOUT_MS = 5_000;
export const PLUGIN_HOOK_TIMEOUT_PREFIX = "bridge-plugin-hook-timeout:";
export const NODE_SURFACE_PLUGIN_ID = "ohos.node";

export function isBridgeIdentifier(value: string): boolean {
  return value.length > 0 && /^[A-Za-z0-9._-]+$/.test(value);
}

export function clampTimeout(timeoutMs: number): number {
  // Rust's interactive-call policy uses zero; cancellation still follows the session lifetime.
  if (timeoutMs === 0) {
    return 0;
  }
  if (!Number.isFinite(timeoutMs)) {
    return MAX_TIMEOUT_MS;
  }
  return Math.max(1, Math.min(Math.floor(timeoutMs), MAX_TIMEOUT_MS));
}

export function normalizedRequirements(
  requires?: BridgeContextRequirement[],
): BridgeContextRequirement[] {
  const order: BridgeContextRequirement[] = ["ability", "window-stage", "ui-context"];
  return requires
    ? requires
        .slice()
        .sort(
          (left: BridgeContextRequirement, right: BridgeContextRequirement): number =>
            order.indexOf(left) - order.indexOf(right),
        )
    : [];
}

export function assertTypedValue(payload: BridgeTypedValue, role: string): void {
  if (!payload || !isBridgeIdentifier(payload.typeName)) {
    throw new Error(`Bridge ${role} must declare a valid type name`);
  }
  const value: ESObject = payload.value;
  if (value === undefined || typeof value === "function" || typeof value === "symbol") {
    throw new Error(`Bridge ${role} '${payload.typeName}' is not an N-API data value`);
  }
  // The size cap only applies to BARE top-level string/Uint8Array values.
  // Object payloads are deliberately exempt: actions like capture-webview return
  // large pixel buffers wrapped in an object, and the Rust side applies no equivalent cap.
  if (
    (typeof value === "string" || value instanceof Uint8Array) &&
    value.length > MAX_PAYLOAD_BYTES
  ) {
    throw new Error(`Bridge ${role} exceeds ${MAX_PAYLOAD_BYTES} bytes`);
  }
}

export function assertWireCallFormat(
  pluginId: string,
  action: string,
  request: BridgeTypedValue,
  responseTypeName: string,
): void {
  if (!isBridgeIdentifier(pluginId) || !isBridgeIdentifier(action)) {
    throw new Error("Invalid bridge plugin id or action");
  }
  if (!isBridgeIdentifier(responseTypeName)) {
    throw new Error("Invalid bridge response type name");
  }
  assertTypedValue(request, "request");
}

export function assertResponsePayload(
  pluginId: string,
  action: string,
  responseTypeName: string,
  response: BridgeTypedValue,
): void {
  assertTypedValue(response, "response");
  if (response.typeName !== responseTypeName) {
    throw new Error(
      `Bridge plugin '${pluginId}.${action}' returned ${response.typeName}, expected ${responseTypeName}`,
    );
  }
}

export function validatePluginFactory(factory: BridgePluginFactory, moduleName: string): void {
  if (typeof factory.create !== "function") {
    throw new Error(`Invalid bridge plugin factory for module ${moduleName}`);
  }
}

function validateRequirementList(requirements: BridgeContextRequirement[], pluginId: string): void {
  for (let index: number = 0; index < requirements.length; index++) {
    const requirement = requirements[index];
    if (
      requirement !== "ability" &&
      requirement !== "window-stage" &&
      requirement !== "ui-context"
    ) {
      throw new Error(`Invalid context requirement '${requirement}' for '${pluginId}'`);
    }
    if (requirements.indexOf(requirement) !== index) {
      throw new Error(`Duplicate context requirement '${requirement}' for '${pluginId}'`);
    }
  }
}

export function validatePluginInstance(plugin: BridgePlugin, moduleName: string): void {
  if (!isBridgeIdentifier(plugin.id)) {
    throw new Error(`Invalid bridge plugin declaration for module ${moduleName}`);
  }
  validateRequirementList(normalizedRequirements(plugin.requires), plugin.id);
}

export function validatePluginDeclaration(
  declaration: BridgePluginDeclaration,
  moduleName: string,
): void {
  if (
    !isBridgeIdentifier(declaration.id) ||
    (declaration.execution !== "async" && declaration.execution !== "sync-main-thread") ||
    !Array.isArray(declaration.requires)
  ) {
    throw new Error(`Invalid Rust bridge plugin declaration for '${moduleName}'`);
  }
  validateRequirementList(declaration.requires, declaration.id);
}

export function assertPluginMatchesDeclaration(
  plugin: BridgePlugin,
  declaration: BridgePluginDeclaration,
): void {
  if (plugin.execution !== declaration.execution) {
    throw new Error(
      `Bridge plugin '${plugin.id}' execution mismatch: Rust=${declaration.execution}, ArkTS=${plugin.execution}`,
    );
  }
  const arktsRequirements = normalizedRequirements(plugin.requires);
  const rustRequirements = normalizedRequirements(declaration.requires);
  if (
    arktsRequirements.length !== rustRequirements.length ||
    arktsRequirements.some(
      (requirement: BridgeContextRequirement, index: number): boolean =>
        requirement !== rustRequirements[index],
    )
  ) {
    throw new Error(
      `Bridge plugin '${plugin.id}' context mismatch: Rust=${rustRequirements.join(",")}, ArkTS=${arktsRequirements.join(",")}`,
    );
  }
}
