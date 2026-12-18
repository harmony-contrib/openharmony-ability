import {
  BridgeComponentTouchEvent,
  BridgeContextRequirement,
  BridgeLifecycleEvent,
  BridgePlugin,
  BridgePluginContext,
  BridgePluginDeclaration,
  BridgePluginFactory,
  BridgePluginHookContext,
} from "../ability/type";
import { CancellableTaskScope } from "../runtime/CancellableTaskScope";
import type { TaskCancellationSignal } from "../runtime/CancellableTaskScope";
import {
  assertPluginMatchesDeclaration,
  MAX_LIFECYCLE_HISTORY,
  normalizedRequirements,
  PLUGIN_HOOK_TIMEOUT_MS,
  PLUGIN_HOOK_TIMEOUT_PREFIX,
  validatePluginDeclaration,
  validatePluginFactory,
  validatePluginInstance,
} from "./BridgeValidator";
import {
  BaseBridgePluginContext,
  BridgeContextHost,
  BridgePluginHookContextImpl,
} from "./BridgeContexts";

const CLAIMED_PLUGIN_INSTANCES: WeakSet<BridgePlugin> = new WeakSet();

export interface HostedPlugin {
  plugin: BridgePlugin;
  installed: boolean;
  installAttempted: boolean;
  installError?: string;
  hookError?: string;
  installing?: Promise<void>;
}

interface ActivePluginHook {
  label: string;
  scope: CancellableTaskScope;
}

export interface PluginManagerHost extends BridgeContextHost {
  readonly moduleName: string;
  isAbilityReady(): boolean;
  isAbilityLifecycleReady(): boolean;
  isWindowStageReady(): boolean;
  isWindowStageLifecycleReady(): boolean;
  isUiContextReady(): boolean;
  isUiContextLifecycleReady(): boolean;
  cancelCallsForPlugin(pluginId: string, reason: Error): void;
  waitForContextChange(signal: TaskCancellationSignal): Promise<void>;
  assertSignalActive(signal: TaskCancellationSignal): void;
}

/**
 * Owns plugin factory resolution, instance claiming, bounded hook execution (`onInstall`,
 * `onLifecycle`, `onClosing`, `onDispose`), lifecycle replay history, and readiness checks.
 */
export class BridgePluginManager {
  private readonly host: PluginManagerHost;
  private readonly pluginFactories: BridgePluginFactory[];
  private readonly plugins: Map<string, HostedPlugin> = new Map();
  private readonly lifecycleHistory: BridgeLifecycleEvent[] = [];
  private readonly activeHooks: ActivePluginHook[] = [];
  private configured: boolean = false;

  constructor(
    host: PluginManagerHost,
    pluginFactories: BridgePluginFactory[],
    builtInPlugin: BridgePlugin,
  ) {
    this.host = host;
    this.pluginFactories = pluginFactories;
    this.plugins.set(builtInPlugin.id, {
      plugin: builtInPlugin,
      installed: false,
      installAttempted: false,
    });
  }

  isConfigured(): boolean {
    return this.configured;
  }

  get(pluginId: string): HostedPlugin | undefined {
    return this.plugins.get(pluginId);
  }

  has(pluginId: string): boolean {
    return this.plugins.has(pluginId);
  }

  configure(declarations: BridgePluginDeclaration[]): void {
    if (this.configured) {
      throw new Error(`Bridge plugins are already configured for '${this.host.moduleName}'`);
    }
    const candidates: Map<string, BridgePlugin> = new Map();
    for (const factory of this.pluginFactories) {
      validatePluginFactory(factory, this.host.moduleName);
      const plugin = factory.create();
      validatePluginInstance(plugin, this.host.moduleName);
      if (this.plugins.has(plugin.id)) {
        throw new Error(
          `ArkTS bridge plugin factory '${plugin.id}' conflicts with a built-in plugin`,
        );
      }
      if (candidates.has(plugin.id)) {
        throw new Error(`Duplicate ArkTS bridge plugin factory '${plugin.id}'`);
      }
      candidates.set(plugin.id, plugin);
    }

    const declared: Map<string, boolean> = new Map();
    const selected: BridgePlugin[] = [];
    for (const declaration of declarations) {
      validatePluginDeclaration(declaration, this.host.moduleName);
      if (declared.has(declaration.id)) {
        throw new Error(`Rust bridge plugin '${declaration.id}' is declared more than once`);
      }
      declared.set(declaration.id, true);
      const plugin = candidates.get(declaration.id);
      if (plugin === undefined) {
        throw new Error(
          `Rust bridge plugin '${declaration.id}' has no matching ArkTS factory in NativeAbility.bridgePlugins`,
        );
      }
      assertPluginMatchesDeclaration(plugin, declaration);
      selected.push(plugin);
    }
    for (const plugin of selected) {
      if (CLAIMED_PLUGIN_INSTANCES.has(plugin)) {
        throw new Error(
          `Bridge plugin '${plugin.id}' instance cannot be reused across Ability-session hosts`,
        );
      }
    }
    for (const plugin of selected) {
      CLAIMED_PLUGIN_INSTANCES.add(plugin);
      plugin.attachContext?.(this.pluginContext(plugin.id));
      this.plugins.set(plugin.id, {
        plugin,
        installed: false,
        installAttempted: false,
      });
    }
    this.configured = true;
  }

  lookupOperational(pluginId: string): HostedPlugin {
    const entry = this.plugins.get(pluginId);
    if (!entry) {
      throw new Error(`Bridge plugin '${pluginId}' is not installed for '${this.host.moduleName}'`);
    }
    if (entry.hookError !== undefined) {
      throw new Error(entry.hookError);
    }
    return entry;
  }

  requirementsReady(entry: HostedPlugin): boolean {
    return this.missingRequirements(entry, true).length === 0;
  }

  missingRequirements(
    entry: HostedPlugin,
    requireLifecycleReady: boolean = true,
  ): BridgeContextRequirement[] {
    const missing: BridgeContextRequirement[] = [];
    const abilityReady = requireLifecycleReady
      ? this.host.isAbilityLifecycleReady()
      : this.host.isAbilityReady();
    if (!abilityReady) {
      missing.push("ability");
    }
    for (const requirement of normalizedRequirements(entry.plugin.requires)) {
      if (requirement === "window-stage") {
        const windowStageReady = requireLifecycleReady
          ? this.host.isWindowStageLifecycleReady()
          : this.host.isWindowStageReady();
        if (!windowStageReady) {
          missing.push(requirement);
        }
      }
      if (requirement === "ui-context") {
        const uiContextReady = requireLifecycleReady
          ? this.host.isUiContextLifecycleReady()
          : this.host.isUiContextReady();
        if (!uiContextReady) {
          missing.push(requirement);
        }
      }
    }
    return missing;
  }

  private rawRequirementsReady(entry: HostedPlugin): boolean {
    return this.missingRequirements(entry, false).length === 0;
  }

  pluginRequirementsReady(pluginId: string): boolean {
    const entry = this.plugins.get(pluginId);
    return entry !== undefined && entry.hookError === undefined && this.requirementsReady(entry);
  }

  async ensureActive(entry: HostedPlugin, signal: TaskCancellationSignal): Promise<void> {
    while (!this.requirementsReady(entry)) {
      this.host.assertSignalActive(signal);
      await this.host.waitForContextChange(signal);
    }
    this.host.assertSignalActive(signal);
    await this.activate(entry);
    this.host.assertSignalActive(signal);
  }

  async deliverLifecycle(event: BridgeLifecycleEvent): Promise<void> {
    if (!this.host.isClosingOrDisposed()) {
      await this.activateReadyPlugins();
    }
    this.recordLifecycle(event);
    const deliveries: Promise<void>[] = [];
    for (const entry of Array.from(this.plugins.values())) {
      if (!entry.installed || entry.hookError !== undefined || !entry.plugin.onLifecycle) {
        continue;
      }
      deliveries.push(this.deliverPluginLifecycle(entry, event));
    }
    await Promise.all(deliveries);
  }

  dispatchComponentTouch(event: BridgeComponentTouchEvent): void {
    for (const entry of this.plugins.values()) {
      if (!entry.installed || entry.hookError !== undefined || !this.requirementsReady(entry)) {
        continue;
      }
      try {
        entry.plugin.onComponentTouch?.(event, this.pluginContext(entry.plugin.id));
      } catch (error) {
        console.error(
          `[BridgeHost:${this.host.moduleName}] plugin '${entry.plugin.id}' input hook failed: ${String(error)}`,
        );
      }
    }
  }

  cancelHooksAndRunClosing(): void {
    for (const hook of this.activeHooks.slice()) {
      hook.scope.cancel(
        new Error(
          `Bridge session '${this.host.sessionId}' is closing during plugin hook '${hook.label}'`,
        ),
      );
    }
    for (const entry of Array.from(this.plugins.values())) {
      if (!(entry.installed || entry.installAttempted) || !entry.plugin.onClosing) {
        continue;
      }
      let running = true;
      const permit = (): boolean =>
        running && !this.host.isDisposed() && this.plugins.get(entry.plugin.id) === entry;
      const signal: TaskCancellationSignal = {
        isCancelled: (): boolean => !permit(),
        onCancel:
          (_listener: () => void): (() => void) =>
          (): void => {},
      };
      try {
        const result: ESObject = entry.plugin.onClosing(
          new BridgePluginHookContextImpl(this.host, entry.plugin.id, signal, permit),
        ) as ESObject;
        if (result && typeof result.then === "function") {
          Promise.resolve(result).catch((error: Error): void => {
            console.error(
              `Plugin '${entry.plugin.id}' asynchronous closing failed: ${String(error)}`,
            );
          });
          throw new Error("onClosing must complete synchronously");
        }
      } catch (error) {
        console.error(`Plugin '${entry.plugin.id}' closing failed: ${String(error)}`);
      } finally {
        running = false;
      }
    }
  }

  async disposeAll(): Promise<void> {
    const entries = Array.from(this.plugins.values());
    await Promise.all(
      entries.map(async (entry: HostedPlugin): Promise<void> => await this.disposePlugin(entry)),
    );
    this.plugins.clear();
  }

  private pluginContext(pluginId: string): BridgePluginContext {
    return new BaseBridgePluginContext(this.host, pluginId);
  }

  private async activateReadyPlugins(): Promise<void> {
    const activations: Promise<void>[] = [];
    for (const entry of Array.from(this.plugins.values())) {
      if (
        entry.installError === undefined &&
        entry.hookError === undefined &&
        this.rawRequirementsReady(entry)
      ) {
        activations.push(
          this.activate(entry).catch((error: Error): void => {
            console.error(
              `[BridgeHost:${this.host.moduleName}] plugin '${entry.plugin.id}' failed to install: ${String(error)}`,
            );
          }),
        );
      }
    }
    await Promise.all(activations);
  }

  private async activate(entry: HostedPlugin): Promise<void> {
    if (entry.installed || !this.rawRequirementsReady(entry)) {
      return;
    }
    if (entry.installError !== undefined) {
      throw new Error(entry.installError);
    }
    if (entry.hookError !== undefined) {
      throw new Error(entry.hookError);
    }
    if (!entry.installing) {
      entry.installing = Promise.resolve()
        .then(async (): Promise<void> => {
          entry.installAttempted = true;
          let installCompleted = false;
          try {
            if (entry.plugin.onInstall) {
              await this.runPluginHook(
                entry.plugin.id,
                "install",
                async (context: BridgePluginHookContext): Promise<void> => {
                  await entry.plugin.onInstall!(context);
                },
              );
            }
            installCompleted = true;
            await this.replayLifecycle(entry);
            entry.installed = true;
          } catch (error) {
            if (!installCompleted) {
              entry.installError = `Bridge plugin '${entry.plugin.id}' install failed: ${String(error)}`;
            }
            throw new Error(String(error));
          }
        })
        .finally((): void => {
          entry.installing = undefined;
        });
    }
    await entry.installing;
  }

  private async deliverPluginLifecycle(
    entry: HostedPlugin,
    event: BridgeLifecycleEvent,
  ): Promise<void> {
    const isTeardown =
      event.kind === "ui-context-destroy" ||
      event.kind === "window-stage-destroy" ||
      event.kind === "ability-destroy";
    try {
      await this.runPluginHook(
        entry.plugin.id,
        `lifecycle '${event.kind}'`,
        async (context: BridgePluginHookContext): Promise<void> => {
          await entry.plugin.onLifecycle!(event, context);
        },
        isTeardown,
      );
    } catch (error) {
      this.recordHookFailure(entry, error);
      console.error(
        `[BridgeHost:${this.host.moduleName}] plugin '${entry.plugin.id}' failed lifecycle '${event.kind}': ${String(error)}`,
      );
    }
  }

  private async replayLifecycle(entry: HostedPlugin): Promise<void> {
    if (!entry.plugin.onLifecycle) {
      return;
    }
    const snapshot = this.lifecycleHistory.slice();
    for (const event of snapshot) {
      try {
        await this.runPluginHook(
          entry.plugin.id,
          `replay lifecycle '${event.kind}'`,
          async (context: BridgePluginHookContext): Promise<void> => {
            await entry.plugin.onLifecycle!(event, context);
          },
        );
      } catch (error) {
        this.recordHookFailure(entry, error);
        console.error(
          `[BridgeHost:${this.host.moduleName}] plugin '${entry.plugin.id}' failed replay lifecycle '${event.kind}': ${String(error)}`,
        );
        if (entry.hookError !== undefined) {
          return;
        }
      }
    }
  }

  private async disposePlugin(entry: HostedPlugin): Promise<void> {
    try {
      if (entry.installing !== undefined) {
        try {
          await entry.installing;
        } catch {}
      }
      if (entry.installAttempted && entry.plugin.onDispose) {
        await this.runPluginHook(
          entry.plugin.id,
          "dispose",
          async (context: BridgePluginHookContext): Promise<void> => {
            await entry.plugin.onDispose!(context);
          },
          true,
        );
      }
    } catch (error) {
      console.error(
        `[BridgeHost:${this.host.moduleName}] plugin '${entry.plugin.id}' failed dispose: ${String(error)}`,
      );
    }
  }

  private async runPluginHook(
    pluginId: string,
    label: string,
    operation: (context: BridgePluginHookContext) => Promise<void>,
    teardown: boolean = false,
  ): Promise<void> {
    const scope = new CancellableTaskScope(
      `Bridge plugin '${pluginId}' hook '${label}'`,
      PLUGIN_HOOK_TIMEOUT_MS,
    );
    const activeHook: ActivePluginHook = { label, scope };
    this.activeHooks.push(activeHook);
    let running = true;
    const owner = this.plugins.get(pluginId);
    try {
      await scope.run<void>(async (signal: TaskCancellationSignal): Promise<void> => {
        const permit = teardown
          ? (): boolean => running && !signal.isCancelled() && this.plugins.get(pluginId) === owner
          : undefined;
        await operation(new BridgePluginHookContextImpl(this.host, pluginId, signal, permit));
      });
    } catch (error) {
      if (scope.didTimeOut()) {
        throw new Error(`${PLUGIN_HOOK_TIMEOUT_PREFIX}${String(error)}`);
      }
      throw new Error(String(error));
    } finally {
      running = false;
      const index = this.activeHooks.indexOf(activeHook);
      if (index >= 0) {
        this.activeHooks.splice(index, 1);
      }
    }
  }

  private recordLifecycle(event: BridgeLifecycleEvent): void {
    const needsReplay = Array.from(this.plugins.values()).some(
      (entry: HostedPlugin): boolean =>
        !entry.installed && entry.installError === undefined && entry.hookError === undefined,
    );
    if (!needsReplay) {
      this.lifecycleHistory.splice(0, this.lifecycleHistory.length);
      return;
    }
    if (this.lifecycleHistory.length >= MAX_LIFECYCLE_HISTORY) {
      const evictableIndex = this.lifecycleHistory.findIndex(
        (recorded: BridgeLifecycleEvent): boolean =>
          recorded.kind === "configuration-updated" ||
          recorded.kind === "memory-level" ||
          recorded.kind === "window-stage-event",
      );
      if (evictableIndex >= 0) {
        this.lifecycleHistory.splice(evictableIndex, 1);
      } else {
        this.lifecycleHistory.splice(this.lifecycleHistory.length > 1 ? 1 : 0, 1);
      }
    }
    this.lifecycleHistory.push(event);
  }

  private recordHookFailure(entry: HostedPlugin, error: ESObject): void {
    if (String(error).indexOf(PLUGIN_HOOK_TIMEOUT_PREFIX) < 0 || entry.hookError !== undefined) {
      return;
    }
    entry.hookError = `Bridge plugin '${entry.plugin.id}' was disabled after a lifecycle hook timeout: ${String(error)}`;
    this.host.cancelCallsForPlugin(entry.plugin.id, new Error(entry.hookError));
  }
}
