const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const { registerHooks, stripTypeScriptTypes } = require("node:module");
const os = require("node:os");
const path = require("node:path");
const { test } = require("node:test");
const { pathToFileURL } = require("node:url");

const REPO = path.resolve(__dirname, "..");
const BASE_COMMIT = "87d59231b19df2efc6a717d052128e7aa07d1bdf";
const BETA8_COMMIT = "f087650873321ac9ad6e893d0e7ba549add14c4b";
const STRICT_PR148_DIFF = process.env.OHOS_PR148_STRICT_DIFF === "1";

// ---------------------------------------------------------------------------
// 1. Minimal ArkTS -> ESM transpiler (uses Node's built-in TypeScript stripper
//    and supports both temp-dir execution and OHOS_GEOM_IN_MEMORY=1).
// ---------------------------------------------------------------------------

function findMatchingDelimiter(src, openIdx, openCh, closeCh) {
  let depth = 0;
  let quote = null;
  let inLineComment = false;
  let inBlockComment = false;
  for (let i = openIdx; i < src.length; i++) {
    const ch = src[i];
    const next = src[i + 1];
    if (inLineComment) {
      if (ch === "\n") inLineComment = false;
      continue;
    }
    if (inBlockComment) {
      if (ch === "*" && next === "/") {
        inBlockComment = false;
        i += 1;
      }
      continue;
    }
    if (quote !== null) {
      if (ch === "\\") {
        i += 1;
        continue;
      }
      if (ch === quote) quote = null;
      continue;
    }
    if (ch === "/" && next === "/") {
      inLineComment = true;
      i += 1;
      continue;
    }
    if (ch === "/" && next === "*") {
      inBlockComment = true;
      i += 1;
      continue;
    }
    if (ch === '"' || ch === "'" || ch === "`") {
      quote = ch;
      continue;
    }
    if (ch === openCh) depth += 1;
    else if (ch === closeCh) {
      depth -= 1;
      if (depth === 0) return i;
    }
  }
  return -1;
}

function extractCallArg(src, methodMarker, afterMarker = null) {
  let startFrom = 0;
  if (afterMarker !== null) {
    const anchor = src.indexOf(afterMarker);
    if (anchor < 0) return null;
    startFrom = anchor + afterMarker.length;
  }
  const idx = src.indexOf(methodMarker, startFrom);
  if (idx < 0) return null;
  const openParen = src.indexOf("(", idx);
  if (openParen < 0) return null;
  const closeParen = findMatchingDelimiter(src, openParen, "(", ")");
  if (closeParen < 0) return null;
  return src.slice(openParen + 1, closeParen).trim();
}

function replaceArkUiBuildBodies(src, { extractHandlers = [] } = {}) {
  let out = src;
  let searchFrom = 0;
  while (true) {
    const match = /\n([ \t]*)build\s*\(\s*\)\s*\{/.exec(out.slice(searchFrom));
    if (!match) break;
    const matchStart = searchFrom + match.index;
    const indent = match[1];
    const openBrace = out.indexOf("{", matchStart);
    const closeBrace = findMatchingDelimiter(out, openBrace, "{", "}");
    if (closeBrace < 0) break;
    const buildBody = out.slice(openBrace + 1, closeBrace);
    const extras = [];
    for (const spec of extractHandlers) {
      const arg = extractCallArg(buildBody, spec.marker, spec.afterMarker ?? null);
      if (arg !== null) {
        extras.push(
          `\n${indent}${spec.methodName}(${spec.params}): ESObject {\n` +
            `${indent}  const fn = ${arg};\n` +
            `${indent}  return fn(${spec.callArgs});\n` +
            `${indent}}`,
        );
      }
    }
    const replacement = `\n${indent}build(): void {}${extras.join("")}`;
    out = out.slice(0, matchStart) + replacement + out.slice(closeBrace + 1);
    searchFrom = matchStart + replacement.length;
  }
  return out;
}

function stripDecoratorWithBalancedArgs(src, decoratorName) {
  let out = src;
  const marker = `@${decoratorName}`;
  while (true) {
    const idx = out.indexOf(marker);
    if (idx < 0) break;
    let end = idx + marker.length;
    while (end < out.length && (out[end] === " " || out[end] === "\t")) end += 1;
    if (out[end] === "(") {
      const closeParen = findMatchingDelimiter(out, end, "(", ")");
      if (closeParen >= 0) end = closeParen + 1;
    }
    if (out[end] === "\r") end += 1;
    if (out[end] === "\n") end += 1;
    out = out.slice(0, idx) + out.slice(end);
  }
  return out;
}

function replaceArkUiBuilderBodies(src) {
  let out = src;
  let searchFrom = 0;
  while (true) {
    const idx = out.indexOf("@Builder", searchFrom);
    if (idx < 0) break;
    const openBrace = out.indexOf("{", idx);
    if (openBrace < 0) break;
    const closeBrace = findMatchingDelimiter(out, openBrace, "{", "}");
    if (closeBrace < 0) break;
    const header = out.slice(idx + "@Builder".length, openBrace);
    out = out.slice(0, idx) + header + "{}" + out.slice(closeBrace + 1);
    searchFrom = idx + header.length + 2;
  }
  return out;
}

function preprocessArkUiComponents(src, options = {}) {
  let out = src;
  out = stripDecoratorWithBalancedArgs(out, "Entry");
  out = out.replace(/@Component\s*\n?/g, "");
  out = replaceArkUiBuilderBodies(out);
  if (options.exportStructs) {
    out = out.replace(/^(\s*)(?:export\s+)?struct\s+([A-Za-z0-9_]+)\s*\{/gm, "$1export class $2 {");
  } else {
    out = out.replace(/^(\s*)export\s+struct\s+([A-Za-z0-9_]+)\s*\{/gm, "$1export class $2 {");
    out = out.replace(/^(\s*)struct\s+([A-Za-z0-9_]+)\s*\{/gm, "$1class $2 {");
  }
  out = out.replace(
    /@(?:Prop|State|StorageProp|LocalStorageProp|StorageLink|Watch|Link|Provide|Consume|ObjectLink)(?:\s*\([^)]*\))?\s*/g,
    "",
  );
  out = replaceArkUiBuildBodies(out, options);
  return out;
}

const TYPE_ONLY_IMPORTS = new Set([
  "AbilityInitContext",
  "AboutMetadataData",
  "ApplicationLifecycle",
  "AsyncBridgePlugin",
  "BottomBarSnapshot",
  "BridgeBindings",
  "BridgeCallContext",
  "BridgeComponentTouchEvent",
  "BridgeContextRequirement",
  "BridgeDispatchHook",
  "BridgeLifecycleEvent",
  "BridgePlugin",
  "BridgePluginContext",
  "BridgePluginDeclaration",
  "BridgePluginFactory",
  "BridgePluginHookContext",
  "BridgeSurfaceRegion",
  "BridgeTypedValue",
  "ComponentWindowBindingInfo",
  "ComponentWindowChannel",
  "DecodedBarItem",
  "DecodedTabItem",
  "DisplayPosition",
  "KeyEventPayload",
  "MainThreadSyncBridgePlugin",
  "MenuBarPort",
  "MenuBarSlotBuilder",
  "MenuBarSlotProps",
  "MenuDataCallback",
  "MenuItemData",
  "Module",
  "NavigationPort",
  "NavigationSlotBuilder",
  "NavigationSlotProps",
  "NormalizedConfiguration",
  "PredefinedType",
  "SubWindowOptions",
  "TopBarSnapshot",
  "WindowAvoidAreaEventWrap",
  "WindowFocusEventWrap",
  "WindowPromptChoiceRequest",
  "WindowPromptRequest",
  "WindowRectEventWrap",
  "WindowRectSnapshot",
  "WindowSizeEventWrap",
]);

function stripInterfaceOnlyImportsAndReexports(src) {
  let out = src;
  out = out.replace(/export\s*\{\s*SubWindowOptions\s*\}\s*from\s*"[^"]+";/g, "");
  out = out.replace(
    /export\s*\{[\s\S]*?WindowRectEventWrap[\s\S]*?\}\s*from\s*"\.\/WindowEventTypes";/g,
    "",
  );
  out = out
    .replace(/import\s+window\s+from\s+"@ohos\.window";/g, 'import { window } from "@ohos.window";')
    .replace(
      /import\s+display\s+from\s+"@ohos\.display";/g,
      'import { display } from "@ohos.display";',
    )
    .replace(
      /import\s+common\s+from\s+"@ohos\.app\.ability\.common";/g,
      'import { common } from "@ohos.app.ability.common";',
    )
    .replace(
      /import\s+resourceManager\s+from\s+"@ohos\.resourceManager";/g,
      'import { resourceManager } from "@ohos.resourceManager";',
    )
    .replace(
      /import\s+pointer\s+from\s+"@ohos\.multimodalInput\.pointer";/g,
      'import { pointer } from "@ohos.multimodalInput.pointer";',
    )
    .replace(
      /import\s+web_webview\s+from\s+"@ohos\.web\.webview";/g,
      'import { web_webview } from "@ohos.web.webview";',
    );

  out = out.replace(
    /(import|export)\s*\{([^}]+)\}\s*from\s*(["'][^"']+["']);/g,
    (full, keyword, specList, srcLit) => {
      if (srcLit.includes("@ohos.") || srcLit.includes("@kit.")) {
        return full;
      }
      const items = specList
        .split(",")
        .map((s) => s.trim())
        .filter(Boolean);
      const valueItems = [];
      const typeItems = [];
      for (const item of items) {
        const baseName = item
          .split(/\s+as\s+/)[0]
          .replace(/^type\s+/, "")
          .trim();
        if (item.startsWith("type ") || TYPE_ONLY_IMPORTS.has(baseName)) {
          typeItems.push(item.replace(/^type\s+/, ""));
        } else {
          valueItems.push(item);
        }
      }
      const lines = [];
      if (typeItems.length > 0) {
        lines.push(`${keyword} type { ${typeItems.join(", ")} } from ${srcLit};`);
      }
      if (valueItems.length > 0) {
        lines.push(`${keyword} { ${valueItems.join(", ")} } from ${srcLit};`);
      }
      return lines.join("\n");
    },
  );
  return out;
}

function rewriteSpecifiers(code, fromTempRelPath) {
  const depth = fromTempRelPath.split("/").length - 1;
  const toRoot = depth === 0 ? "./" : "../".repeat(depth);
  const mockUrl = `${toRoot}mock_platform.mjs`;

  return code
    .replace(/(from\s+["'])([^"']+)(["'])/g, (full, pre, spec, post) => {
      if (spec.startsWith("@ohos.") || spec.startsWith("@kit.")) {
        return `${pre}${mockUrl}${post}`;
      }
      if (spec === "@ohos-rs/ability") {
        return `${pre}${toRoot}native_ability/index.mjs${post}`;
      }
      if (spec.startsWith(".")) {
        const clean = spec.endsWith(".mjs") ? spec : `${spec}.mjs`;
        return `${pre}${clean}${post}`;
      }
      return full;
    })
    .replace(
      /(import\s*\(\s*["'])((?:@ohos\.|@kit\.)[^"']+)(["']\s*\))/g,
      (_full, pre, _spec, post) => `${pre}${mockUrl}${post}`,
    );
}

const VIRTUAL_ROOT = "file:///__virtual_ohos_geom__/";
const virtualFiles = new Map();
let virtualHooksRegistered = false;
let cachedRuntimePromise = null;

function ensureVirtualModuleHooks() {
  if (virtualHooksRegistered) return;
  virtualHooksRegistered = true;
  if (typeof registerHooks !== "function") {
    throw new Error("module.registerHooks is unavailable for OHOS_GEOM_IN_MEMORY=1");
  }
  registerHooks({
    resolve(specifier, context, nextResolve) {
      if (specifier.startsWith(VIRTUAL_ROOT)) {
        return { url: specifier, shortCircuit: true };
      }
      if (context.parentURL && context.parentURL.startsWith(VIRTUAL_ROOT)) {
        const resolved = new URL(specifier, context.parentURL).href;
        if (virtualFiles.has(resolved)) {
          return { url: resolved, shortCircuit: true };
        }
      }
      return nextResolve(specifier, context);
    },
    load(url, context, nextLoad) {
      if (virtualFiles.has(url)) {
        return {
          format: "module",
          source: virtualFiles.get(url),
          shortCircuit: true,
        };
      }
      return nextLoad(url, context);
    },
  });
}

function installArkGlobals() {
  const appStore = new Map();
  globalThis.AppStorage = {
    get(key) {
      return appStore.get(key);
    },
    set(key, value) {
      appStore.set(key, value);
      return true;
    },
    setOrCreate(key, value) {
      appStore.set(key, value);
    },
    clear() {
      appStore.clear();
    },
  };
  globalThis.LocalStorage = class LocalStorage {
    constructor() {
      this._map = new Map();
    }
    get(key) {
      return this._map.get(key);
    }
    setOrCreate(key, value) {
      this._map.set(key, value);
      return true;
    }
    has(key) {
      return this._map.has(key);
    }
    static getShared() {
      return new globalThis.LocalStorage();
    }
  };
  globalThis.wrapBuilder = (fn) => ({ builder: fn });
  globalThis.$r = (name) => ({ id: 1, name });
  globalThis.TouchType = { Down: 0, Up: 1, Move: 2, Cancel: 3 };
  globalThis.MouseAction = { Press: 1, Release: 2, Move: 3 };
  globalThis.DismissReason = { PRESS_BACK: 0, TOUCH_OUTSIDE: 1, CLOSE_BUTTON: 2 };
  globalThis.DialogAlignment = { Center: 0 };
  globalThis.HitTestMode = { Default: 0, Block: 1, Transparent: 2, None: 3 };
  globalThis.Color = { Transparent: "#00000000", White: "#ffffffff", Red: "#ffff0000" };
}

function loadRuntime() {
  if (cachedRuntimePromise !== null) return cachedRuntimePromise;
  cachedRuntimePromise = buildRuntime();
  return cachedRuntimePromise;
}

async function buildRuntime() {
  installArkGlobals();

  let tempRoot = null;
  let useInMemory = process.env.OHOS_GEOM_IN_MEMORY === "1";
  if (!useInMemory) {
    try {
      tempRoot = fs.mkdtempSync(path.join(os.tmpdir(), "ohos-win-geom-test-"));
      process.on("exit", () => {
        try {
          fs.rmSync(tempRoot, { recursive: true, force: true });
        } catch {}
      });
    } catch (error) {
      const code = error && typeof error === "object" ? error.code : undefined;
      if (
        (code === "EROFS" || code === "EPERM" || code === "EACCES") &&
        typeof registerHooks === "function"
      ) {
        useInMemory = true;
      } else {
        throw error;
      }
    }
  }
  if (useInMemory) {
    ensureVirtualModuleHooks();
  }

  function writeTemp(relPath, content) {
    if (useInMemory) {
      const norm = relPath.replace(/\\/g, "/");
      const url = new URL(norm, VIRTUAL_ROOT).href;
      virtualFiles.set(url, content);
      return url;
    }
    const full = path.join(tempRoot, relPath);
    fs.mkdirSync(path.dirname(full), { recursive: true });
    fs.writeFileSync(full, content, "utf8");
    return full;
  }

  function importTemp(rel) {
    if (useInMemory) {
      return import(new URL(rel.replace(/\\/g, "/"), VIRTUAL_ROOT).href);
    }
    return import(pathToFileURL(path.join(tempRoot, rel)).href);
  }

  function transpileSource(src, outRel, options = {}) {
    let prepared = src;
    if (options.arkUi) {
      prepared = preprocessArkUiComponents(prepared, options.arkUi);
    }
    prepared = stripInterfaceOnlyImportsAndReexports(prepared);
    const transformed = stripTypeScriptTypes(prepared, { mode: "transform" });
    const rewritten = rewriteSpecifiers(transformed, outRel);
    return writeTemp(outRel, rewritten);
  }

  function transpileEts(repoRelPath, options = {}) {
    const src = fs.readFileSync(path.join(REPO, repoRelPath), "utf8");
    const outRel = repoRelPath.replace(/\.ets$/, ".mjs");
    return transpileSource(src, outRel, options);
  }

  // Mock platform runtime shared by all transpiled production modules.
  writeTemp(
    "mock_platform.mjs",
    `
export const platformState = {
  sdkApiVersion: 26,
  deviceType: "2in1",
  windowsByName: new Map(),
  displaysById: new Map(),
  allDisplays: [],
  loadedModules: new Map(),
  shiftAppWindowFocusCalls: [],
  pointerStyleCalls: [],
  customCursorCalls: [],
  missionWindowIconCalls: [],
  displayListeners: new Map(),
  windowsByCoordinate: [],
  pasteboardText: "",
  pasteboardSetDataCalls: [],
  startAbilityCalls: [],
  startAbilityHook: null,
  hideAbilityCalls: 0,
  targetVersion: 20,
  bundleInfoCalls: 0,
  throwOnBundleInfo: false,
};

export function resetPlatformState() {
  platformState.sdkApiVersion = 26;
  platformState.deviceType = "2in1";
  platformState.windowsByName.clear();
  platformState.displaysById = new Map([
    [0, { id: 0, width: 2560, height: 1600, densityPixels: 2, x: 0, y: 0, getAvailableArea: async () => ({ left: 0, top: 0, width: 2560, height: 1600 }) }],
    [1, { id: 1, width: 3840, height: 2160, densityPixels: 2, x: 2560, y: 0, getAvailableArea: async () => ({ left: 2560, top: 0, width: 3840, height: 2160 }) }],
  ]);
  platformState.allDisplays = [
    platformState.displaysById.get(0),
    platformState.displaysById.get(1),
  ];
  platformState.loadedModules.clear();
  platformState.shiftAppWindowFocusCalls = [];
  platformState.pointerStyleCalls = [];
  platformState.customCursorCalls = [];
  platformState.missionWindowIconCalls = [];
  platformState.displayListeners.clear();
  platformState.windowsByCoordinate = [];
  platformState.pasteboardText = "";
  platformState.pasteboardSetDataCalls = [];
  platformState.startAbilityCalls = [];
  platformState.startAbilityHook = null;
  platformState.hideAbilityCalls = 0;
  platformState.targetVersion = 20;
  platformState.bundleInfoCalls = 0;
  platformState.throwOnBundleInfo = false;
}
resetPlatformState();

globalThis.loadNativeModule = (libName) => {
  const mod = platformState.loadedModules.get(libName);
  if (!mod) throw new Error("Mock loadNativeModule: unknown " + libName);
  return mod;
};

export const hilog = { debug() {}, info() {}, warn() {}, error() {} };
export class BusinessError extends Error {}
export class Configuration {}
export class Want {}
export const deviceInfo = {
  get sdkApiVersion() { return platformState.sdkApiVersion; },
  get deviceType() { return platformState.deviceType; },
};
export const systemDateTime = { getTime: () => Date.now() };
export const buffer = { from: (v) => Buffer.from(v) };
export const emitter = { on() {}, off() {}, emit() {} };
export const common = {};
export const bundleManager = {
  BundleFlag: {
    GET_BUNDLE_INFO_DEFAULT: 0x00000000,
    GET_BUNDLE_INFO_WITH_APPLICATION: 0x00000001,
  },
  getBundleInfoForSelfSync(_flags) {
    platformState.bundleInfoCalls += 1;
    if (platformState.throwOnBundleInfo) {
      throw new Error("bundleManager unavailable");
    }
    return { targetVersion: platformState.targetVersion };
  },
};
export const resourceManager = {};
export const web_webview = { WebviewController: class WebviewController {} };
export default { WebviewController: { initializeWebEngine() {} } };

export const window = {
  RectChangeReason: { UNDEFINED: 0, MAXIMIZE: 1, RECOVER: 2, MOVE: 3, DRAG: 4, DRAG_START: 5, DRAG_END: 6 },
  WindowStatusType: { UNDEFINED: 0, FULL_SCREEN: 1, MAXIMIZE: 2, MINIMIZE: 3, FLOATING: 4, SPLIT_SCREEN: 5 },
  WindowEventType: { WINDOW_SHOWN: 1, WINDOW_ACTIVE: 2, WINDOW_INACTIVE: 3, WINDOW_HIDDEN: 4, WINDOW_DESTROYED: 7 },
  MaximizePresentation: { FOLLOW_APP_IMMERSIVE_SETTING: 0, EXIT_IMMERSIVE: 1, ENTER_IMMERSIVE: 2 },
  AvoidAreaType: { TYPE_SYSTEM: 0, TYPE_CUTOUT: 1, TYPE_SYSTEM_GESTURE: 2, TYPE_KEYBOARD: 3, TYPE_NAVIGATION_INDICATOR: 4 },
  findWindow(name) {
    const win = platformState.windowsByName.get(name);
    if (!win) throw new Error("findWindow: unknown window " + name);
    return win;
  },
  async shiftAppWindowFocus(src, dst) {
    platformState.shiftAppWindowFocusCalls.push({ src, dst });
  },
  async getWindowsByCoordinate() {
    return platformState.windowsByCoordinate.slice();
  },
};

export const display = {
  getDefaultDisplaySync() { return platformState.displaysById.get(0); },
  getDisplayByIdSync(id) {
    const d = platformState.displaysById.get(id);
    if (!d) throw new Error("Unknown display " + id);
    return d;
  },
  async getAllDisplays() { return platformState.allDisplays.slice(); },
  on(ev, fn) {
    if (!platformState.displayListeners.has(ev)) platformState.displayListeners.set(ev, new Set());
    platformState.displayListeners.get(ev).add(fn);
  },
  off(ev, fn) { platformState.displayListeners.get(ev)?.delete(fn); },
};

let nextFrameNodeUniqueId = 100;
export class FrameNode {
  constructor(uiContext) {
    this.uiContext = uiContext;
    this.children = [];
    this.disposed = false;
    this.uniqueId = ++nextFrameNodeUniqueId;
    this.responseRegionCalls = [];
    const self = this;
    this.commonAttribute = {
      width() { return this; },
      height() { return this; },
      responseRegion(r) { self.responseRegionCalls.push(r); return this; },
      mouseResponseRegion() { return this; },
    };
  }
  appendChild(child) { this.children.push(child); }
  removeChild(child) {
    const idx = this.children.indexOf(child);
    if (idx >= 0) this.children.splice(idx, 1);
  }
  getUniqueId() { return this.uniqueId; }
  getMeasuredSize() { return { width: 100, height: 100 }; }
  getPositionToWindowWithTransform() { return { x: 0, y: 0 }; }
  dispose() { this.disposed = true; }
}

export class NodeController {}
export class UIContext {}
export class ComponentContent {
  constructor(uiContext, builder, model) {
    this.uiContext = uiContext;
    this.builder = builder;
    this.model = model;
    this.disposed = false;
  }
  dispose() { this.disposed = true; }
}
export class NodeContent {}
export class CursorController {}
export class SymbolGlyphModifier {}
export const LengthMetrics = { vp: (v) => v };

export class UIAbility {
  constructor() {
    this.context = createMockAbilityContext();
  }
}

export function createMockAbilityContext() {
  return {
    filesDir: "/tmp/test-files",
    config: { language: "zh-CN", colorMode: 0, direction: 0, screenDensity: 320, displayId: 0, hasPointerDevice: true, fontSizeScale: 1, fontWeightScale: 1, mcc: "", mnc: "" },
    abilityInfo: { bundleName: "com.test.app", moduleName: "entry", name: "EntryAbility", label: "Test", labelId: 0, iconId: 1 },
    applicationInfo: { iconId: 1 },
    currentHapModuleInfo: { name: "entry", mainElementName: "EntryAbility" },
    resourceManager: {
      getStringSync: () => "Test",
      getColorSync: () => 0xffffffff,
      async getMediaContent() { return new Uint8Array([1, 2, 3, 4]); },
    },
    async setMissionWindowIcon(pixelMap) { platformState.missionWindowIconCalls.push(pixelMap); },
    async startAbility(want, options) {
      platformState.startAbilityCalls.push({ want, options, context: this });
      if (platformState.startAbilityHook) {
        await platformState.startAbilityHook(want, options);
      }
    },
    async hideAbility() { platformState.hideAbilityCalls += 1; },
    async terminateSelf() {},
  };
}

export const AbilityConstant = {
  LaunchReason: { CONTINUATION: 5 },
  OnContinueResult: { AGREE: 0, MISMATCH: 2 },
  OnSaveResult: { RECOVERY_AGREE: 0 },
};
export const ConfigurationConstant = {
  ColorMode: { COLOR_MODE_NOT_SET: -1 },
  Direction: { DIRECTION_NOT_SET: -1 },
  ScreenDensity: { SCREEN_DENSITY_NOT_SET: 0 },
};
export const KeyCode = { KEYCODE_ESCAPE: 2070 };
export const pasteboard = {
  MIMETYPE_TEXT_PLAIN: "text/plain",
  createData(_mimeType, text) { return { text, getPrimaryText: () => text }; },
  getSystemPasteboard() {
    return {
      async getData() { return { getPrimaryText: () => platformState.pasteboardText }; },
      async setData(data) { platformState.pasteboardSetDataCalls.push(data?.text ?? ""); },
    };
  },
};
export const pointer = {
  PointerStyle: { WEST_EAST: 1, NORTH_SOUTH: 2, NORTH_WEST_SOUTH_EAST: 3 },
  async setPointerVisible() {},
  setPointerStyleSync(id, style) { platformState.pointerStyleCalls.push({ id, style }); },
  async setCustomCursor(id, pixelMap, hx, hy) { platformState.customCursorCalls.push({ id, pixelMap, hx, hy }); },
};
export const image = {
  PixelMapFormat: { RGBA_8888: 3 },
  AlphaType: { UNPREMUL: 3 },
  createImageSource() { return { async createPixelMap() { return { async release() {} }; } }; },
  async createPixelMap() { return { async release() {} }; },
};
export const notificationManager = {
  ContentType: { NOTIFICATION_CONTENT_BASIC_TEXT: 0 },
  async publish() {},
  async requestEnableNotification() {},
};
export const inputMethod = {
  getController() { return { async updateCursor() {} }; },
};
`,
  );

  // Transpile real production files from native_ability and plugins.
  const plainEts = [
    "native_ability/src/main/ets/helper/constants.ets",
    "native_ability/src/main/ets/helper/window_flags.ets",
    "native_ability/src/main/ets/helper/key_synthesis.ets",
    "native_ability/src/main/ets/helper/cursor_feed.ets",
    "native_ability/src/main/ets/helper/loadable.ets",
    "native_ability/src/main/ets/helper/bridge_plugin_utils.ets",
    "native_ability/src/main/ets/runtime/SerialTaskQueue.ets",
    "native_ability/src/main/ets/runtime/CancellableTaskScope.ets",
    "native_ability/src/main/ets/runtime/NativeModuleLoader.ets",
    "native_ability/src/main/ets/runtime/AbilityStateCodec.ets",
    "native_ability/src/main/ets/runtime/BackPress.ets",
    "native_ability/src/main/ets/ability/type.ets",
    "native_ability/src/main/ets/window/WindowEventTypes.ets",
    "native_ability/src/main/ets/window/WindowAttachmentRegistry.ets",
    "native_ability/src/main/ets/window/WindowManager.ets",
    "native_ability/src/main/ets/bridge/BridgeHost.ets",
    "native_ability/src/main/ets/ability/ProcessInitializer.ets",
    "native_ability/src/main/ets/ability/NativeAbility.ets",
    "native_ability/src/main/ets/ability/NativeWindowAbility.ets",
    "native_ability/index.ets",
    "plugins/window/src/main/ets/DisplayGeometry.ets",
    "plugins/window/src/main/ets/CustomCursor.ets",
    "plugins/window/src/main/ets/WindowIcon.ets",
    "plugins/window/src/main/ets/PromptDialogs.ets",
    "plugins/window/src/main/ets/WindowPlugin.ets",
    "plugins/navigation/src/main/ets/NavigationState.ets",
    "plugins/menu/src/main/ets/menu_types.ets",
    "plugins/menu/src/main/ets/accelerator_matcher.ets",
    "plugins/menu/src/main/ets/MenuWindowRegistry.ets",
    "plugins/menu/src/main/ets/menu.ets",
  ];
  for (const rel of plainEts) {
    transpileEts(rel);
  }

  transpileEts("native_ability/src/main/ets/components/WindowTitleBar.ets", { arkUi: {} });
  transpileEts("native_ability/src/main/ets/components/MenuBarSlot.ets", { arkUi: {} });
  transpileEts("native_ability/src/main/ets/components/NavigationSlot.ets", { arkUi: {} });
  transpileEts("native_ability/src/main/ets/components/MainPage.ets", {
    arkUi: { exportStructs: true },
  });
  transpileEts("native_ability/src/main/ets/components/DefaultXComponent.ets", {
    arkUi: {
      extractHandlers: [
        {
          marker: ".onAreaChange(",
          methodName: "__triggerOnAreaChange",
          params: "oldArea: ESObject, newArea: ESObject",
          callArgs: "oldArea, newArea",
        },
      ],
    },
  });
  transpileEts("native_ability/src/main/ets/components/FloatPage.ets", {
    arkUi: {
      exportStructs: true,
      extractHandlers: [
        {
          marker: ".onKeyPreIme(",
          methodName: "__triggerOnKeyPreIme",
          params: "event: ESObject",
          callArgs: "event",
        },
        {
          marker: ".onTouch(",
          methodName: "__triggerOnTouch",
          params: "event: ESObject",
          callArgs: "event",
        },
        {
          marker: ".onActionStart(",
          afterMarker: "PanGesture({ direction: PanDirection.Horizontal })",
          methodName: "__triggerRightResizeStart",
          params: "",
          callArgs: "",
        },
        {
          marker: ".onActionUpdate(",
          afterMarker: "PanGesture({ direction: PanDirection.Horizontal })",
          methodName: "__triggerRightResizeUpdate",
          params: "event: ESObject",
          callArgs: "event",
        },
        {
          marker: ".onActionStart(",
          afterMarker: "PanGesture({ direction: PanDirection.Vertical })",
          methodName: "__triggerBottomResizeStart",
          params: "",
          callArgs: "",
        },
        {
          marker: ".onActionUpdate(",
          afterMarker: "PanGesture({ direction: PanDirection.Vertical })",
          methodName: "__triggerBottomResizeUpdate",
          params: "event: ESObject",
          callArgs: "event",
        },
        {
          marker: ".onActionStart(",
          afterMarker: "PanGesture({ direction: PanDirection.All })",
          methodName: "__triggerCornerResizeStart",
          params: "",
          callArgs: "",
        },
        {
          marker: ".onActionUpdate(",
          afterMarker: "PanGesture({ direction: PanDirection.All })",
          methodName: "__triggerCornerResizeUpdate",
          params: "event: ESObject",
          callArgs: "event",
        },
      ],
    },
  });
  transpileEts("plugins/window/src/main/ets/RawWindowPage.ets", { arkUi: {} });
  transpileEts("plugins/window/src/main/ets/PromptChoices.ets", { arkUi: {} });
  transpileEts("plugins/menu/src/main/ets/MenuBarComponent.ets", { arkUi: {} });
  transpileEts("plugins/navigation/src/main/ets/NavigationBarComponent.ets", {
    arkUi: {
      extractHandlers: [
        {
          marker: ".onAreaChange(",
          methodName: "__triggerOnAreaChange",
          params: "oldArea: ESObject, newArea: ESObject",
          callArgs: "oldArea, newArea",
        },
      ],
    },
  });

  // Historical f087650 (1.0.0-beta.8) WindowPlugin.ets for backward compatibility tests.
  // Skip ONLY when git object is unavailable (e.g. shallow clone); any transpilation or
  // import failure must fail loudly.
  let beta8WindowPluginMod = null;
  let hasBeta8History = false;
  try {
    execFileSync(
      "git",
      ["cat-file", "-e", `${BETA8_COMMIT}:plugins/window/src/main/ets/WindowPlugin.ets`],
      { cwd: REPO, stdio: "ignore" },
    );
    hasBeta8History = true;
  } catch {
    hasBeta8History = false;
  }
  if (hasBeta8History) {
    const beta8Src = execFileSync(
      "git",
      ["show", `${BETA8_COMMIT}:plugins/window/src/main/ets/WindowPlugin.ets`],
      { cwd: REPO, encoding: "utf8" },
    );
    transpileSource(beta8Src, "plugins/window/src/main/ets/WindowPluginBeta8.mjs");
    beta8WindowPluginMod = await importTemp("plugins/window/src/main/ets/WindowPluginBeta8.mjs");
  }

  const platform = await importTemp("mock_platform.mjs");
  activePlatformState = platform.platformState;
  const ability = await importTemp("native_ability/index.mjs");
  const titleBar = await importTemp("native_ability/src/main/ets/components/WindowTitleBar.mjs");
  const menuSlot = await importTemp("native_ability/src/main/ets/components/MenuBarSlot.mjs");
  const navSlot = await importTemp("native_ability/src/main/ets/components/NavigationSlot.mjs");
  const floatPage = await importTemp("native_ability/src/main/ets/components/FloatPage.mjs");
  const defaultXComp = await importTemp(
    "native_ability/src/main/ets/components/DefaultXComponent.mjs",
  );
  const processInit = await importTemp(
    "native_ability/src/main/ets/ability/ProcessInitializer.mjs",
  );
  const nativeModLoader = await importTemp(
    "native_ability/src/main/ets/runtime/NativeModuleLoader.mjs",
  );
  const windowPluginMod = await importTemp("plugins/window/src/main/ets/WindowPlugin.mjs");
  const navBarMod = await importTemp("plugins/navigation/src/main/ets/NavigationBarComponent.mjs");
  const navStateMod = await importTemp("plugins/navigation/src/main/ets/NavigationState.mjs");
  const menuMod = await importTemp("plugins/menu/src/main/ets/menu.mjs");

  return {
    platform,
    ability,
    titleBar,
    menuSlot,
    navSlot,
    floatPage,
    defaultXComp,
    processInit,
    nativeModLoader,
    windowPluginMod,
    beta8WindowPluginMod,
    navBarMod,
    navStateMod,
    menuMod,
  };
}

// ---------------------------------------------------------------------------
// 2. Clean test doubles (all counters live ONLY here — never in production).
// ---------------------------------------------------------------------------

let activePlatformState = null;

function createMockWindow(options = {}) {
  const nativeId = options.nativeId ?? 101;
  const name = options.name ?? `win_${nativeId}`;
  const isSubWindow = options.isSubWindow ?? false;
  const state = {
    nativeId,
    name,
    isSubWindow,
    contentLoaded: options.contentLoaded ?? !isSubWindow,
    decorEnabled: options.decorEnabled ?? true,
    maximizeSupported: options.maximizeSupported ?? !isSubWindow,
    loadedRoute: null,
    displayId: options.displayId ?? 0,
    density: options.density ?? 2,
    windowRect: { left: 0, top: 0, width: 800, height: 600, ...(options.windowRect ?? {}) },
    drawableRect: { left: 0, top: 0, width: 800, height: 600, ...(options.drawableRect ?? {}) },
    globalRect: options.globalRect ?? null,
    status: options.status ?? 4, // FLOATING
    focused: true,
    destroyed: false,
    throwOnProperties: options.throwOnProperties ?? false,
    propertiesSequence: options.propertiesSequence ? options.propertiesSequence.slice() : null,
    throwOnSetDecorVisible: options.throwOnSetDecorVisible ?? false,
    throwOnSetLimits: options.throwOnSetLimits ?? false,
    throwOnOnChannels: new Set(options.throwOnOnChannels ?? []),
    decorVisible: options.decorVisible ?? true,
    avoidAreas: new Map(),
    frameNodesById: new Map(),
    pendingAlertDialogs: [],
    pendingCustomDialogs: [],
    openCustomDialogHook: options.openCustomDialogHook ?? null,
    closeCustomDialogHook: options.closeCustomDialogHook ?? null,
    systemLimits: {
      minWidth: options.systemMinWidth ?? 100,
      minHeight: options.systemMinHeight ?? 100,
      maxWidth: options.systemMaxWidth ?? 8192,
      maxHeight: options.systemMaxHeight ?? 8192,
    },
    activeLimits: {
      minWidth: options.systemMinWidth ?? 100,
      minHeight: options.systemMinHeight ?? 100,
      maxWidth: options.systemMaxWidth ?? 8192,
      maxHeight: options.systemMaxHeight ?? 8192,
    },
  };

  const counters = {
    getWindowProperties: 0,
    getGlobalRect: 0,
    resize: [],
    moveTo: [],
    moveWindowTo: [],
    moveWindowToGlobal: [],
    setWindowLimits: [],
    setWindowDecorVisible: [],
    setWindowTitleButtonVisible: [],
    setTitleAndDockHoverShown: [],
    setWindowTitle: [],
    setWindowTopmost: [],
    setWindowBackgroundColor: [],
    setWindowContainerColor: [],
    setResizeByDragEnabled: [],
    enableDrag: [],
    loadContentByName: [],
    maximize: [],
    recover: 0,
    minimize: 0,
    restore: 0,
    showWindow: [],
    destroyWindow: 0,
    onCalls: [],
    offCalls: [],
  };

  const listeners = new Map();

  const uiContext = {
    getWindowName: () => state.name,
    vp2px: (vp) => vp * state.density,
    px2vp: (px) => px / state.density,
    getFrameNodeById: (id) => state.frameNodesById.get(id) ?? null,
    getHostContext: () => ({
      resourceManager: { getColorSync: () => 0xffffffff },
    }),
    getCursorController: () => ({
      setCursor() {},
      restoreDefault() {},
    }),
    showAlertDialog(opts) {
      state.pendingAlertDialogs.push(opts);
    },
    showActionSheet(opts) {
      state.pendingAlertDialogs.push(opts);
    },
    getPromptAction: () => ({
      async openCustomDialog(content, opts) {
        if (state.openCustomDialogHook) {
          await state.openCustomDialogHook(content, opts);
        }
        state.pendingCustomDialogs.push({ content, opts, closed: false });
      },
      async closeCustomDialog(content) {
        if (state.closeCustomDialogHook) {
          await state.closeCustomDialogHook(content);
        }
        const entry = state.pendingCustomDialogs.find((e) => e.content === content);
        if (entry) {
          entry.closed = true;
          entry.opts?.onDidDisappear?.();
        }
      },
    }),
  };

  const win = {
    __state: state,
    __counters: counters,
    __listeners: listeners,
    __uiContext: uiContext,
    __setTitleBarNode(windowId, heightPx, uniqueId = 500) {
      const nodeId = `__ohos_ability_title_bar_${windowId}__`;
      if (heightPx === null) {
        state.frameNodesById.delete(nodeId);
        return;
      }
      state.frameNodesById.set(nodeId, {
        getUniqueId: () => uniqueId,
        getMeasuredSize: () => ({ width: state.windowRect.width, height: heightPx }),
      });
    },
    __emit(event, payload) {
      const set = listeners.get(event);
      if (!set) return;
      for (const fn of Array.from(set)) {
        fn(payload);
      }
    },
    __savedListeners(event) {
      return Array.from(listeners.get(event) ?? []);
    },
    getWindowProperties() {
      counters.getWindowProperties += 1;
      if (state.throwOnProperties) {
        throw new Error("window properties not ready");
      }
      if (state.propertiesSequence && state.propertiesSequence.length > 0) {
        const next = state.propertiesSequence.shift();
        return {
          id: state.nativeId,
          displayId: state.displayId,
          windowRect: { ...next.windowRect },
          drawableRect: { ...next.drawableRect },
        };
      }
      return {
        id: state.nativeId,
        displayId: state.displayId,
        windowRect: { ...state.windowRect },
        drawableRect: { ...state.drawableRect },
      };
    },
    getUIContext() {
      return uiContext;
    },
    getWindowStatus() {
      return state.status;
    },
    isFocused() {
      return state.focused;
    },
    getWindowAvoidArea(areaType) {
      return (
        state.avoidAreas.get(areaType) ?? {
          visible: false,
          leftRect: { left: 0, top: 0, width: 0, height: 0 },
          topRect: { left: 0, top: 0, width: 0, height: 0 },
          rightRect: { left: 0, top: 0, width: 0, height: 0 },
          bottomRect: { left: 0, top: 0, width: 0, height: 0 },
        }
      );
    },
    on(event, fn) {
      if (state.throwOnOnChannels.has(event)) {
        throw new Error(`mock .on(${event}) failed`);
      }
      counters.onCalls.push({ event, fn });
      if (!listeners.has(event)) listeners.set(event, new Set());
      listeners.get(event).add(fn);
    },
    off(event, fn) {
      counters.offCalls.push({ event, fn });
      listeners.get(event)?.delete(fn);
    },
    async loadContentByName(route, storage) {
      counters.loadContentByName.push(route);
      state.loadedRoute = route;
      state.loadedStorage = storage;
      state.contentLoaded = true;
    },
    async loadContent(path, storage) {
      state.loadedRoute = path;
      state.loadedStorage = storage;
      state.contentLoaded = true;
    },
    async resize(width, height) {
      counters.resize.push({ width, height });
      const dw = state.windowRect.width - state.drawableRect.width;
      const dh = state.windowRect.height - state.drawableRect.height;
      state.windowRect = { ...state.windowRect, width, height };
      state.drawableRect = {
        ...state.drawableRect,
        width: Math.max(0, width - dw),
        height: Math.max(0, height - dh),
      };
    },
    async moveTo(x, y) {
      counters.moveTo.push({ x, y });
      state.windowRect = { ...state.windowRect, left: x, top: y };
    },
    async moveWindowTo(x, y) {
      counters.moveWindowTo.push({ x, y });
      state.windowRect = { ...state.windowRect, left: x, top: y };
    },
    async moveWindowToGlobal(x, y, opts) {
      counters.moveWindowToGlobal.push({ x, y, displayId: opts?.displayId });
      state.windowRect = { ...state.windowRect, left: x, top: y };
      if (opts?.displayId !== undefined) state.displayId = opts.displayId;
    },
    async setWindowLimits(limits) {
      counters.setWindowLimits.push({ ...limits });
      if (state.throwOnSetLimits) {
        throw new Error("platform rejected setWindowLimits");
      }
      const sys = state.systemLimits;
      const clamp = (v, prev) =>
        v === undefined || v === 0 ? prev : Math.max(sys.minWidth, Math.min(sys.maxWidth, v));
      const clampH = (v, prev) =>
        v === undefined || v === 0 ? prev : Math.max(sys.minHeight, Math.min(sys.maxHeight, v));
      state.activeLimits = {
        minWidth: clamp(limits.minWidth, state.activeLimits.minWidth),
        minHeight: clampH(limits.minHeight, state.activeLimits.minHeight),
        maxWidth: clamp(limits.maxWidth, state.activeLimits.maxWidth),
        maxHeight: clampH(limits.maxHeight, state.activeLimits.maxHeight),
      };
      return { ...state.activeLimits };
    },
    setWindowDecorVisible(visible) {
      counters.setWindowDecorVisible.push(visible);
      if (!state.contentLoaded) {
        const err = new Error("WM_ERROR_STATE_ABNORMALLY: UIContent not loaded");
        err.code = 1300002;
        throw err;
      }
      if (state.isSubWindow && visible && !state.decorEnabled) {
        const err = new Error("WM_ERROR_INVALID_WINDOW: container-modal decorEnabled is false");
        err.code = 1300002;
        throw err;
      }
      if (state.throwOnSetDecorVisible) {
        if (state.throwOnSetDecorVisible instanceof Error) {
          throw state.throwOnSetDecorVisible;
        }
        const err = new Error("setWindowDecorVisible failed (801)");
        err.code = 801;
        throw err;
      }
      state.decorVisible = visible;
    },
    setWindowTitleButtonVisible(a, b, c) {
      counters.setWindowTitleButtonVisible.push([a, b, c]);
    },
    async setWindowTitle(title) {
      counters.setWindowTitle.push(title);
      if (state.isSubWindow && !state.decorEnabled) {
        const err = new Error("WM_ERROR_INVALID_WINDOW: setWindowTitle requires decorEnabled");
        err.code = 1300002;
        throw err;
      }
    },
    async setWindowTopmost(topmost) {
      counters.setWindowTopmost.push(topmost);
    },
    setWindowBackgroundColor(color) {
      counters.setWindowBackgroundColor.push(color);
    },
    setWindowContainerColor(active, inactive) {
      counters.setWindowContainerColor.push({ active, inactive });
    },
    async setResizeByDragEnabled(enable) {
      counters.setResizeByDragEnabled.push(enable);
    },
    async enableDrag(enable) {
      counters.enableDrag.push(enable);
    },
    async setTitleAndDockHoverShown(titleHover, dockHover) {
      counters.setTitleAndDockHoverShown.push({ titleHover, dockHover });
      if (state.isSubWindow) {
        const err = new Error("WM_ERROR_INVALID_CALLING: main window only");
        err.code = 1300004;
        throw err;
      }
    },
    async setWindowLayoutFullScreen() {},
    async setWindowSystemBarEnable() {},
    async maximize(presentation) {
      counters.maximize.push(presentation);
      if (
        state.isSubWindow &&
        (activePlatformState?.sdkApiVersion ?? 26) >= 19 &&
        !state.maximizeSupported
      ) {
        const err = new Error(
          "WM_ERROR_INVALID_CALLING: Only support main or sub Window with maximizeSupported",
        );
        err.code = 1300004;
        throw err;
      }
      state.status = 2; // MAXIMIZE
    },
    async recover() {
      counters.recover += 1;
      state.status = 4; // FLOATING
    },
    async minimize() {
      counters.minimize += 1;
      state.status = 3; // MINIMIZE
    },
    async restore() {
      counters.restore += 1;
      if (state.isSubWindow) {
        const err = new Error("WM_ERROR_INVALID_CALLING: restore is main window only");
        err.code = 1300004;
        throw err;
      }
      state.status = 4; // FLOATING
    },
    async showWindow(opts) {
      counters.showWindow.push(opts ?? null);
      if (state.status === 3) {
        state.status = 4; // FLOATING
      }
    },
    async destroyWindow() {
      counters.destroyWindow += 1;
      state.destroyed = true;
    },
    async setWindowTouchable() {},
    async setFocusable() {},
    async setWindowKeepScreenOn() {},
    async setWindowPrivacyMode() {},
    async startMoving() {},
  };

  if (options.globalRect !== undefined || options.withGlobalRectMethod) {
    win.getGlobalRect = () => {
      counters.getGlobalRect += 1;
      if (options.throwOnGlobalRect) {
        throw options.throwOnGlobalRect;
      }
      return { ...(state.globalRect ?? state.windowRect) };
    };
  }

  return win;
}

function createMockWindowStage(mainWindow, createSubWindowFn) {
  const stageListeners = new Map();
  const counters = {
    createSubWindow: [],
    createSubWindowWithOptions: [],
  };
  let nextCreatedId = 300;
  return {
    __listeners: stageListeners,
    __counters: counters,
    getMainWindowSync() {
      return mainWindow;
    },
    async getMainWindow() {
      return mainWindow;
    },
    async loadContentByName(_route) {},
    on(event, fn) {
      if (!stageListeners.has(event)) stageListeners.set(event, new Set());
      stageListeners.get(event).add(fn);
    },
    off(event, fn) {
      stageListeners.get(event)?.delete(fn);
    },
    async createSubWindow(name) {
      counters.createSubWindow.push(name);
      const win = createSubWindowFn
        ? await createSubWindowFn(name)
        : createMockWindow({
            nativeId: ++nextCreatedId,
            name,
            isSubWindow: true,
            contentLoaded: false,
            decorEnabled: false,
            maximizeSupported: false,
          });
      win.__state.isSubWindow = true;
      win.__state.contentLoaded = false;
      win.__state.decorEnabled = false;
      win.__state.maximizeSupported = false;
      return win;
    },
    async createSubWindowWithOptions(name, opts) {
      counters.createSubWindowWithOptions.push({ name, opts });
      const win = createSubWindowFn
        ? await createSubWindowFn(name, opts)
        : createMockWindow({
            nativeId: ++nextCreatedId,
            name,
            isSubWindow: true,
            contentLoaded: false,
            decorEnabled: opts?.decorEnabled === true,
            maximizeSupported: opts?.maximizeSupported === true,
          });
      win.__state.isSubWindow = true;
      win.__state.contentLoaded = false;
      win.__state.decorEnabled = opts?.decorEnabled === true;
      win.__state.maximizeSupported = opts?.maximizeSupported === true;
      return win;
    },
  };
}

function createMockNativeModule(moduleName, plugins = []) {
  const events = {
    rectChanges: [],
    sizeChanges: [],
    avoidAreaChanges: [],
    keyboardHeights: [],
    focusChanges: [],
    statusChanges: [],
    floatRegistered: [],
    subWindowClosed: [],
    closeRequested: [],
    bridgeLifecycles: [],
    renders: [],
    disposedRenders: [],
    responseRegions: [],
    abilityCreated: 0,
    abilityDestroyed: 0,
    stageCreated: 0,
    stageDestroyed: 0,
  };
  let capturedBindings = null;
  let capturedLifecycle = null;

  const mod = {
    __events: events,
    __getBindings: () => capturedBindings,
    __getLifecycle: () => capturedLifecycle,
    init(bindings, _bridgeOwner) {
      capturedBindings = bindings;
      capturedLifecycle = {
        isDesktop: true,
        bridgePlugins: plugins,
        environmentCallback: {
          onConfigurationUpdated() {},
          onMemoryLevel() {},
          onDisplayLayoutChange() {},
        },
        windowStageEventCallback: {
          onWindowStageCreate() {
            events.stageCreated += 1;
            return false;
          },
          onWindowStageDestroy() {
            events.stageDestroyed += 1;
          },
          onAbilityCreate() {
            events.abilityCreated += 1;
          },
          onAbilityCreateWithWant() {},
          onAbilityDestroy() {
            events.abilityDestroyed += 1;
          },
          onAbilitySaveState() {
            return "";
          },
          onWindowStageEvent() {},
          onWindowSizeChange(arg) {
            events.sizeChanges.push(arg);
          },
          onWindowRectChange(arg) {
            events.rectChanges.push(arg);
          },
          onWindowFocusChange(arg) {
            events.focusChanges.push(arg);
          },
          onAvoidAreaChange(arg) {
            events.avoidAreaChanges.push(arg);
          },
          onFloatWindowRegistered(windowId, registered, nativeWindowId) {
            events.floatRegistered.push({ windowId, registered, nativeWindowId });
            return false;
          },
          onSubWindowClosed(windowId) {
            events.subWindowClosed.push(windowId);
          },
          onWindowCloseRequested(windowId) {
            events.closeRequested.push(windowId);
          },
          onWindowStatusChange(windowId, status) {
            events.statusChanges.push({ windowId, status });
          },
          onNewWant() {},
        },
        keyboardEventCallback: {
          onKeyboardHeightChange(h) {
            events.keyboardHeights.push(h);
          },
        },
      };
      return capturedLifecycle;
    },
    disposeBridge() {},
    render(_slot, renderOwner, nativeWindowId) {
      events.renders.push({ renderOwner, nativeWindowId });
    },
    renderWindow(_slot, renderOwner, windowId, nativeWindowId) {
      events.renders.push({ renderOwner, windowId, nativeWindowId });
    },
    disposeRender(renderOwner) {
      events.disposedRenders.push(renderOwner);
    },
    disposeAllRenders() {},
    setSurfaceResponseRegions(windowId, width, height, regions) {
      events.responseRegions.push({ windowId, width, height, regions });
    },
    onBridgeLifecycle(kind) {
      events.bridgeLifecycles.push(kind);
    },
    onBridgeSyncEvent(_pluginId, event, _reqType, _respType, _val) {
      if (event === "close-requested") {
        return { preventClose: false };
      }
      if (event === "move-requested") {
        return { startMoving: false };
      }
      return { accepted: true };
    },
  };
  return mod;
}

function resetFreshEnv(rt) {
  rt.platform.resetPlatformState();
  globalThis.AppStorage.clear();
  rt.ability.setMenuBarPort(null);
  rt.ability.setMenuBarSlotBuilder(null);
  // Reset WindowManager singleton cleanly for test isolation.
  rt.ability.WindowManager.instance = null;
  rt.ability.WindowManager.init(rt.platform.createMockAbilityContext());
  // Reset ProcessInitializer static state so tests don't leak between runs.
  rt.processInit.ProcessInitializer.initialized = false;
  rt.processInit.ProcessInitializer.nativeModules = [];
  rt.processInit.ProcessInitializer.loadedModuleNames = [];
  rt.processInit.ProcessInitializer.lifecycleByModule.clear();
  rt.processInit.ProcessInitializer.stageByModule.clear();
  rt.processInit.ProcessInitializer.contextByModule.clear();
  rt.processInit.ProcessInitializer.independentAbilityByModule.clear();
  rt.nativeModLoader.NativeModuleLoader.modules = {};
}

const WINDOW_PLUGIN_DECL = {
  id: "ohos.window",
  execution: "async",
  requires: ["ui-context"],
};

function registerMainStage(rt, stage, windowId = 0) {
  const wm = rt.ability.WindowManager.getInstance();
  wm.registerUIAbilityStage(windowId, stage, rt.platform.createMockAbilityContext(), false);
  return wm;
}

async function mountAbilityFixture(
  rt,
  {
    moduleName,
    win,
    registerStage = false,
    autoAppear = true,
    beforeAppear,
    independentWindowAbility,
  },
) {
  const stage = createMockWindowStage(win);
  rt.platform.platformState.windowsByName.set(win.__state.name, win);
  if (registerStage) registerMainStage(rt, stage);
  const mod = createMockNativeModule(moduleName, [WINDOW_PLUGIN_DECL]);
  rt.platform.platformState.loadedModules.set(`lib${moduleName}.so`, mod);

  const ability = new rt.ability.NativeAbility();
  ability.moduleName = moduleName;
  ability.loadMode = "sync";
  ability.defaultPage = false;
  if (independentWindowAbility !== undefined) {
    ability.independentWindowAbility = independentWindowAbility;
  }
  ability.bridgePlugins = [new rt.ability.LazyPlugin(() => new rt.windowPluginMod.WindowPlugin())];
  ability.onCreate({ abilityName: "EntryAbility", uri: "" }, { launchReason: 0 });
  ability.onWindowStageCreate(stage);
  await ability.enqueueLifecycleOperation(`drain-${moduleName}`, async () => {});

  const sessionId = globalThis.AppStorage.get("bridgeSessionId");
  const xcomp = new rt.defaultXComp.DefaultXComponent();
  xcomp.moduleName = moduleName;
  xcomp.windowId = 0;
  xcomp.loadMode = "sync";
  xcomp.bridgeSessionId = sessionId;
  xcomp.getUIContext = () => win.__uiContext;
  if (beforeAppear) beforeAppear();
  if (autoAppear) await xcomp.aboutToAppear();
  return { ability, xcomp, mod, stage, sessionId };
}

async function setupFloatFixture(rt, opts) {
  const {
    name,
    windowId = 5,
    nativeId = 205,
    width = 600,
    height = 524,
    titleBarPx = 74,
    density = 2,
    decorations = true,
    hostOnFloat = false,
    x,
    y,
    mainOpts = {},
    windowRect,
    drawableRect,
  } = opts;
  const mainWin = createMockWindow({ nativeId: 101, name: `${name}_main`, ...mainOpts });
  const floatWin = createMockWindow({
    nativeId,
    name: `${name}_float`,
    density,
    windowRect: windowRect ?? { left: 0, top: 0, width, height },
    drawableRect: drawableRect ?? { left: 0, top: 0, width, height },
  });
  if (titleBarPx !== null) floatWin.__setTitleBarNode(windowId, titleBarPx);
  const stage = createMockWindowStage(mainWin, async () => floatWin);
  const wm = registerMainStage(rt, stage);
  await wm.createSubWindow({ name: `${name}_float`, windowId, x, y, width, height, decorations });
  const host = await createHostFixture(rt, {
    moduleName: `${name}_mod`,
    win: hostOnFloat ? floatWin : mainWin,
    stage,
  });
  return { mainWin, floatWin, stage, wm, host };
}

async function createHostFixture(rt, { moduleName, win, stage, pluginCtor }) {
  const { BridgeHostRegistry, LazyPlugin, BridgeEmptyLifecyclePayload } = rt.ability;
  const ctx = rt.platform.createMockAbilityContext();
  const mod = createMockNativeModule(moduleName, [WINDOW_PLUGIN_DECL]);
  rt.platform.platformState.windowsByName.set(win.__state.name, win);
  const PluginClass = pluginCtor ?? rt.windowPluginMod.WindowPlugin;
  const sessionId = BridgeHostRegistry.prepare([moduleName], ctx, [
    new LazyPlugin(() => new PluginClass()),
  ]);
  const lifecycle = mod.init({}, `${sessionId}:${moduleName}`);
  BridgeHostRegistry.configurePlugins(sessionId, moduleName, lifecycle.bridgePlugins);
  BridgeHostRegistry.attachApplicationLifecycle(sessionId, moduleName, lifecycle);
  BridgeHostRegistry.attachEventSink(
    sessionId,
    moduleName,
    (...args) => mod.onBridgeSyncEvent(...args),
    (...args) => mod.onBridgeLifecycle(...args),
  );
  await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
    kind: "ability-create",
    payload: new BridgeEmptyLifecyclePayload(),
  });
  await BridgeHostRegistry.setWindowStage(sessionId, moduleName, stage);
  await BridgeHostRegistry.emitLifecycle(sessionId, moduleName, {
    kind: "window-stage-create",
    payload: new BridgeEmptyLifecyclePayload(),
  });
  const root = new rt.platform.FrameNode(win.__uiContext);
  const underlay = new rt.platform.FrameNode(win.__uiContext);
  const owner = `${sessionId}:${moduleName}:1`;
  await BridgeHostRegistry.attachComponent(
    sessionId,
    moduleName,
    owner,
    win.__uiContext,
    root,
    underlay,
  );

  const invoke = (action, reqType, respType, value) =>
    BridgeHostRegistry.invokeAsync(
      sessionId,
      moduleName,
      "ohos.window",
      action,
      reqType,
      respType,
      value,
      5000,
    );

  return {
    sessionId,
    moduleName,
    mod,
    owner,
    root,
    invoke,
    clientRects: (windowId) =>
      invoke("get-client-rects", "ohos.window.WindowIdRequest", "ohos.window.ClientRectsResponse", {
        windowId,
      }),
    windowRects: (windowId) =>
      invoke("get-window-rects", "ohos.window.WindowIdRequest", "ohos.window.RectsResponse", {
        windowId,
      }),
    displayGeometry: (windowId) =>
      invoke(
        "get-geometry-on-display",
        "ohos.window.WindowIdRequest",
        "ohos.window.DisplayGeometry",
        { windowId },
      ),
    realWindowId: (windowId) =>
      invoke(
        "get-real-window-id",
        "ohos.window.WindowIdRequest",
        "ohos.window.RealWindowIdResponse",
        { windowId },
      ),
    resizeInner: (windowId, width, height) =>
      invoke("resize-inner", "ohos.window.ResizeRequest", "ohos.window.Acknowledgement", {
        windowId,
        width,
        height,
      }),
    setClientLimits: (windowId, minWidth, minHeight, maxWidth = 0, maxHeight = 0) =>
      invoke("set-client-limits", "ohos.window.LimitsRequest", "ohos.window.Acknowledgement", {
        windowId,
        minWidth,
        minHeight,
        maxWidth,
        maxHeight,
      }),
    setLimits: (windowId, minWidth, minHeight, maxWidth = 0, maxHeight = 0) =>
      invoke("set-limits", "ohos.window.LimitsRequest", "ohos.window.Acknowledgement", {
        windowId,
        minWidth,
        minHeight,
        maxWidth,
        maxHeight,
      }),
    setDecorations: (windowId, decorations) =>
      invoke("set-decorations", "ohos.window.DecorationsRequest", "ohos.window.Acknowledgement", {
        windowId,
        decorations,
      }),
    setFullscreen: (windowId, on) =>
      invoke("set-fullscreen", "ohos.window.FullscreenRequest", "ohos.window.Acknowledgement", {
        windowId,
        on,
      }),
    setBoundsOnDisplay: (windowId, displayId, x, y, width, height) =>
      invoke(
        "set-bounds-on-display",
        "ohos.window.DisplayBoundsRequest",
        "ohos.window.Acknowledgement",
        {
          windowId,
          displayId,
          x,
          y,
          width,
          height,
        },
      ),
    windowCmd: (action, windowId) =>
      invoke(action, "ohos.window.WindowIdRequest", "ohos.window.Acknowledgement", { windowId }),
    windowState: (action, windowId) =>
      invoke(action, "ohos.window.WindowIdRequest", "ohos.window.StateResponse", { windowId }),
    createRawWindow: (name, opts = {}) =>
      invoke("create-os-window", "ohos.window.CreateRequest", "ohos.window.CreateResponse", {
        name,
        width: 400,
        height: 300,
        x: 0,
        y: 0,
        decorations: false,
        transparent: false,
        backgroundColor: null,
        ...opts,
      }),
    dispose: () => BridgeHostRegistry.dispose(sessionId),
  };
}

// ---------------------------------------------------------------------------
// 3. Static Architecture Guardrails & Historical beta.8 Compatibility
// ---------------------------------------------------------------------------

if (STRICT_PR148_DIFF) {
  test("PR #148 strict diff gate: 0 diff on crates/ability, DisplayGeometry.ets, and untouched peripheral files", () => {
    const untouched = [
      "crates/ability",
      "plugins/window/src/main/ets/DisplayGeometry.ets",
      "plugins/window/src/main/ets/CustomCursor.ets",
      "plugins/window/src/main/ets/WindowIcon.ets",
      "native_ability/src/main/ets/components/MainPage.ets",
      "native_ability/src/main/ets/helper/bridge_plugin_utils.ets",
      "native_ability/src/main/ets/helper/cursor_feed.ets",
      "native_ability/src/main/ets/helper/key_synthesis.ets",
      "native_ability/src/main/ets/helper/loadable.ets",
      "native_ability/src/main/ets/runtime/CancellableTaskScope.ets",
      "native_ability/src/main/ets/runtime/NativeModuleLoader.ets",
      "native_ability/src/main/ets/window/WindowAttachmentRegistry.ets",
      "plugins/menu/src/main/ets/MenuBarComponent.ets",
      "plugins/menu/src/main/ets/MenuWindowRegistry.ets",
      "plugins/menu/src/main/ets/MenuPlugin.ets",
      "plugins/navigation/src/main/ets/NavigationPlugin.ets",
    ];
    const diffOut = execFileSync("git", ["diff", "--stat", BASE_COMMIT, "--", ...untouched], {
      cwd: REPO,
      encoding: "utf8",
    }).trim();
    assert.equal(diffOut, "", `Expected 0 diff on untouched paths, got:\n${diffOut}`);
  });
}

test("Static guardrails: architectural invariants (plus PR-148 strict checks when OHOS_PR148_STRICT_DIFF=1)", () => {
  assert.equal(
    fs.existsSync(path.join(REPO, "native_ability/src/main/ets/window/RectThrottle.ets")),
    false,
    "RectThrottle.ets must be deleted",
  );

  // crates/ability must not carry CSD geometry caches or WindowSizeSpace.
  const permanentRustBanned = ["WindowGeometryCache", "WindowSizeSpace", "ManagedWindowChrome"];
  const strictRustBanned = STRICT_PR148_DIFF
    ? ["get_window_geometry_sync", "bind_real_window_id"]
    : [];
  const walkRust = (dir) => {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) {
        walkRust(full);
      } else if (entry.name.endsWith(".rs")) {
        const content = fs.readFileSync(full, "utf8");
        for (const sym of [...permanentRustBanned, ...strictRustBanned]) {
          assert.equal(
            content.includes(sym),
            false,
            `Banned Rust CSD-cache symbol '${sym}' found in ${path.relative(REPO, full)}`,
          );
        }
      }
    }
  };
  walkRust(path.join(REPO, "crates/ability/src"));

  // No windowKeyCache in MenuBarSlot.ets or NavigationSlot.ets.
  for (const rel of [
    "native_ability/src/main/ets/components/MenuBarSlot.ets",
    "native_ability/src/main/ets/components/NavigationSlot.ets",
  ]) {
    const content = fs.readFileSync(path.join(REPO, rel), "utf8");
    assert.equal(content.includes("windowKeyCache"), false, `windowKeyCache found in ${rel}`);
  }

  // NavigationBarComponent.ets onAreaChange blocks (and recomputeBottomInset) must not call getWindowProperties().
  const navBarSrc = fs.readFileSync(
    path.join(REPO, "plugins/navigation/src/main/ets/NavigationBarComponent.ets"),
    "utf8",
  );
  let searchPos = 0;
  let areaBlockCount = 0;
  while (true) {
    const idx = navBarSrc.indexOf(".onAreaChange(", searchPos);
    if (idx < 0) break;
    const openParen = idx + ".onAreaChange".length;
    const closeParen = findMatchingDelimiter(navBarSrc, openParen, "(", ")");
    assert.ok(closeParen > openParen);
    assert.equal(
      navBarSrc.slice(openParen, closeParen + 1).includes("getWindowProperties"),
      false,
      "NavigationBarComponent.ets onAreaChange block must not call getWindowProperties()",
    );
    areaBlockCount += 1;
    searchPos = closeParen + 1;
  }
  assert.ok(areaBlockCount >= 1);

  // No forbidden JSON bridge calls in window plugin or bridge/window core files.
  const jsonBridgePattern =
    /BridgeJson|call_json|bridgeJson|requireBridgeJson|JSON\.stringify|JSON\.parse/;
  for (const rel of [
    "crates/plugin-window/src/lib.rs",
    "plugins/window/src/main/ets/WindowPlugin.ets",
    "plugins/window/src/main/ets/RawWindowPage.ets",
    "plugins/window/src/main/ets/PromptChoices.ets",
    "native_ability/src/main/ets/window/WindowManager.ets",
    "native_ability/src/main/ets/bridge/BridgeHost.ets",
  ]) {
    const content = fs.readFileSync(path.join(REPO, rel), "utf8");
    assert.equal(jsonBridgePattern.test(content), false, `Forbidden JSON bridge usage in ${rel}`);
  }

  // PR-148-specific source-shape checks are gated behind OHOS_PR148_STRICT_DIFF=1 so unrelated future PRs aren't blocked.
  if (STRICT_PR148_DIFF) {
    const recomputeStart = navBarSrc.indexOf("recomputeBottomInset()");
    const recomputeEnd = navBarSrc.indexOf("aboutToAppear()", recomputeStart);
    assert.ok(recomputeStart > 0 && recomputeEnd > recomputeStart);
    assert.equal(
      navBarSrc.slice(recomputeStart, recomputeEnd).includes("getWindowProperties"),
      false,
      "NavigationBottomTabBarComponent.recomputeBottomInset must not call getWindowProperties()",
    );

    const bannedSymbols = [
      "RectThrottle",
      "throttledRectDispatch",
      "pushSyntheticRectChange",
      "PostLayoutFrameCallback",
      "ManagedWindowChrome",
      "resampleComponentWindow",
      "reportCsdInsets",
      "wrapperIncarnations",
      "wrapperKnownNativeIds",
      "WRAPPER_CANONICAL_BRAND_KEY",
      "ProvisionalWindowReservation",
      "CloseBatchTicket",
      "CanonicalWindowEventHub",
      "snapshotBridgeValueInner",
      "BridgeIngressEpoch",
      "windowKeyCache",
      "SingleSampleWindowView",
    ];
    const checkedFiles = [
      "native_ability/src/main/ets/window/WindowManager.ets",
      "native_ability/src/main/ets/bridge/BridgeHost.ets",
      "native_ability/src/main/ets/ability/NativeAbility.ets",
      "native_ability/src/main/ets/components/DefaultXComponent.ets",
      "native_ability/src/main/ets/components/FloatPage.ets",
      "native_ability/src/main/ets/components/MenuBarSlot.ets",
      "native_ability/src/main/ets/components/NavigationSlot.ets",
      "native_ability/src/main/ets/components/WindowTitleBar.ets",
      "plugins/window/src/main/ets/WindowPlugin.ets",
      "plugins/navigation/src/main/ets/NavigationBarComponent.ets",
    ];
    for (const rel of checkedFiles) {
      const content = fs.readFileSync(path.join(REPO, rel), "utf8");
      for (const sym of bannedSymbols) {
        assert.equal(content.includes(sym), false, `Banned symbol '${sym}' found in ${rel}`);
      }
    }

    const floatPageSrc = fs.readFileSync(
      path.join(REPO, "native_ability/src/main/ets/components/FloatPage.ets"),
      "utf8",
    );
    assert.equal(floatPageSrc.includes("dpiScale"), false, "FloatPage.ets must not cache dpiScale");

    for (const rel of [
      "native_ability/src/main/ets/components/FloatPage.ets",
      "native_ability/src/main/ets/components/WindowTitleBar.ets",
    ]) {
      const content = fs.readFileSync(path.join(REPO, rel), "utf8");
      assert.equal(content.includes("onAreaChange"), false, `${rel} must not use onAreaChange`);
    }

    const xcompSrc = fs.readFileSync(
      path.join(REPO, "native_ability/src/main/ets/components/DefaultXComponent.ets"),
      "utf8",
    );
    const xcompAreaStart = xcompSrc.indexOf(".onAreaChange(");
    const xcompTouchStart = xcompSrc.indexOf(".onTouch(", xcompAreaStart);
    assert.ok(xcompAreaStart > 0 && xcompTouchStart > xcompAreaStart);
    assert.equal(
      xcompSrc.slice(xcompAreaStart, xcompTouchStart).includes("getWindowProperties"),
      false,
      "DefaultXComponent.onAreaChange must not call getWindowProperties()",
    );
  }
});

test("source-level beta.8 WindowPlugin compatibility: legacy actions work, new actions fail explicitly (§4.3, §6 row 8)", async (t) => {
  const rt = await loadRuntime();
  if (!rt.beta8WindowPluginMod) {
    t.skip("git history does not contain beta.8 commit f087650");
    return;
  }
  resetFreshEnv(rt);

  const mainWin = createMockWindow({
    nativeId: 101,
    name: "main_beta8",
    windowRect: { left: 0, top: 0, width: 800, height: 600 },
    drawableRect: { left: 0, top: 24, width: 800, height: 576 },
  });
  const stage = createMockWindowStage(mainWin);
  registerMainStage(rt, stage);

  const fixture = await createHostFixture(rt, {
    moduleName: "beta8_mod",
    win: mainWin,
    stage,
    pluginCtor: rt.beta8WindowPluginMod.WindowPlugin,
  });

  try {
    // Legacy actions continue working against current native_ability.
    const geom = await fixture.displayGeometry(0);
    assert.equal(geom.bounds.height, 600);
    assert.equal(geom.contentBounds.top, 24);
    assert.equal(geom.contentBounds.height, 576);

    const limitsAck = await fixture.setLimits(0, 300, 200, 1200, 900);
    assert.equal(limitsAck.accepted, true);

    const realId = await fixture.realWindowId(0);
    assert.equal(realId.windowId, 101);

    // New on-demand client-geometry actions MUST reject explicitly without drawable fallback.
    await assert.rejects(
      fixture.clientRects(0),
      /Unsupported ohos\.window action 'get-client-rects'/,
    );
    await assert.rejects(
      fixture.resizeInner(0, 600, 450),
      /Unsupported ohos\.window action 'resize-inner'/,
    );
    await assert.rejects(
      fixture.setClientLimits(0, 200, 150),
      /Unsupported ohos\.window action 'set-client-limits'/,
    );
  } finally {
    await fixture.dispose();
  }
});

// ---------------------------------------------------------------------------
// 4. pr-148-window-geometry-review.md §5 Defects (G1 – G7)
// ---------------------------------------------------------------------------

test("G1: first mount delivers initial 760px snapshot before ui-context-ready; unready props do not block", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  // Case 1: valid initial properties (800 outer, 40 SSD -> 760 drawable), zero later events.
  const mainWin = createMockWindow({
    nativeId: 101,
    name: "g1_main",
    windowRect: { left: 0, top: 0, width: 1000, height: 800 },
    drawableRect: { left: 0, top: 40, width: 1000, height: 760 },
  });
  const stage = createMockWindowStage(mainWin);
  const order = [];

  const { BridgeHostRegistry, LazyPlugin, BridgeEmptyLifecyclePayload } = rt.ability;
  const ctx = rt.platform.createMockAbilityContext();
  const mod = createMockNativeModule("g1_mod", [WINDOW_PLUGIN_DECL]);
  const origRect = mod.init;
  rt.platform.platformState.windowsByName.set(mainWin.__state.name, mainWin);
  const sessionId = BridgeHostRegistry.prepare(["g1_mod"], ctx, [
    new LazyPlugin(() => new rt.windowPluginMod.WindowPlugin()),
  ]);
  const lifecycle = origRect.call(mod, {}, `${sessionId}:g1_mod`);
  const origOnRect = lifecycle.windowStageEventCallback.onWindowRectChange;
  lifecycle.windowStageEventCallback.onWindowRectChange = (ev) => {
    order.push(`rect:${ev.drawable?.height}`);
    origOnRect(ev);
  };
  const origLifecycleSink = mod.onBridgeLifecycle;
  mod.onBridgeLifecycle = (kind) => {
    order.push(`lifecycle:${kind}`);
    origLifecycleSink(kind);
  };

  BridgeHostRegistry.configurePlugins(sessionId, "g1_mod", lifecycle.bridgePlugins);
  BridgeHostRegistry.attachApplicationLifecycle(sessionId, "g1_mod", lifecycle);
  BridgeHostRegistry.attachEventSink(
    sessionId,
    "g1_mod",
    mod.onBridgeSyncEvent,
    mod.onBridgeLifecycle,
  );
  await BridgeHostRegistry.activateAbility(sessionId, "g1_mod", {
    kind: "ability-create",
    payload: new BridgeEmptyLifecyclePayload(),
  });
  await BridgeHostRegistry.setWindowStage(sessionId, "g1_mod", stage);

  const root = new rt.platform.FrameNode(mainWin.__uiContext);
  await BridgeHostRegistry.attachComponent(
    sessionId,
    "g1_mod",
    "owner-1",
    mainWin.__uiContext,
    root,
  );

  assert.equal(mod.__events.rectChanges.length, 1, "must deliver initial snapshot once");
  assert.equal(mod.__events.rectChanges[0].windowId, 0);
  assert.equal(mod.__events.rectChanges[0].rect.height, 800);
  assert.equal(mod.__events.rectChanges[0].drawable.height, 760);
  assert.equal(mainWin.__counters.getWindowProperties, 1, "at most one initial property read");
  assert.deepEqual(
    order,
    ["rect:760", "lifecycle:ui-context-ready"],
    "initial rect snapshot must be delivered after binding commit and before ui-context-ready",
  );
  await BridgeHostRegistry.dispose(sessionId);

  // Case 2: unready properties during attach must NOT block ui-context-ready or schedule retries.
  const unreadyWin = createMockWindow({
    nativeId: 102,
    name: "g1_unready",
    throwOnProperties: true,
  });
  const unreadyStage = createMockWindowStage(unreadyWin);
  const f2 = await createHostFixture(rt, {
    moduleName: "g1_unready_mod",
    win: unreadyWin,
    stage: unreadyStage,
  });
  try {
    assert.equal(f2.mod.__events.rectChanges.length, 0);
    assert.ok(f2.mod.__events.bridgeLifecycles.includes("ui-context-ready"));
    assert.equal(unreadyWin.__counters.getWindowProperties, 1);
  } finally {
    await f2.dispose();
  }
});

test("G2: multi-window target ownership (main 101, component sub-window 202 with local 0, raw 303)", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({
    nativeId: 101,
    name: "main_101",
    windowRect: { left: 0, top: 0, width: 1200, height: 800 },
    drawableRect: { left: 0, top: 40, width: 1200, height: 760 },
  });
  const subWin = createMockWindow({
    nativeId: 202,
    name: "sub_202",
    windowRect: { left: 100, top: 100, width: 800, height: 600 },
    drawableRect: { left: 0, top: 24, width: 800, height: 576 },
  });
  const rawWin = createMockWindow({
    nativeId: 303,
    name: "raw_303",
    windowRect: { left: 200, top: 200, width: 500, height: 400 },
    drawableRect: { left: 0, top: 0, width: 500, height: 400 },
  });
  const stage = createMockWindowStage(mainWin, async () => rawWin);
  const wm = rt.ability.WindowManager.getInstance();
  wm.registerUIAbilityStage(0, stage, rt.platform.createMockAbilityContext(), false);

  const subHost = await createHostFixture(rt, {
    moduleName: "sub_mod_202",
    win: subWin,
    stage,
  });

  try {
    // 1. get-real-window-id(0) from sub-window 202 MUST return 202, never main 101.
    assert.equal((await subHost.realWindowId(0)).windowId, 202);
    assert.equal(mainWin.__counters.getWindowProperties, 0);

    // 2. set-decorations(0) hits 202, never 101.
    await subHost.setDecorations(0, false);
    assert.deepEqual(subWin.__counters.setWindowDecorVisible, [false]);
    assert.deepEqual(mainWin.__counters.setWindowDecorVisible, []);

    // 3. setWindowTitleButtonVisible success must NEVER mask setWindowDecorVisible failure (§4.1).
    subWin.__state.throwOnSetDecorVisible = true;
    await assert.rejects(subHost.setDecorations(0, true), /setWindowDecorVisible failed/);
    subWin.__state.throwOnSetDecorVisible = false;

    // 4. set-client-limits(0) on 202 (SSD=24) writes 124 to 202 only; legacy set-limits writes 100.
    await subHost.setClientLimits(0, 200, 100);
    assert.equal(mainWin.__counters.setWindowLimits.length, 0);
    assert.deepEqual(subWin.__counters.setWindowLimits.at(-1), {
      minWidth: 200,
      minHeight: 124,
      maxWidth: 0x7fffffff,
      maxHeight: 0x7fffffff,
    });

    const readsBeforeLegacy = subWin.__counters.getWindowProperties;
    await subHost.setLimits(0, 200, 100);
    assert.equal(
      subWin.__counters.getWindowProperties,
      readsBeforeLegacy,
      "legacy outer-frame set-limits must do 0 getWindowProperties() reads",
    );
    assert.deepEqual(subWin.__counters.setWindowLimits.at(-1), {
      minWidth: 200,
      minHeight: 100,
      maxWidth: 0x7fffffff,
      maxHeight: 0x7fffffff,
    });

    // 5. set-title(0) / set-topmost(0) hit 202, never 101.
    await subHost.invoke("set-title", "ohos.window.TitleRequest", "ohos.window.Acknowledgement", {
      windowId: 0,
      title: "SubTitle",
    });
    await subHost.invoke(
      "set-topmost",
      "ohos.window.TopmostRequest",
      "ohos.window.Acknowledgement",
      {
        windowId: 0,
        topmost: true,
      },
    );
    assert.deepEqual(subWin.__counters.setWindowTitle, ["SubTitle"]);
    assert.deepEqual(mainWin.__counters.setWindowTitle, []);
    assert.deepEqual(subWin.__counters.setWindowTopmost, [true]);
    assert.deepEqual(mainWin.__counters.setWindowTopmost, []);

    // 6. Plugin raw window 303: set-limits calls 303 once and propagates platform rejection.
    const created = await subHost.createRawWindow("raw_303", {
      width: 500,
      height: 400,
      x: 200,
      y: 200,
    });
    assert.equal(created.windowId, 303);

    await subHost.setLimits(303, 150, 120);
    assert.equal(rawWin.__counters.setWindowLimits.length, 1);
    assert.equal(mainWin.__counters.setWindowLimits.length, 0);

    rawWin.__state.throwOnSetLimits = true;
    await assert.rejects(subHost.setLimits(303, 180, 140), /platform rejected setWindowLimits/);
    assert.equal(rawWin.__counters.setWindowLimits.length, 2);
    rawWin.__state.throwOnSetLimits = false;

    // 7. Missing component context on windowId=0 fails explicitly (never falls back to main 101).
    await rt.ability.BridgeHostRegistry.detachComponent(
      subHost.sessionId,
      subHost.moduleName,
      subHost.owner,
    );
    await assert.rejects(
      rt.ability.BridgeHostRegistry.invokeAsync(
        subHost.sessionId,
        subHost.moduleName,
        "ohos.window",
        "get-real-window-id",
        "ohos.window.WindowIdRequest",
        "ohos.window.RealWindowIdResponse",
        { windowId: 0 },
        100,
      ),
      /timed out|no attached|lost its required context/i,
    );
  } finally {
    await subHost.dispose();
  }
});

function plainRect(rect) {
  return {
    left: rect.left,
    top: rect.top,
    width: rect.width,
    height: rect.height,
  };
}

test("G3: DisplayGeometry.contentBounds keeps published drawable semantics while get-client-rects deducts CSD", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const { host } = await setupFloatFixture(rt, { name: "g3", x: 0, y: 0 });
  try {
    const geom = await host.displayGeometry(5);
    assert.equal(geom.bounds.top, 0);
    assert.equal(geom.bounds.height, 524);
    assert.equal(
      geom.contentBounds.top,
      0,
      "DisplayGeometry.contentBounds must keep system drawable",
    );
    assert.equal(geom.contentBounds.height, 524);

    const clientRects = await host.clientRects(5);
    assert.deepEqual(plainRect(clientRects.windowRect), {
      left: 0,
      top: 0,
      width: 600,
      height: 524,
    });
    assert.deepEqual(plainRect(clientRects.clientRect), {
      left: 0,
      top: 74,
      width: 600,
      height: 450,
    });

    const rawRects = await host.windowRects(5);
    assert.deepEqual(plainRect(rawRects.drawableRect), {
      left: 0,
      top: 0,
      width: 600,
      height: 524,
    });
  } finally {
    await host.dispose();
  }
});

test("G4: outer-only creation has zero SSD/CSD creation compensation drift (hidden window & cross-DPI)", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({ nativeId: 101, name: "g4_main" });
  const indepWin = createMockWindow({
    nativeId: 210,
    name: "g4_indep",
    windowRect: { left: 0, top: 0, width: 600, height: 450 },
    drawableRect: { left: 0, top: 40, width: 600, height: 410 },
  });
  const indepStage = createMockWindowStage(indepWin);
  const mainStage = createMockWindowStage(mainWin);
  const wm = rt.ability.WindowManager.getInstance();
  wm.registerUIAbilityStage(0, mainStage, rt.platform.createMockAbilityContext(), false);
  wm.setIndependentWindowAbility("SecondaryWindowAbility");

  rt.platform.platformState.startAbilityHook = async (want) => {
    const wid = want.parameters["openharmony.ability.windowId"];
    await wm.attachAbilityWindow(wid, indepStage, rt.platform.createMockAbilityContext());
  };

  // Start deferred hidden independent window creation (show: false).
  const createPromise = wm.createSubWindow({
    name: "g4_indep",
    windowId: 10,
    nativeModuleName: "indep_mod",
    independent: true,
    show: false,
    width: 700,
    height: 500,
  });

  const host = await createHostFixture(rt, {
    moduleName: "g4_mod",
    win: mainWin,
    stage: mainStage,
  });
  try {
    // Overwrite outer bounds while hidden using set-bounds-on-display with outer height 450.
    await host.setBoundsOnDisplay(10, 1, 50, 60, 600, 450);

    // Show the hidden window -> launches ability and applies outer height 450 (NO +40 or +37-74 drift!).
    await host.windowCmd("show", 10);
    await createPromise;

    assert.equal(rt.platform.platformState.startAbilityCalls.length, 1);
    assert.equal(rt.platform.platformState.startAbilityCalls[0].options.windowHeight, 450);
    assert.equal(rt.platform.platformState.startAbilityCalls[0].options.displayId, 1);
    assert.deepEqual(indepWin.__counters.resize, [{ width: 600, height: 450 }]);
    assert.equal(indepWin.__state.windowRect.height, 450);
  } finally {
    await host.dispose();
  }
});

test("G5: destroying and reusing window ID never leaks previous Float 74px CSD into SSD replacement", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const { host } = await setupFloatFixture(rt, { name: "g5" });
  try {
    const before = await host.clientRects(5);
    assert.equal(before.clientRect.top, 74);
    assert.equal(before.clientRect.height, 450);

    // Destroy Float window 5, then register an independent SSD UIAbility window reusing ID 5.
    await host.windowCmd("destroy-window", 5);
    const ssdWin = createMockWindow({
      nativeId: 206,
      name: "g5_ssd",
      windowRect: { left: 0, top: 0, width: 600, height: 524 },
      drawableRect: { left: 0, top: 24, width: 600, height: 500 },
    });
    registerMainStage(rt, createMockWindowStage(ssdWin), 5);

    const after = await host.clientRects(5);
    assert.equal(after.clientRect.top, 24, "must NOT inherit 74px CSD from retired Float 5");
    assert.equal(after.clientRect.height, 500);
  } finally {
    await host.dispose();
  }
});

test("G6: get-geometry-on-display reads getWindowProperties() strictly ONCE (no mixed 524/724 snapshot)", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({
    nativeId: 101,
    name: "g6_main",
    propertiesSequence: [
      {
        windowRect: { left: 0, top: 0, width: 600, height: 524 },
        drawableRect: { left: 0, top: 0, width: 600, height: 524 },
      },
      {
        windowRect: { left: 0, top: 0, width: 600, height: 724 },
        drawableRect: { left: 0, top: 0, width: 600, height: 724 },
      },
    ],
  });
  const stage = createMockWindowStage(mainWin);
  registerMainStage(rt, stage);
  const host = await createHostFixture(rt, { moduleName: "g6_mod", win: mainWin, stage });
  try {
    // Re-arm sequence right before the command (attach consumed initial snapshot).
    mainWin.__state.propertiesSequence = [
      {
        windowRect: { left: 0, top: 0, width: 600, height: 524 },
        drawableRect: { left: 0, top: 0, width: 600, height: 524 },
      },
      {
        windowRect: { left: 0, top: 0, width: 600, height: 724 },
        drawableRect: { left: 0, top: 0, width: 600, height: 724 },
      },
    ];
    const readsBefore = mainWin.__counters.getWindowProperties;
    const geom = await host.displayGeometry(0);
    assert.equal(
      mainWin.__counters.getWindowProperties - readsBefore,
      1,
      "get-geometry-on-display must sample getWindowProperties() strictly once",
    );
    assert.equal(geom.bounds.height, 524);
    assert.equal(geom.contentBounds.height, 524);
  } finally {
    await host.dispose();
  }
});

test("G7: stale callbacks after removeWindow/detach have zero side effects; fixed-size decor toggle is live", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({
    nativeId: 101,
    name: "g7_main",
    windowRect: { left: 0, top: 0, width: 800, height: 800 },
    drawableRect: { left: 0, top: 40, width: 800, height: 760 },
  });
  const floatWin = createMockWindow({
    nativeId: 205,
    name: "g7_float",
    windowRect: { left: 0, top: 0, width: 600, height: 524 },
    drawableRect: { left: 0, top: 0, width: 600, height: 524 },
  });
  const mainStage = createMockWindowStage(mainWin, async () => floatWin);
  const wm = rt.ability.WindowManager.getInstance();
  wm.registerUIAbilityStage(0, mainStage, rt.platform.createMockAbilityContext(), false);

  const rectEvents = [];
  const statusEvents = [];
  const closeReqEvents = [];
  const menuVisEvents = [];
  wm.registerRectChangeCallback((ev) => rectEvents.push(ev));
  wm.registerWindowStatusChangeCallback((id, status) => statusEvents.push({ id, status }));
  wm.registerWindowCloseRequestedCallback((id) => closeReqEvents.push(id));
  rt.ability.setMenuBarPort({
    onKeyPreIme: () => true,
    onMenubarVisibility: (id, visible) => menuVisEvents.push({ id, visible }),
    onMenuShown() {},
  });

  await wm.createSubWindow({ name: "g7_float", windowId: 5, width: 600, height: 524 });
  const savedRectHandlers = floatWin.__savedListeners("windowRectChange");
  const savedAvoidHandlers = floatWin.__savedListeners("avoidAreaChange");
  const savedEventHandlers = floatWin.__savedListeners("windowEvent");
  const savedCloseHandlers = floatWin.__savedListeners("windowWillClose");
  assert.ok(savedRectHandlers.length > 0);

  // Also mount a FloatPage bound to window 5 and capture its listeners.
  rt.platform.platformState.windowsByName.set("g7_float", floatWin);
  const page = new rt.floatPage.FloatPage();
  page.windowId = 5;
  page.getUIContext = () => floatWin.__uiContext;
  page.aboutToAppear();
  const savedStatusHandlers = floatWin.__savedListeners("windowStatusChange");
  const savedPageEventHandlers = floatWin
    .__savedListeners("windowEvent")
    .slice(savedEventHandlers.length);

  // Remove window 5 and replace it with a new window reusing ID 5!
  wm.removeWindow(5);
  const replacementWin = createMockWindow({ nativeId: 299, name: "g7_replacement" });
  const repStage = createMockWindowStage(mainWin, async () => replacementWin);
  wm.registerUIAbilityStage(0, repStage, rt.platform.createMockAbilityContext(), false);
  await wm.createSubWindow({ name: "g7_replacement", windowId: 5, width: 700, height: 500 });

  rectEvents.length = 0;
  statusEvents.length = 0;
  closeReqEvents.length = 0;
  menuVisEvents.length = 0;
  const readsBefore = floatWin.__counters.getWindowProperties;

  // Manually invoke EVERY saved stale callback from the retired window 5.
  for (const fn of savedRectHandlers) {
    fn({
      reason: rt.platform.window.RectChangeReason.RECOVER,
      rect: { left: 0, top: 0, width: 600, height: 524 },
    });
  }
  for (const fn of savedAvoidHandlers) {
    fn({ type: 0, area: {} });
  }
  for (const fn of savedEventHandlers) {
    fn(rt.platform.window.WindowEventType.WINDOW_ACTIVE);
  }
  for (const fn of savedCloseHandlers) {
    assert.equal(await fn(), false);
  }
  for (const fn of savedStatusHandlers) {
    fn(rt.platform.window.WindowStatusType.MAXIMIZE);
  }
  for (const fn of savedPageEventHandlers) {
    fn(rt.platform.window.WindowEventType.WINDOW_INACTIVE);
  }
  assert.equal(page.onBackPress(), false);
  assert.equal(page.__triggerOnKeyPreIme({ keyCode: 2070 }), false);
  page.aboutToDisappear();

  assert.equal(rectEvents.length, 0, "stale rect handler must emit 0 events");
  assert.equal(menuVisEvents.length, 0, "stale RECOVER must not mutate menubar visibility");
  assert.equal(statusEvents.length, 0, "stale FloatPage status handler must emit 0 events");
  assert.equal(
    closeReqEvents.length,
    0,
    "stale FloatPage disappear must NOT close replacement window 5",
  );
  assert.equal(
    floatWin.__counters.getWindowProperties,
    readsBefore,
    "0 property reads on stale callbacks",
  );
  assert.equal(wm.getWindow(5), replacementWin, "replacement window 5 must remain intact");

  // Fixed-size SSD decoration toggle without layout/system events reflects immediately on query.
  const host = await createHostFixture(rt, {
    moduleName: "g7_mod",
    win: mainWin,
    stage: mainStage,
  });
  try {
    assert.equal((await host.clientRects(0)).clientRect.height, 760);

    // Hide system decorations on fixed-size window (outer stays 800, drawable becomes 800).
    mainWin.__state.drawableRect = { left: 0, top: 0, width: 800, height: 800 };
    assert.equal((await host.clientRects(0)).clientRect.height, 800);
    assert.equal(host.mod.__events.rectChanges.length, 1, "no synthetic rect event pushed");
  } finally {
    await host.dispose();
  }
});

// ---------------------------------------------------------------------------
// 5. pr-148-window-geometry-review.md §6 Acceptance Table (Rows 1 – 8)
// ---------------------------------------------------------------------------

test("§6 Row 1: 100 component, menu, navigation, and titlebar layouts produce 0 geometry reads/events/resizes", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({
    nativeId: 101,
    name: "row1_main",
    windowRect: { left: 0, top: 0, width: 1000, height: 800 },
    drawableRect: { left: 0, top: 40, width: 1000, height: 760 },
  });
  const { ability, xcomp, mod } = await mountAbilityFixture(rt, {
    moduleName: "row1_mod",
    win: mainWin,
    registerStage: true,
  });

  // Register surface hit exclusion so we verify response regions STILL update on onAreaChange.
  const navBottom = new rt.navBarMod.NavigationBottomTabBarComponent();
  navBottom.windowId = 0;
  navBottom.getUIContext = () => mainWin.__uiContext;
  navBottom.aboutToAppear();

  const unregisterMenu = rt.ability.registerWindowMenuBar(
    mainWin,
    globalThis.wrapBuilder(() => {}),
    { onKeyPreIme: () => false, onMenubarVisibility() {}, onMenuShown() {} },
    0,
  );

  // Snapshot counters AFTER mount completes.
  const readsAfterMount = mainWin.__counters.getWindowProperties;
  const rectsAfterMount = mod.__events.rectChanges.length;
  const resizesAfterMount = mainWin.__counters.resize.length;

  // Enable a hit exclusion so DefaultXComponent.onAreaChange must update surface response regions.
  xcomp.surfaceHitExclusions = [{ x: 10, y: 10, width: 50, height: 50 }];

  for (let i = 0; i < 100; i++) {
    xcomp.__triggerOnAreaChange({ width: 500 + i, height: 400 }, { width: 501 + i, height: 400 });
    navBottom.__triggerOnAreaChange({}, { globalPosition: { y: 340 + (i % 5) }, height: 54 });
    rt.ability.getMenuBarPort(mainWin);
    rt.ability.getMenuBarSlotBuilder(mainWin);
    rt.ability.getNavigationPort(mainWin);
  }

  assert.equal(
    mainWin.__counters.getWindowProperties,
    readsAfterMount,
    "100 layouts must trigger 0 getWindowProperties() reads",
  );
  assert.equal(
    mod.__events.rectChanges.length,
    rectsAfterMount,
    "100 layouts must trigger 0 rect deliveries",
  );
  assert.equal(
    mainWin.__counters.resize.length,
    resizesAfterMount,
    "100 layouts must trigger 0 auto-resizes",
  );
  assert.equal(
    mod.__events.responseRegions.length,
    100,
    "surface response regions must still update on DefaultXComponent.onAreaChange",
  );

  unregisterMenu();
  navBottom.aboutToDisappear();
  xcomp.aboutToDisappear();
  await ability.onDestroy();
});

test("§6 Row 2: bound main window gets 1 delivery per real event, 0 extra NativeAbility reads, identical-rect RECOVER works", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({
    nativeId: 101,
    name: "row2_main",
    windowRect: { left: 0, top: 0, width: 1000, height: 800 },
    drawableRect: { left: 0, top: 40, width: 1000, height: 760 },
  });
  const menubarCalls = [];
  rt.ability.setMenuBarPort({
    onKeyPreIme: () => false,
    onMenubarVisibility: (id, visible) => menubarCalls.push({ id, visible }),
    onMenuShown() {},
  });
  const { ability, xcomp, mod } = await mountAbilityFixture(rt, {
    moduleName: "row2_mod",
    win: mainWin,
  });

  // Reset counters after mount.
  mod.__events.rectChanges.length = 0;
  menubarCalls.length = 0;
  const readsBeforeEvent = mainWin.__counters.getWindowProperties;

  // 1 real windowRectChange followed by 100 layouts.
  mainWin.__state.windowRect = { left: 0, top: 0, width: 1100, height: 820 };
  mainWin.__state.drawableRect = { left: 0, top: 40, width: 1100, height: 780 };
  mainWin.__emit("windowRectChange", {
    reason: rt.platform.window.RectChangeReason.DRAG,
    rect: { left: 0, top: 0, width: 1100, height: 820 },
  });
  for (let i = 0; i < 100; i++) {
    xcomp.__triggerOnAreaChange({}, { width: 1100 - (i % 3), height: 780 });
  }

  assert.equal(
    mod.__events.rectChanges.length,
    1,
    "strictly 1 delivery per real system rect event",
  );
  assert.equal(
    mainWin.__counters.getWindowProperties - readsBeforeEvent,
    1,
    "NativeAbility must NOT duplicate getWindowProperties() sampling when module is bound",
  );
  assert.equal(mod.__events.rectChanges[0].drawable.height, 780);

  // Identical-rect RECOVER must STILL restore menubar visibility strictly once & read props once.
  const readsBeforeRecover = mainWin.__counters.getWindowProperties;
  mainWin.__emit("windowRectChange", {
    reason: rt.platform.window.RectChangeReason.RECOVER,
    rect: { left: 0, top: 0, width: 1100, height: 820 },
  });
  assert.equal(menubarCalls.length, 1, "RECOVER must restore menubar visibility strictly once");
  assert.deepEqual(menubarCalls[0], { id: 0, visible: true });
  assert.equal(
    mainWin.__counters.getWindowProperties - readsBeforeRecover,
    1,
    "1 read total on RECOVER",
  );
  assert.equal(mod.__events.rectChanges.length, 2);

  xcomp.aboutToDisappear();
  await ability.onDestroy();

  // Fallback check: if component .on("windowRectChange") throws on main window, NativeAbility delivers.
  resetFreshEnv(rt);
  const fallbackWin = createMockWindow({
    nativeId: 109,
    name: "row2_fallback",
    windowRect: { left: 0, top: 0, width: 900, height: 700 },
    drawableRect: { left: 0, top: 40, width: 900, height: 660 },
  });
  // Simulate component-level windowRectChange subscription failure.
  const {
    ability: fbAbility,
    xcomp: fbXcomp,
    mod: fbMod,
  } = await mountAbilityFixture(rt, {
    moduleName: "row2_fb",
    win: fallbackWin,
    beforeAppear: () => fallbackWin.__state.throwOnOnChannels.add("windowRectChange"),
  });
  fallbackWin.__state.throwOnOnChannels.clear();

  fbMod.__events.rectChanges.length = 0;
  fallbackWin.__emit("windowRectChange", {
    reason: rt.platform.window.RectChangeReason.MOVE,
    rect: { left: 0, top: 0, width: 900, height: 700 },
  });
  assert.equal(
    fbMod.__events.rectChanges.length,
    1,
    "NativeAbility main-window fallback must deliver",
  );
  fbXcomp.aboutToDisappear();
  await fbAbility.onDestroy();
});

test("§6 Row 3: exact read/write counts for get-client-rects, resize-inner, set-client-limits (nonzero & all-zero)", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const { floatWin, host } = await setupFloatFixture(rt, { name: "row3" });
  try {
    // 1. get-client-rects: 1 read, 0 writes.
    const r0 = floatWin.__counters.getWindowProperties;
    const w0 = floatWin.__counters.resize.length;
    const res = await host.clientRects(5);
    assert.equal(floatWin.__counters.getWindowProperties - r0, 1);
    assert.equal(floatWin.__counters.resize.length - w0, 0);
    assert.deepEqual(plainRect(res.clientRect), { left: 0, top: 74, width: 600, height: 450 });

    // 2. resize-inner: 1 read, 1 resize write.
    const r1 = floatWin.__counters.getWindowProperties;
    const w1 = floatWin.__counters.resize.length;
    await host.resizeInner(5, 700, 500);
    assert.equal(floatWin.__counters.getWindowProperties - r1, 1);
    assert.equal(floatWin.__counters.resize.length - w1, 1);
    assert.deepEqual(floatWin.__counters.resize.at(-1), { width: 700, height: 574 });

    // 3. set-client-limits (nonzero): 1 read, 1 setWindowLimits write.
    const r2 = floatWin.__counters.getWindowProperties;
    await host.setClientLimits(5, 300, 200, 1000, 800);
    assert.equal(floatWin.__counters.getWindowProperties - r2, 1);
    assert.deepEqual(floatWin.__counters.setWindowLimits.at(-1), {
      minWidth: 300,
      minHeight: 274,
      maxWidth: 1000,
      maxHeight: 874,
    });

    // 4. set-client-limits (all zeros): 0 reads, 1 write with min 0->1, max 0->0x7fffffff (clears WMS max).
    const r3 = floatWin.__counters.getWindowProperties;
    await host.setClientLimits(5, 0, 0, 0, 0);
    assert.equal(floatWin.__counters.getWindowProperties - r3, 0, "all-zero clear must do 0 reads");
    assert.deepEqual(floatWin.__counters.setWindowLimits.at(-1), {
      minWidth: 1,
      minHeight: 1,
      maxWidth: 0x7fffffff,
      maxHeight: 0x7fffffff,
    });
    assert.deepEqual(floatWin.__state.activeLimits, {
      minWidth: 100,
      minHeight: 100,
      maxWidth: 8192,
      maxHeight: 8192,
    });
  } finally {
    await host.dispose();
  }
});

test("§6 Row 4: 10x save/restore round-trips have 0 drift; fractional DPI, decor off, fullscreen+RECOVER, maximize", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const { floatWin, host } = await setupFloatFixture(rt, { name: "row4" });
  try {
    // 10 consecutive save (get-client-rects) -> restore (resize-inner) cycles: 0 drift!
    for (let i = 0; i < 10; i++) {
      const saved = await host.clientRects(5);
      assert.equal(saved.windowRect.height, 524, `iteration ${i}: outer height must stay 524`);
      assert.equal(saved.clientRect.height, 450, `iteration ${i}: client height must stay 450`);
      await host.resizeInner(5, saved.clientRect.width, saved.clientRect.height);
      assert.equal(floatWin.__state.windowRect.height, 524);
    }

    // Fractional DPI measured heights: 1.25x (46.25 -> 46), 1.5x (55.5 -> 56), 1.75x (64.75 -> 65).
    for (const [measured, expectedBar] of [
      [46.25, 46],
      [55.5, 56],
      [64.75, 65],
    ]) {
      floatWin.__setTitleBarNode(5, measured);
      const r = await host.clientRects(5);
      assert.equal(r.clientRect.top, expectedBar);
      assert.equal(r.clientRect.height, 524 - expectedBar);
    }
    floatWin.__setTitleBarNode(5, 74);

    // Normal maximize must NOT hide Float CSD title bar (only immersive fullscreen hides it).
    await host.windowCmd("maximize", 5);
    assert.equal(
      (await host.clientRects(5)).clientRect.top,
      74,
      "normal maximize keeps Float CSD titlebar",
    );
    await host.windowCmd("recover", 5);

    // Fullscreen hides titlebar (storage.fullscreen = true), then system RECOVER restores it.
    await host.setFullscreen(5, true);
    assert.equal(floatWin.__state.loadedStorage.get("fullscreen"), true);
    floatWin.__setTitleBarNode(5, null);
    const fsRects = await host.clientRects(5);
    assert.equal(fsRects.clientRect.top, 0);
    assert.equal(fsRects.clientRect.height, 524);

    floatWin.__emit("windowRectChange", {
      reason: rt.platform.window.RectChangeReason.RECOVER,
      rect: { ...floatWin.__state.windowRect },
    });
    assert.equal(floatWin.__state.loadedStorage.get("fullscreen"), false);
    floatWin.__setTitleBarNode(5, 74);
    const recoveredRects = await host.clientRects(5);
    assert.equal(recoveredRects.clientRect.top, 74);
    assert.equal(recoveredRects.clientRect.height, 450);

    // Turning decorations off removes CSD bar height from client calculation.
    await host.setDecorations(5, false);
    floatWin.__setTitleBarNode(5, null);
    const noDecorRects = await host.clientRects(5);
    assert.equal(noDecorRects.clientRect.top, 0);
    assert.equal(noDecorRects.clientRect.height, 524);
  } finally {
    await host.dispose();
  }
});

test("§6 Row 5: unlaid-out/transitioning titlebar fails explicitly (0 retries); cross-display migration uses live px", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const { floatWin, host } = await setupFloatFixture(rt, {
    name: "row5",
    height: 487,
    density: 1,
    titleBarPx: null,
  });
  try {
    // Unmounted title bar node (decorations=true, node=null) -> must fail explicitly.
    await assert.rejects(host.clientRects(5), /not mounted or laid out/);

    // Node with uniqueId <= 0 -> must fail explicitly.
    floatWin.__setTitleBarNode(5, 37, 0);
    await assert.rejects(host.resizeInner(5, 600, 450), /not mounted or laid out/);

    // Node with unmeasured height 0 -> must fail explicitly.
    floatWin.__setTitleBarNode(5, 0, 500);
    await assert.rejects(host.setClientLimits(5, 200, 150), /not measured yet/);

    // Cross-display migration: 1x (37px) -> 2x (74px) uses live measured pixels immediately.
    floatWin.__setTitleBarNode(5, 37, 500);
    assert.equal((await host.clientRects(5)).clientRect.height, 450);

    // Window moves to 2x display; ArkUI measures titlebar at 74px.
    floatWin.__state.density = 2;
    floatWin.__setTitleBarNode(5, 74, 500);
    await host.resizeInner(5, 600, 450);
    assert.deepEqual(floatWin.__counters.resize.at(-1), { width: 600, height: 524 });

    // Transitioning chrome: decorations turned false while stale FrameNode still measures 74px -> fail!
    await host.setDecorations(5, false);
    await assert.rejects(host.clientRects(5), /has not settled after hiding chrome/);
    // Once node unmounts, query succeeds cleanly with 0 bar height.
    floatWin.__setTitleBarNode(5, null);
    assert.equal((await host.clientRects(5)).clientRect.height, 524);
  } finally {
    await host.dispose();
  }
});

test("§6 Row 6: dual modules (101 & 202, both local 0) + raw 303 isolate events and limits cleanly", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({
    nativeId: 101,
    name: "row6_main",
    windowRect: { left: 0, top: 0, width: 1200, height: 800 },
    drawableRect: { left: 0, top: 40, width: 1200, height: 760 },
  });
  const subWin = createMockWindow({
    nativeId: 202,
    name: "row6_sub",
    windowRect: { left: 50, top: 50, width: 800, height: 600 },
    drawableRect: { left: 0, top: 24, width: 800, height: 576 },
  });
  const rawWin = createMockWindow({
    nativeId: 303,
    name: "row6_raw",
    windowRect: { left: 0, top: 0, width: 400, height: 300 },
    drawableRect: { left: 0, top: 0, width: 400, height: 300 },
  });
  rt.platform.platformState.windowsByName.set("row6_main", mainWin);
  rt.platform.platformState.windowsByName.set("row6_sub", subWin);

  const stage = createMockWindowStage(mainWin, async () => rawWin);
  const modMain = createMockNativeModule("mod_101", [WINDOW_PLUGIN_DECL]);
  const modSub = createMockNativeModule("mod_202", [WINDOW_PLUGIN_DECL]);
  rt.platform.platformState.loadedModules.set("libmod_101.so", modMain);
  rt.platform.platformState.loadedModules.set("libmod_202.so", modSub);

  const ability = new rt.ability.NativeAbility();
  ability.moduleName = ["mod_101", "mod_202"];
  ability.loadMode = "sync";
  ability.defaultPage = false;
  ability.bridgePlugins = [new rt.ability.LazyPlugin(() => new rt.windowPluginMod.WindowPlugin())];
  ability.onCreate({ abilityName: "EntryAbility", uri: "" }, { launchReason: 0 });
  ability.onWindowStageCreate(stage);
  await ability.enqueueLifecycleOperation("drain-row6", async () => {});

  const sessionId = globalThis.AppStorage.get("bridgeSessionId");
  const root101 = new rt.platform.FrameNode(mainWin.__uiContext);
  const root202 = new rt.platform.FrameNode(subWin.__uiContext);
  await rt.ability.BridgeHostRegistry.attachComponent(
    sessionId,
    "mod_101",
    "owner-101",
    mainWin.__uiContext,
    root101,
  );
  await rt.ability.BridgeHostRegistry.attachComponent(
    sessionId,
    "mod_202",
    "owner-202",
    subWin.__uiContext,
    root202,
  );

  // Clear initial snapshots.
  modMain.__events.rectChanges.length = 0;
  modSub.__events.rectChanges.length = 0;
  modMain.__events.keyboardHeights.length = 0;
  modSub.__events.keyboardHeights.length = 0;

  // Main-window 101 events MUST NOT leak to sub-window module 202!
  mainWin.__emit("windowRectChange", {
    reason: rt.platform.window.RectChangeReason.MOVE,
    rect: { left: 0, top: 0, width: 1200, height: 800 },
  });
  mainWin.__emit("keyboardHeightChange", 320);

  assert.equal(modMain.__events.rectChanges.length, 1);
  assert.equal(modSub.__events.rectChanges.length, 0, "main 101 rect must never leak to sub 202");
  assert.deepEqual(modMain.__events.keyboardHeights, [320]);
  assert.deepEqual(
    modSub.__events.keyboardHeights,
    [],
    "main 101 keyboard must never leak to sub 202",
  );

  // Module 202 local windowId=0 set-client-limits(minH=100) writes 124 to 202 ONLY.
  await rt.ability.BridgeHostRegistry.invokeAsync(
    sessionId,
    "mod_202",
    "ohos.window",
    "set-client-limits",
    "ohos.window.LimitsRequest",
    "ohos.window.Acknowledgement",
    { windowId: 0, minWidth: 0, minHeight: 100, maxWidth: 0, maxHeight: 0 },
    5000,
  );
  assert.equal(mainWin.__counters.setWindowLimits.length, 0);
  assert.deepEqual(subWin.__counters.setWindowLimits, [
    { minWidth: 1, minHeight: 124, maxWidth: 0x7fffffff, maxHeight: 0x7fffffff },
  ]);

  // Legacy set-limits(minH=100) writes 100 to 202 ONLY.
  await rt.ability.BridgeHostRegistry.invokeAsync(
    sessionId,
    "mod_202",
    "ohos.window",
    "set-limits",
    "ohos.window.LimitsRequest",
    "ohos.window.Acknowledgement",
    { windowId: 0, minWidth: 0, minHeight: 100, maxWidth: 0, maxHeight: 0 },
    5000,
  );
  assert.deepEqual(subWin.__counters.setWindowLimits.at(-1), {
    minWidth: 1,
    minHeight: 100,
    maxWidth: 0x7fffffff,
    maxHeight: 0x7fffffff,
  });

  // Raw window 303 created by mod_202: set-limits calls 303 once and rejects on platform failure.
  await rt.ability.BridgeHostRegistry.invokeAsync(
    sessionId,
    "mod_202",
    "ohos.window",
    "create-os-window",
    "ohos.window.CreateRequest",
    "ohos.window.CreateResponse",
    {
      name: "row6_raw",
      width: 400,
      height: 300,
      x: 0,
      y: 0,
      decorations: false,
      transparent: false,
      backgroundColor: null,
    },
    5000,
  );
  rawWin.__state.throwOnSetLimits = true;
  await assert.rejects(
    rt.ability.BridgeHostRegistry.invokeAsync(
      sessionId,
      "mod_202",
      "ohos.window",
      "set-limits",
      "ohos.window.LimitsRequest",
      "ohos.window.Acknowledgement",
      { windowId: 303, minWidth: 100, minHeight: 100, maxWidth: 0, maxHeight: 0 },
      5000,
    ),
    /platform rejected setWindowLimits/,
  );
  assert.equal(rawWin.__counters.setWindowLimits.length, 1);

  await ability.onDestroy();
});

test("§6 Row 7: positive-ID WebView Float, NativeWindowAbility stale-stage guard, ProcessInitializer pinning, raw window cleanup", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({ nativeId: 101, name: "row7_main" });
  const floatWin = createMockWindow({
    nativeId: 207,
    name: "row7_webview_float",
    windowRect: { left: 10, top: 20, width: 600, height: 524 },
    drawableRect: { left: 0, top: 0, width: 600, height: 524 },
  });
  const rawWin = createMockWindow({
    nativeId: 307,
    name: "row7_raw",
    windowRect: { left: 0, top: 0, width: 400, height: 300 },
    drawableRect: { left: 0, top: 0, width: 400, height: 300 },
  });
  const stage = createMockWindowStage(mainWin, async (name) =>
    name === "row7_raw" ? rawWin : floatWin,
  );
  const wm = rt.ability.WindowManager.getInstance();
  wm.registerUIAbilityStage(0, stage, rt.platform.createMockAbilityContext(), false);

  // 1. Positive-ID WebView Float (no DefaultXComponent / BridgeHost of its own) routes rect events cleanly.
  const rectLog = [];
  wm.registerRectChangeCallback((ev) => rectLog.push(ev));
  await wm.createSubWindow({ name: "row7_webview_float", windowId: 7, width: 600, height: 524 });
  assert.equal(rectLog.length, 1);
  assert.equal(rectLog[0].windowId, 7);
  floatWin.__emit("windowRectChange", {
    reason: rt.platform.window.RectChangeReason.DRAG,
    rect: { left: 10, top: 20, width: 600, height: 524 },
  });
  assert.equal(rectLog.length, 2);

  // OS-initiated WINDOW_DESTROYED removes Float entry cleanly without calling destroyWindow().
  floatWin.__emit("windowEvent", rt.platform.window.WindowEventType.WINDOW_DESTROYED);
  assert.equal(wm.getWindow(7), undefined);
  assert.equal(floatWin.__counters.destroyWindow, 0);

  // 2. NativeWindowAbility stale-stage teardown does NOT evict a replacement stage reusing windowId 8.
  const oldWin8 = createMockWindow({ nativeId: 208, name: "old_8" });
  const newWin8 = createMockWindow({ nativeId: 209, name: "new_8" });
  const oldStage8 = createMockWindowStage(oldWin8);
  const newStage8 = createMockWindowStage(newWin8);
  rt.processInit.ProcessInitializer.initialized = true;
  wm.registerUIAbilityStage(8, oldStage8, rt.platform.createMockAbilityContext(), false);
  const oldAbility = new rt.ability.NativeWindowAbility();
  oldAbility.windowId = 8;
  oldAbility.attachedStage = oldStage8;
  // Replacement stage takes over ID 8 before oldAbility tears down.
  wm.registerUIAbilityStage(8, newStage8, rt.platform.createMockAbilityContext(), false);
  oldAbility.onWindowStageDestroy();
  assert.equal(
    wm.getWindow(8),
    newWin8,
    "stale NativeWindowAbility teardown must not evict new stage",
  );

  // 3. ProcessInitializer.createSubWindowForModule delivers onFloatWindowRegistered ONLY to pinned module.
  const modA = createMockNativeModule("pin_a");
  const modB = createMockNativeModule("pin_b");
  const lcA = modA.init({}, "ownerA");
  const lcB = modB.init({}, "ownerB");
  rt.processInit.ProcessInitializer.rememberLifecycle("pin_a", lcA);
  rt.processInit.ProcessInitializer.rememberLifecycle("pin_b", lcB);
  const floatWin9 = createMockWindow({ nativeId: 219, name: "pin_float_9" });
  const stage9 = createMockWindowStage(mainWin, async () => floatWin9);
  wm.registerUIAbilityStage(0, stage9, rt.platform.createMockAbilityContext(), false);
  rt.processInit.ProcessInitializer.bindStage("pin_a", stage9);
  await rt.processInit.ProcessInitializer.createSubWindowForModule("pin_a", {
    name: "pin_float_9",
    windowId: 9,
    width: 400,
    height: 300,
  });
  assert.equal(modA.__events.floatRegistered.length, 1);
  assert.equal(modB.__events.floatRegistered.length, 0, "must never broadcast to unrelated module");
  // Compare-and-delete forgetLifecycle ignores stale lifecycle.
  rt.processInit.ProcessInitializer.forgetLifecycle("pin_a", lcB);
  assert.equal(rt.processInit.ProcessInitializer.getLifecycles().get("pin_a"), lcA);
  rt.processInit.ProcessInitializer.forgetLifecycle("pin_a", lcA);
  assert.equal(rt.processInit.ProcessInitializer.getLifecycles().get("pin_a"), undefined);

  // 4. Raw window lifecycle: listeners detached via .off() on destroy-window and window-stage-destroy.
  const host = await createHostFixture(rt, { moduleName: "row7_mod", win: mainWin, stage });
  try {
    await host.createRawWindow("row7_raw");
    assert.equal(rawWin.__listeners.get("windowEvent")?.size, 1);
    assert.equal(rawWin.__listeners.get("windowRectChange")?.size, 1);
    assert.equal(rawWin.__listeners.get("windowStatusChange")?.size, 1);

    await host.windowCmd("destroy-window", 307);
    assert.equal(rawWin.__counters.destroyWindow, 1);
    assert.equal(rawWin.__listeners.get("windowEvent")?.size, 0);
    assert.equal(rawWin.__listeners.get("windowRectChange")?.size, 0);
    assert.equal(rawWin.__listeners.get("windowStatusChange")?.size, 0);
  } finally {
    await host.dispose();
  }
});

test("§6 Row 8: mismatched snapshot omits drawable; child-window prompts cancel on close; menu close/minimize hits sub-window; boundary checks", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({
    nativeId: 101,
    name: "row8_main",
    windowRect: { left: 0, top: 0, width: 1000, height: 800 },
    drawableRect: { left: 0, top: 40, width: 1000, height: 760 },
  });
  const floatWin = createMockWindow({
    nativeId: 208,
    name: "row8_float",
    windowRect: { left: 0, top: 0, width: 600, height: 500 },
    drawableRect: { left: 0, top: 0, width: 600, height: 500 },
  });
  const stage = createMockWindowStage(mainWin, async () => floatWin);
  const wm = rt.ability.WindowManager.getInstance();
  wm.registerUIAbilityStage(0, stage, rt.platform.createMockAbilityContext(), false);
  await wm.createSubWindow({ name: "row8_float", windowId: 8, width: 600, height: 500 });

  // 1. Mismatched snapshot.rect !== event.rect MUST omit optional drawable (§4.4).
  const mismatchWrap = rt.ability.WindowManager.buildRectEventWrap(
    0,
    rt.platform.window.RectChangeReason.DRAG,
    { left: 0, top: 0, width: 999, height: 799 },
    mainWin,
  );
  assert.deepEqual(mismatchWrap.rect, { left: 0, top: 0, width: 999, height: 799 });
  assert.equal(mismatchWrap.drawable, undefined, "mismatched snapshot must omit drawable");

  const matchWrap = rt.ability.WindowManager.buildRectEventWrap(
    0,
    rt.platform.window.RectChangeReason.DRAG,
    { left: 0, top: 0, width: 1000, height: 800 },
    mainWin,
  );
  assert.deepEqual(matchWrap.drawable, { left: 0, top: 40, width: 1000, height: 760 });

  // 2. show-prompt & show-prompt-choice on child window 8 cancel immediately when window 8 closes!
  const host = await createHostFixture(rt, { moduleName: "row8_mod", win: mainWin, stage });
  try {
    const promptPromise = host.invoke(
      "show-prompt",
      "ohos.window.PromptRequest",
      "ohos.window.PromptResponse",
      {
        windowId: 8,
        message: "Save changes?",
        detail: "Unsaved work",
        buttons: ["Save", "Cancel"],
        cancelIndex: 1,
        cancelOnTouchOutside: false,
      },
    );
    const choicePromise = host.invoke(
      "show-prompt-choice",
      "ohos.window.PromptChoiceRequest",
      "ohos.window.PromptChoiceResponse",
      {
        windowId: 8,
        message: "Confirm?",
        detail: "",
        buttons: ["OK", "Cancel"],
        cancelIndex: 1,
        cancelOnTouchOutside: false,
        checkboxLabel: "Remember",
        checkboxChecked: false,
      },
    );
    // Allow dialog opening microtasks to run before closing window 8.
    await new Promise((r) => setTimeout(r, 10));
    wm.removeWindow(8);
    await assert.rejects(promptPromise, /cancelled/i);
    await assert.rejects(choicePromise, /cancelled/i);

    // 3. Boundary validation: i32::MAX overflow, inverted limits, wrong typeName, non-contained drawable.
    await assert.rejects(host.setLimits(0, 500, 0, 400, 0), /must not exceed max limits/);
    await assert.rejects(host.resizeInner(0, 2147483647, 2147483647), /exceed i32::MAX/);
    await assert.rejects(
      host.invoke("get-client-rects", "ohos.window.WrongType", "ohos.window.ClientRectsResponse", {
        windowId: 0,
      }),
      /requires bridge type ohos\.window\.WindowIdRequest/,
    );

    // 4. Component WINDOW_DESTROYED immediately cancels active ui-context calls and detaches component.
    mainWin.__emit("windowEvent", rt.platform.window.WindowEventType.WINDOW_DESTROYED);
    await assert.rejects(
      rt.ability.BridgeHostRegistry.invokeAsync(
        host.sessionId,
        host.moduleName,
        "ohos.window",
        "get-client-rects",
        "ohos.window.WindowIdRequest",
        "ohos.window.ClientRectsResponse",
        { windowId: 0 },
        100,
      ),
      /timed out|lost its required context/i,
    );
  } finally {
    await host.dispose();
  }

  // 5. Menu PredefinedActionExecutor: close & minimize on local-0 sub-window component hit sub-window, NOT main Ability!
  resetFreshEnv(rt);
  const mainForMenu = createMockWindow({ nativeId: 101, name: "menu_main" });
  const subFloatForMenu = createMockWindow({ nativeId: 211, name: "menu_sub_float" });
  const menuStage = createMockWindowStage(mainForMenu, async () => subFloatForMenu);
  const wmMenu = rt.ability.WindowManager.getInstance();
  wmMenu.registerUIAbilityStage(0, menuStage, rt.platform.createMockAbilityContext(), false);
  await wmMenu.createSubWindow({ name: "menu_sub_float", windowId: 11, width: 600, height: 400 });

  const closeReqLog = [];
  wmMenu.registerWindowCloseRequestedCallback((id) => closeReqLog.push(id));

  const exec = new rt.menuMod.PredefinedActionExecutor(() => {});
  exec.setWindow(subFloatForMenu);
  exec.setContext(rt.platform.createMockAbilityContext());

  await exec.execute("minimize", undefined, 0);
  // Wait for minimizeWithRestoreGuard 50ms fallback to settle.
  await new Promise((r) => setTimeout(r, 70));
  assert.equal(
    subFloatForMenu.__counters.minimize,
    1,
    "local-0 minimize must hit managed Float 11",
  );
  assert.equal(mainForMenu.__counters.minimize, 0);

  await exec.execute("close", undefined, 0);
  assert.deepEqual(closeReqLog, [11], "local-0 close must notify close for managed Float 11");
  assert.equal(subFloatForMenu.__counters.destroyWindow, 1, "local-0 close must destroy Float 11");
  assert.equal(rt.platform.platformState.hideAbilityCalls, 0, "must NOT hide main Ability");
});

// ---------------------------------------------------------------------------
// 6. Real OpenHarmony Multi-Window, Multi-Display & Lifecycle Regressions
// ---------------------------------------------------------------------------

test("DefaultXComponent: rapid disappear during pending attach cleans up and allows clean re-appear", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({
    nativeId: 101,
    name: "xcomp_race_main",
    windowRect: { left: 0, top: 0, width: 800, height: 600 },
    drawableRect: { left: 0, top: 40, width: 800, height: 560 },
  });
  const { ability, xcomp, mod, sessionId } = await mountAbilityFixture(rt, {
    moduleName: "xcomp_race_mod",
    win: mainWin,
    autoAppear: false,
  });

  // Start aboutToAppear and trigger aboutToDisappear before attachComponent resolves.
  const appearPromise = xcomp.aboutToAppear();
  xcomp.aboutToDisappear();
  await appearPromise;

  assert.equal(mod.__events.renders.length, 1);
  assert.equal(
    mod.__events.disposedRenders.length,
    1,
    "aborted appearance must dispose its render owner",
  );
  const bindingAfterAbort = rt.ability.BridgeHostRegistry.getComponentWindowBindingInfo(
    sessionId,
    "xcomp_race_mod",
  );
  assert.equal(
    bindingAfterAbort.bound,
    false,
    "component must not remain bound after rapid disappear",
  );

  // Re-appearing after cleanup must succeed cleanly and seed one initial snapshot.
  mod.__events.rectChanges.length = 0;
  await xcomp.aboutToAppear();
  assert.equal(mod.__events.renders.length, 2);
  assert.equal(mod.__events.rectChanges.length, 1);
  assert.equal(mod.__events.rectChanges[0].drawable.height, 560);

  xcomp.aboutToDisappear();
  await ability.onDestroy();
});

test("MenuBarSlot & NavigationSlot: direct identity lookup (0 reads unregistered/registered, 0 windowKeyCache)", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const win = createMockWindow({ nativeId: 404, name: "slot_cache_win" });

  // Unregistered fast-path: 0 getWindowProperties() reads across 50 lookups.
  for (let i = 0; i < 50; i++) {
    assert.equal(rt.ability.getMenuBarPort(win), null);
    assert.equal(rt.ability.getMenuBarSlotBuilder(win), null);
    assert.equal(rt.ability.getNavigationPort(win), null);
    assert.equal(rt.ability.getNavigationTopBuilder(win), null);
    assert.equal(rt.ability.getNavigationBottomBuilder(win), null);
  }
  assert.equal(
    win.__counters.getWindowProperties,
    0,
    "unregistered slot lookups must do 0 property reads",
  );

  const menuPort = { onKeyPreIme: () => false, onMenubarVisibility() {}, onMenuShown() {} };
  const menuBuilder = globalThis.wrapBuilder(() => {});
  const unregMenu = rt.ability.registerWindowMenuBar(win, menuBuilder, menuPort, 0);
  assert.equal(win.__counters.getWindowProperties, 1, "registerWindowMenuBar reads id once");

  for (let i = 0; i < 50; i++) {
    assert.equal(rt.ability.getMenuBarPort(win), menuPort);
    assert.equal(rt.ability.getMenuBarSlotBuilder(win), menuBuilder);
  }
  assert.equal(
    win.__counters.getWindowProperties,
    1,
    "direct object identity match must do 0 extra getWindowProperties() reads",
  );

  const navPort = { onBackPress: () => false };
  const navBuilder = globalThis.wrapBuilder(() => {});
  const unregNav = rt.ability.registerWindowNavigation(win, navBuilder, navBuilder, navPort, 0);
  assert.equal(win.__counters.getWindowProperties, 2, "registerWindowNavigation reads id once");

  for (let i = 0; i < 50; i++) {
    assert.equal(rt.ability.getNavigationPort(win), navPort);
    assert.equal(rt.ability.getNavigationTopBuilder(win), navBuilder);
    assert.equal(rt.ability.getNavigationBottomBuilder(win), navBuilder);
  }
  assert.equal(
    win.__counters.getWindowProperties,
    2,
    "direct object identity match for navigation must do 0 extra getWindowProperties() reads",
  );

  // knownNativeId avoids extra property reads for unregistered windows when another window is registered.
  const otherWin = createMockWindow({ nativeId: 405, name: "slot_other_win" });
  assert.equal(rt.ability.getMenuBarPort(otherWin, 405), null);
  assert.equal(otherWin.__counters.getWindowProperties, 0);

  unregMenu();
  unregNav();
});

test("NavigationBottomTabBarComponent: tracks window height from windowRectChange with 0 onAreaChange property reads", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const win = createMockWindow({
    nativeId: 505,
    name: "nav_bottom_win",
    density: 2,
    windowRect: { left: 0, top: 0, width: 1080, height: 2400 },
    drawableRect: { left: 0, top: 0, width: 1080, height: 2400 },
  });
  win.__state.avoidAreas.set(rt.platform.window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR, {
    visible: true,
    leftRect: { left: 0, top: 0, width: 0, height: 0 },
    topRect: { left: 0, top: 0, width: 0, height: 0 },
    rightRect: { left: 0, top: 0, width: 0, height: 0 },
    bottomRect: { left: 0, top: 2344, width: 1080, height: 56 }, // 28vp at 2x
  });
  rt.platform.platformState.windowsByName.set("nav_bottom_win", win);

  const comp = new rt.navBarMod.NavigationBottomTabBarComponent();
  comp.windowId = 0;
  comp.getUIContext = () => win.__uiContext;
  comp.aboutToAppear();

  // Initial mount reads window properties ONCE (shared snapshot for navKey + initial height); subsequent layouts read 0.
  const readsAfterAppear = win.__counters.getWindowProperties;
  assert.equal(
    readsAfterAppear,
    1,
    "NavigationBottomTabBarComponent.aboutToAppear must do strictly 1 getWindowProperties() read",
  );
  assert.equal(comp.hostNavKey, "native:505");
  for (let i = 0; i < 50; i++) {
    comp.__triggerOnAreaChange({}, { globalPosition: { y: 1146 }, height: 54 }); // bottom=1200vp == winHeightVp
  }
  assert.equal(win.__counters.getWindowProperties, readsAfterAppear, "0 reads during onAreaChange");
  assert.equal(comp.bottomInsetVp, 28);

  // Window shrinks to 2000px (1000vp): rectChange updates hostWindowHeightPx without reading properties.
  win.__emit("windowRectChange", {
    reason: rt.platform.window.RectChangeReason.DRAG,
    rect: { left: 0, top: 0, width: 1080, height: 2000 },
  });
  comp.__triggerOnAreaChange({}, { globalPosition: { y: 920 }, height: 54 }); // bottom=974vp, 26vp from bottom
  assert.equal(
    win.__counters.getWindowProperties,
    readsAfterAppear,
    "0 reads on rectChange + layout",
  );
  assert.equal(comp.bottomInsetVp, 2);

  comp.aboutToDisappear();
  assert.equal(win.__listeners.get("windowRectChange")?.size ?? 0, 0);
  assert.equal(win.__listeners.get("avoidAreaChange")?.size ?? 0, 0);
});

test("get-geometry-on-display: scaled getGlobalRect (API 13+), 801 fallback, and non-801 error propagation", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const scaledWin = createMockWindow({
    nativeId: 101,
    name: "scaled_main",
    density: 2,
    windowRect: { left: 0, top: 0, width: 800, height: 600 },
    drawableRect: { left: 0, top: 40, width: 800, height: 560 },
    globalRect: { left: 100, top: 50, width: 400, height: 300 }, // 0.5x screen scale
  });
  const stage = createMockWindowStage(scaledWin);
  registerMainStage(rt, stage);
  const host = await createHostFixture(rt, { moduleName: "scaled_mod", win: scaledWin, stage });
  try {
    const propsBefore = scaledWin.__counters.getWindowProperties;
    const globalBefore = scaledWin.__counters.getGlobalRect;
    const geom = await host.displayGeometry(0);
    assert.equal(scaledWin.__counters.getWindowProperties - propsBefore, 1);
    assert.equal(scaledWin.__counters.getGlobalRect - globalBefore, 1);
    assert.deepEqual(plainRect(geom.bounds), { left: 100, top: 50, width: 400, height: 300 });
    assert.deepEqual(plainRect(geom.contentBounds), {
      left: 100,
      top: 70,
      width: 400,
      height: 280,
    });
  } finally {
    await host.dispose();
  }

  // Error 801 from getGlobalRect falls back cleanly to windowRect; non-801 rejects.
  resetFreshEnv(rt);
  const err801 = new Error("unsupported");
  err801.code = 801;
  const fallbackWin = createMockWindow({
    nativeId: 102,
    name: "fallback_801",
    windowRect: { left: 10, top: 20, width: 800, height: 600 },
    drawableRect: { left: 0, top: 40, width: 800, height: 560 },
    withGlobalRectMethod: true,
    throwOnGlobalRect: err801,
  });
  const stage2 = createMockWindowStage(fallbackWin);
  registerMainStage(rt, stage2);
  const host2 = await createHostFixture(rt, {
    moduleName: "fb801_mod",
    win: fallbackWin,
    stage: stage2,
  });
  try {
    const geom = await host2.displayGeometry(0);
    assert.deepEqual(plainRect(geom.bounds), { left: 10, top: 20, width: 800, height: 600 });
    assert.deepEqual(plainRect(geom.contentBounds), { left: 10, top: 60, width: 800, height: 560 });

    // Non-801 failure must propagate.
    const err500 = new Error("internal failure");
    err500.code = 1300002;
    fallbackWin.getGlobalRect = () => {
      throw err500;
    };
    await assert.rejects(host2.displayGeometry(0), /internal failure/);
  } finally {
    await host2.dispose();
  }
});

test("Independent NativeWindowAbility & multi-display: 0 CSD height, SSD-only client geometry, display validation", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({ nativeId: 101, name: "indep_main" });
  const indepWin = createMockWindow({
    nativeId: 206,
    name: "indep_6",
    displayId: 1,
    windowRect: { left: 2600, top: 100, width: 900, height: 700 },
    drawableRect: { left: 0, top: 44, width: 900, height: 656 },
  });
  // Even if a stale title bar node existed in UIContext, an independent UIAbility window must return 0 CSD!
  indepWin.__setTitleBarNode(6, 74);

  const mainStage = createMockWindowStage(mainWin);
  const indepStage = createMockWindowStage(indepWin);
  const wm = rt.ability.WindowManager.getInstance();
  wm.registerUIAbilityStage(0, mainStage, rt.platform.createMockAbilityContext(), false);
  wm.setIndependentWindowAbility("SecondaryWindowAbility");

  rt.platform.platformState.startAbilityHook = async (want) => {
    const wid = want.parameters["openharmony.ability.windowId"];
    await wm.attachAbilityWindow(wid, indepStage, rt.platform.createMockAbilityContext());
  };
  await wm.createSubWindow({
    name: "indep_6",
    windowId: 6,
    nativeModuleName: "indep_mod_6",
    independent: true,
    width: 900,
    height: 700,
    displayId: 1,
  });

  const host = await createHostFixture(rt, {
    moduleName: "indep_host",
    win: mainWin,
    stage: mainStage,
  });
  try {
    assert.deepEqual(plainRect((await host.clientRects(6)).clientRect), {
      left: 0,
      top: 44,
      width: 900,
      height: 656,
    });

    await host.resizeInner(6, 1000, 800);
    assert.deepEqual(indepWin.__counters.resize.at(-1), { width: 1000, height: 844 });

    // set-decorations on independent UIAbility hits setWindowDecorVisible (not LocalStorage).
    await host.setDecorations(6, false);
    assert.deepEqual(indepWin.__counters.setWindowDecorVisible, [false]);

    // set-bounds-on-display validates target display exists and enforces API 15+.
    await assert.rejects(host.setBoundsOnDisplay(6, 99, 0, 0, 800, 600), /Unknown display 99/);
    await host.setBoundsOnDisplay(6, 1, 2700, 120, 800, 600);
    assert.deepEqual(indepWin.__counters.moveWindowToGlobal.at(-1), {
      x: 2700,
      y: 120,
      displayId: 1,
    });
    assert.deepEqual(indepWin.__counters.resize.at(-1), { width: 800, height: 600 });

    rt.platform.platformState.sdkApiVersion = 14;
    await assert.rejects(host.setBoundsOnDisplay(6, 0, 0, 0, 800, 600), /requires API 15/);
  } finally {
    await host.dispose();
  }
});

test("Combined SSD + CSD delta & partial-axis set-client-limits on Float window", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const { floatWin, host } = await setupFloatFixture(rt, {
    name: "combo",
    windowId: 15,
    nativeId: 215,
    width: 620,
    height: 540,
    windowRect: { left: 0, top: 0, width: 620, height: 540 },
    drawableRect: { left: 10, top: 16, width: 600, height: 524 },
  });
  try {
    // extraWidth = 620 - 600 = 20; extraHeight = 540 - (524 - 74) = 90.
    assert.deepEqual(plainRect((await host.clientRects(15)).clientRect), {
      left: 10,
      top: 90,
      width: 600,
      height: 450,
    });

    // Partial-axis limits: only minWidth & maxHeight nonzero; minHeight=0 -> 1, maxWidth=0 -> 0x7fffffff.
    await host.setClientLimits(15, 300, 0, 0, 600);
    assert.deepEqual(floatWin.__counters.setWindowLimits.at(-1), {
      minWidth: 320,
      minHeight: 1,
      maxWidth: 0x7fffffff,
      maxHeight: 690,
    });
    assert.deepEqual(floatWin.__state.activeLimits, {
      minWidth: 320,
      minHeight: 100,
      maxWidth: 8192,
      maxHeight: 690,
    });

    await host.resizeInner(15, 500, 400);
    assert.deepEqual(floatWin.__counters.resize.at(-1), { width: 520, height: 490 });
  } finally {
    await host.dispose();
  }
});

test("Closing/destroying window rejection, destroyWindow failure rollback, and idempotency", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const { floatWin, wm, host } = await setupFloatFixture(rt, {
    name: "closing",
    windowId: 16,
    nativeId: 216,
  });
  try {
    // Pause destroyWindow mid-flight so entry.destroying === true.
    let rejectDestroy;
    floatWin.destroyWindow = () =>
      new Promise((_resolve, reject) => {
        rejectDestroy = reject;
      });
    const destroyPromise = host.windowCmd("destroy-window", 16);
    await new Promise((r) => setTimeout(r, 10));

    // Concurrent commands targeting closing window 16 MUST fail explicitly.
    await assert.rejects(host.clientRects(16), /is closing/);
    await assert.rejects(host.setDecorations(16, false), /is closing/);

    // Rejecting destroyWindow rolls back entry.destroying so window 16 remains usable!
    rejectDestroy(new Error("platform vetoed destroy"));
    await assert.rejects(destroyPromise, /platform vetoed destroy/);
    assert.equal(wm.isWindowDestroying(16), false);

    assert.equal((await host.clientRects(16)).clientRect.height, 450);

    // Real destroy succeeds, and a second destroy-window on the gone positive ID is idempotent.
    floatWin.destroyWindow = async () => {
      floatWin.__counters.destroyWindow += 1;
    };
    await host.windowCmd("destroy-window", 16);
    assert.equal(floatWin.__counters.destroyWindow, 1);
    assert.equal((await host.windowCmd("destroy-window", 16)).accepted, true);

    // destroy-window(0) must always reject.
    await assert.rejects(
      host.windowCmd("destroy-window", 0),
      /Cannot destroy the main Ability window/,
    );
  } finally {
    await host.dispose();
  }
});

test("WindowPlugin raw window lifecycle: window-stage-destroy & onDispose cleanup + prompt cancel on WINDOW_DESTROYED", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({ nativeId: 101, name: "raw_lc_main" });
  const rawA = createMockWindow({ nativeId: 311, name: "raw_a" });
  const rawB = createMockWindow({ nativeId: 312, name: "raw_b" });
  const stage = createMockWindowStage(mainWin, async (name) => (name === "raw_a" ? rawA : rawB));
  registerMainStage(rt, stage);

  const host = await createHostFixture(rt, { moduleName: "raw_lc_mod", win: mainWin, stage });
  try {
    await host.createRawWindow("raw_a");
    await host.createRawWindow("raw_b", { x: 10, y: 10 });

    // Open a prompt on rawA, then emit OS WINDOW_DESTROYED -> prompt cancels & rawA detaches!
    const promptPromise = host.invoke(
      "show-prompt",
      "ohos.window.PromptRequest",
      "ohos.window.PromptResponse",
      {
        windowId: 311,
        message: "Raw prompt",
        detail: "",
        buttons: ["OK"],
        cancelIndex: 0,
        cancelOnTouchOutside: false,
      },
    );
    await new Promise((r) => setTimeout(r, 10));
    rawA.__emit("windowEvent", rt.platform.window.WindowEventType.WINDOW_DESTROYED);
    await assert.rejects(promptPromise, /cancelled/i);
    assert.equal(rawA.__listeners.get("windowEvent")?.size, 0);
    assert.equal(rawA.__listeners.get("windowRectChange")?.size, 0);
    assert.equal(rawA.__listeners.get("windowStatusChange")?.size, 0);

    // Remaining rawB is destroyed and unsubscribed on clearWindowStage (window-stage-destroy).
    await rt.ability.BridgeHostRegistry.clearWindowStage(host.sessionId, host.moduleName);
    assert.equal(rawB.__counters.destroyWindow, 1);
    assert.equal(rawB.__listeners.get("windowEvent")?.size, 0);
    assert.equal(rawB.__listeners.get("windowRectChange")?.size, 0);
    assert.equal(rawB.__listeners.get("windowStatusChange")?.size, 0);
  } finally {
    await host.dispose();
  }
});

test("menu.ets: unmanaged local-0 component sub-window & main window close/minimize routing", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({ nativeId: 101, name: "menu_route_main" });
  const rawSubWin = createMockWindow({ nativeId: 222, name: "menu_route_unmanaged_sub" });
  const stage = createMockWindowStage(mainWin);
  const wm = rt.ability.WindowManager.getInstance();
  wm.registerUIAbilityStage(0, stage, rt.platform.createMockAbilityContext(), false);

  // Unmanaged sub-window with local targetWindowId=0: minimize & close hit rawSubWin, NOT mainWin or hideAbility.
  const subExec = new rt.menuMod.PredefinedActionExecutor(() => {});
  subExec.setWindow(rawSubWin);
  subExec.setContext(rt.platform.createMockAbilityContext());

  await subExec.execute("minimize", undefined, 0);
  assert.equal(rawSubWin.__counters.minimize, 1);
  assert.equal(mainWin.__counters.minimize, 0);

  await subExec.execute("close", undefined, 0);
  assert.equal(rawSubWin.__counters.destroyWindow, 1);
  assert.equal(rt.platform.platformState.hideAbilityCalls, 0);

  // Main window with targetWindowId=0: close calls hideAbility() (main window is never destroyed).
  const mainExec = new rt.menuMod.PredefinedActionExecutor(() => {});
  mainExec.setWindow(mainWin);
  mainExec.setContext(rt.platform.createMockAbilityContext());
  const hidePromise = mainExec.execute("close", undefined, 0);
  // WindowManager.hideWithRestoreGuard waits for WINDOW_ACTIVE or 50ms fallback.
  mainWin.__emit("windowEvent", rt.platform.window.WindowEventType.WINDOW_ACTIVE);
  await hidePromise;
  assert.equal(rt.platform.platformState.hideAbilityCalls, 1);
  assert.equal(mainWin.__counters.destroyWindow, 0);
});

test("Multi-window WindowPlugin local-0 Float sub-window: all commands operate on Float 12, never main 101", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const { mainWin, floatWin, wm, host } = await setupFloatFixture(rt, {
    name: "mw_all",
    windowId: 12,
    nativeId: 212,
    hostOnFloat: true,
    mainOpts: {
      windowRect: { left: 0, top: 0, width: 1200, height: 800 },
      drawableRect: { left: 0, top: 40, width: 1200, height: 760 },
    },
    windowRect: { left: 50, top: 50, width: 600, height: 524 },
  });
  try {
    // get-client-rects(0) resolves Float 12 by object identity and deducts its 74px titlebar!
    assert.deepEqual(plainRect((await host.clientRects(0)).clientRect), {
      left: 0,
      top: 74,
      width: 600,
      height: 450,
    });

    // set-decoration-flags(0) updates Float 12's LocalStorage instead of rejecting as main window!
    await host.invoke(
      "set-decoration-flags",
      "ohos.window.DecorationFlagsRequest",
      "ohos.window.Acknowledgement",
      { windowId: 0, flags: 0b0101 }, // closable + minimizable, not maximizable/resizable
    );
    assert.equal(wm.getDecorationFlag(12, "closable"), true);
    assert.equal(wm.getDecorationFlag(12, "maximizable"), false);
    assert.equal(wm.getDecorationFlag(12, "minimizable"), true);
    assert.equal(wm.getDecorationFlag(12, "resizable"), false);

    // set-resize-by-drag(0) on Float 12 calls enableDrag (NOT main-window setResizeByDragEnabled)!
    await host.invoke(
      "set-resize-by-drag",
      "ohos.window.DraggableRequest",
      "ohos.window.Acknowledgement",
      {
        windowId: 0,
        enable: true,
      },
    );
    assert.deepEqual(floatWin.__counters.enableDrag, [true]);
    assert.deepEqual(floatWin.__counters.setResizeByDragEnabled, []);
    assert.deepEqual(mainWin.__counters.setResizeByDragEnabled, []);

    // set-background-color(0) hits Float 12 without touching mainWin or setWindowContainerColor!
    await host.invoke(
      "set-background-color",
      "ohos.window.ColorRequest",
      "ohos.window.Acknowledgement",
      {
        windowId: 0,
        color: 0xff112233,
      },
    );
    assert.deepEqual(floatWin.__counters.setWindowBackgroundColor.at(-1), "#ff112233");
    assert.deepEqual(mainWin.__counters.setWindowBackgroundColor, []);

    // set-fullscreen(0) updates Float 12 storage.fullscreen and acts on floatWin!
    await host.setFullscreen(0, true);
    assert.equal(floatWin.__state.loadedStorage.get("fullscreen"), true);
    assert.equal(floatWin.__counters.maximize.length, 1);
    assert.equal(mainWin.__counters.maximize.length, 0);

    await host.setFullscreen(0, false);
    assert.equal(floatWin.__state.loadedStorage.get("fullscreen"), false);

    // maximize / is-maximized / recover / minimize / is-minimized / restore all act on floatWin!
    await host.windowCmd("maximize", 0);
    assert.equal((await host.windowState("is-maximized", 0)).value, true);
    await host.windowCmd("recover", 0);
    await host.windowCmd("minimize", 0);
    assert.equal((await host.windowState("is-minimized", 0)).value, true);
    await host.windowCmd("restore", 0);
    assert.equal(
      floatWin.__counters.restore,
      0,
      "child restore must use showWindow, never restore()",
    );
    assert.equal(mainWin.__counters.maximize.length, 0);
    assert.equal(mainWin.__counters.minimize, 0);
    assert.equal(mainWin.__counters.restore, 0);
  } finally {
    await host.dispose();
  }
});

// ---------------------------------------------------------------------------
// 7. Clean Round 2 Regressions (Real OpenHarmony WMS / Lifecycle / Isolation)
// ---------------------------------------------------------------------------

test("Round 2 #1: Float set-fullscreen skips main-only setTitleAndDockHoverShown and updates LocalStorage CSD visibility", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  // Set mobile-sized default display (width <= 800) while AppStorage declares desktop=true,
  // verifying isDesktop resolves from AppStorage consistently with NativeAbility.setupDesktopFlag().
  rt.platform.platformState.displaysById.set(0, {
    id: 0,
    width: 720,
    height: 1280,
    densityPixels: 2,
    x: 0,
    y: 0,
    getAvailableArea: async () => ({ left: 0, top: 0, width: 720, height: 1280 }),
  });
  globalThis.AppStorage.setOrCreate("__openharmony_ability_is_desktop__", true);

  const { mainWin, floatWin, host } = await setupFloatFixture(rt, {
    name: "r2_fs",
    windowId: 21,
    nativeId: 221,
    width: 600,
    height: 524,
    titleBarPx: 74,
  });
  try {
    // Float fullscreen enter: FakeWindow enforces 1300004 on child setTitleAndDockHoverShown!
    await host.setFullscreen(21, true);
    assert.equal(floatWin.__counters.setTitleAndDockHoverShown.length, 0);
    assert.equal(floatWin.__state.loadedStorage.get("fullscreen"), true);
    assert.deepEqual(floatWin.__counters.maximize, [
      rt.platform.window.MaximizePresentation.ENTER_IMMERSIVE,
    ]);

    // Float fullscreen exit restores bounds and sets storage fullscreen=false without hover call.
    await host.setFullscreen(21, false);
    assert.equal(floatWin.__counters.setTitleAndDockHoverShown.length, 0);
    assert.equal(floatWin.__state.loadedStorage.get("fullscreen"), false);
    assert.equal(floatWin.__counters.recover, 1);

    // Main UIAbility window DOES call setTitleAndDockHoverShown(false/true).
    await host.setFullscreen(0, true);
    assert.deepEqual(mainWin.__counters.setTitleAndDockHoverShown, [
      { titleHover: false, dockHover: false },
    ]);
    await host.setFullscreen(0, false);
    assert.deepEqual(mainWin.__counters.setTitleAndDockHoverShown, [
      { titleHover: false, dockHover: false },
      { titleHover: true, dockHover: true },
    ]);
  } finally {
    await host.dispose();
  }
});

test("Round 2 #2 & #7: create-os-window loads RawWindowPage before decor + 801 fallback + child restore uses showWindow()", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({ nativeId: 101, name: "r2_raw_main" });
  const rawWin = createMockWindow({
    nativeId: 330,
    name: "r2_raw",
    windowRect: { left: 0, top: 0, width: 500, height: 400 },
    drawableRect: { left: 0, top: 0, width: 500, height: 400 },
  });
  const callOrder = [];
  const origLoad = rawWin.loadContentByName.bind(rawWin);
  rawWin.loadContentByName = async (route, storage) => {
    callOrder.push(`load:${route}`);
    return await origLoad(route, storage);
  };
  const origDecor = rawWin.setWindowDecorVisible.bind(rawWin);
  rawWin.setWindowDecorVisible = (visible) => {
    callOrder.push(`decor:${visible}`);
    return origDecor(visible);
  };
  const origShow = rawWin.showWindow.bind(rawWin);
  rawWin.showWindow = async (opts) => {
    callOrder.push("show");
    return await origShow(opts);
  };

  const stage = createMockWindowStage(mainWin, async () => rawWin);
  registerMainStage(rt, stage);
  const host = await createHostFixture(rt, { moduleName: "r2_raw_mod", win: mainWin, stage });
  try {
    const created = await host.createRawWindow("r2_raw", {
      width: 500,
      height: 400,
      x: 10,
      y: 20,
      decorations: true,
    });
    assert.equal(created.windowId, 330);
    assert.equal(stage.__counters.createSubWindowWithOptions.length, 1);
    assert.deepEqual(stage.__counters.createSubWindowWithOptions[0].opts, {
      title: "",
      decorEnabled: true,
      maximizeSupported: true,
    });
    assert.deepEqual(callOrder, ["load:OpenHarmonyRawWindowPage", "decor:true", "show"]);

    // Minimized raw child window restore MUST use showWindow(), never restore() (1300004).
    await host.windowCmd("minimize", 330);
    assert.equal((await host.windowState("is-minimized", 330)).value, true);
    const showsBefore = rawWin.__counters.showWindow.length;
    await host.windowCmd("restore", 330);
    assert.equal(rawWin.__counters.restore, 0);
    assert.equal(rawWin.__counters.showWindow.length, showsBefore + 1);
    assert.equal((await host.windowState("is-minimized", 330)).value, false);

    // Main UIAbility window restore still uses win.restore().
    await host.windowCmd("minimize", 0);
    await host.windowCmd("restore", 0);
    assert.equal(mainWin.__counters.restore, 1);

    // Mobile fallback: createSubWindowWithOptions throws 801 -> falls back to createSubWindow.
    const mobileRawWin = createMockWindow({
      nativeId: 331,
      name: "r2_raw_mobile",
      windowRect: { left: 0, top: 0, width: 400, height: 300 },
      drawableRect: { left: 0, top: 0, width: 400, height: 300 },
      throwOnSetDecorVisible: true, // 801 allowed when decorations: false
    });
    stage.createSubWindowWithOptions = async () => {
      const err = new Error("capability unsupported");
      err.code = 801;
      throw err;
    };
    stage.createSubWindow = async (name) => {
      stage.__counters.createSubWindow.push(name);
      mobileRawWin.__state.isSubWindow = true;
      mobileRawWin.__state.contentLoaded = false;
      return mobileRawWin;
    };
    const mobileCreated = await host.createRawWindow("r2_raw_mobile", { decorations: false });
    assert.equal(mobileCreated.windowId, 331);
    assert.deepEqual(stage.__counters.createSubWindow, ["r2_raw_mobile"]);
    assert.deepEqual(mobileRawWin.__counters.loadContentByName, ["OpenHarmonyRawWindowPage"]);
  } finally {
    await host.dispose();
  }
});

test("Round 2 #3: PromptChoices cancellation while openCustomDialog is pending closes late modal before dispose", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const unhandled = [];
  const onUnhandled = (reason) => unhandled.push(reason);
  process.on("unhandledRejection", onUnhandled);

  try {
    // Case A: cancel while openCustomDialog is pending, then openCustomDialog resolves.
    let resolveOpen;
    let resolveClose;
    const events = [];
    const mainWin = createMockWindow({
      nativeId: 101,
      name: "r2_prompt_main",
      openCustomDialogHook: (content) => {
        const origDispose = content.dispose.bind(content);
        content.dispose = () => {
          events.push("dispose");
          origDispose();
        };
        events.push("open:start");
        return new Promise((resolve) => {
          resolveOpen = () => {
            events.push("open:resolved");
            resolve();
          };
        });
      },
      closeCustomDialogHook: () => {
        events.push("close:start");
        return new Promise((resolve) => {
          resolveClose = () => {
            events.push("close:resolved");
            resolve();
          };
        });
      },
    });
    const stage = createMockWindowStage(mainWin);
    registerMainStage(rt, stage);
    const host = await createHostFixture(rt, { moduleName: "r2_prompt_a", win: mainWin, stage });

    const choicePromise = host.invoke(
      "show-prompt-choice",
      "ohos.window.PromptChoiceRequest",
      "ohos.window.PromptChoiceResponse",
      {
        windowId: 0,
        message: "Proceed?",
        detail: "",
        buttons: ["OK", "Cancel"],
        cancelIndex: 1,
        cancelOnTouchOutside: false,
        checkboxLabel: "Don't ask again",
        checkboxChecked: false,
      },
    );
    await new Promise((r) => setTimeout(r, 10));
    assert.deepEqual(events, ["open:start"]);

    // Detach component while openCustomDialog is still pending -> fires cancel()!
    const detachPromise = rt.ability.BridgeHostRegistry.detachComponent(
      host.sessionId,
      host.moduleName,
      host.owner,
    );
    await assert.rejects(choicePromise, /cancelled|lost its required context/i);

    // Late opening resolves -> MUST trigger closeCustomDialog before content.dispose()!
    resolveOpen();
    await new Promise((r) => setTimeout(r, 10));
    assert.ok(events.includes("close:start"), "late-opened dialog must call closeCustomDialog");
    assert.equal(
      events.includes("dispose"),
      false,
      "content.dispose() must wait until closeCustomDialog settles",
    );

    resolveClose();
    await new Promise((r) => setTimeout(r, 10));
    assert.deepEqual(events, [
      "open:start",
      "open:resolved",
      "close:start",
      "close:resolved",
      "dispose",
    ]);
    await detachPromise;
    await host.dispose();

    // Case B: cancel while openCustomDialog is pending, then openCustomDialog rejects.
    let rejectOpen;
    const eventsB = [];
    const mainWinB = createMockWindow({
      nativeId: 102,
      name: "r2_prompt_main_b",
      openCustomDialogHook: (content) => {
        const origDispose = content.dispose.bind(content);
        content.dispose = () => {
          eventsB.push("dispose");
          origDispose();
        };
        return new Promise((_resolve, reject) => {
          rejectOpen = reject;
        });
      },
      closeCustomDialogHook: () => {
        eventsB.push("close");
      },
    });
    const stageB = createMockWindowStage(mainWinB);
    registerMainStage(rt, stageB);
    const hostB = await createHostFixture(rt, {
      moduleName: "r2_prompt_b",
      win: mainWinB,
      stage: stageB,
    });
    const choicePromiseB = hostB.invoke(
      "show-prompt-choice",
      "ohos.window.PromptChoiceRequest",
      "ohos.window.PromptChoiceResponse",
      {
        windowId: 0,
        message: "Proceed?",
        detail: "",
        buttons: ["OK"],
        cancelIndex: 0,
        cancelOnTouchOutside: false,
        checkboxLabel: "Remember",
        checkboxChecked: false,
      },
    );
    await new Promise((r) => setTimeout(r, 10));
    const detachB = rt.ability.BridgeHostRegistry.detachComponent(
      hostB.sessionId,
      hostB.moduleName,
      hostB.owner,
    );
    await assert.rejects(choicePromiseB, /cancelled|lost its required context/i);
    rejectOpen(new Error("open failed"));
    await new Promise((r) => setTimeout(r, 10));
    assert.deepEqual(
      eventsB,
      ["dispose"],
      "failed open must dispose without calling closeCustomDialog",
    );
    await detachB;
    await hostB.dispose();

    assert.equal(unhandled.length, 0, `unexpected unhandled rejections: ${unhandled.join(", ")}`);
  } finally {
    process.off("unhandledRejection", onUnhandled);
  }
});

test("Round 2 #4, #5, #6, #10: multi-module local-0 isolation for blur, close veto, focus, and windowStatusChange", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({
    nativeId: 101,
    name: "r2_iso_main",
    windowRect: { left: 0, top: 0, width: 1200, height: 800 },
    drawableRect: { left: 0, top: 40, width: 1200, height: 760 },
  });
  const subWin = createMockWindow({
    nativeId: 202,
    name: "r2_iso_sub",
    isSubWindow: true,
    contentLoaded: true,
    windowRect: { left: 100, top: 100, width: 800, height: 600 },
    drawableRect: { left: 0, top: 24, width: 800, height: 576 },
  });
  const floatWin = createMockWindow({
    nativeId: 205,
    name: "r2_iso_float",
    windowRect: { left: 0, top: 0, width: 600, height: 500 },
    drawableRect: { left: 0, top: 0, width: 600, height: 500 },
  });
  rt.platform.platformState.windowsByName.set("r2_iso_main", mainWin);
  rt.platform.platformState.windowsByName.set("r2_iso_sub", subWin);

  const stage = createMockWindowStage(mainWin, async () => floatWin);
  const modA = createMockNativeModule("iso_mod_a", [WINDOW_PLUGIN_DECL]);
  const modB = createMockNativeModule("iso_mod_b", [WINDOW_PLUGIN_DECL]);
  const closeCallsA = [];
  const closeCallsB = [];
  let preventA = false;
  let preventB = true;
  modA.onBridgeSyncEvent = (_pluginId, event, _req, _resp, val) => {
    if (event === "close-requested") {
      closeCallsA.push(val.windowId);
      return { preventClose: preventA };
    }
    return { accepted: true };
  };
  modB.onBridgeSyncEvent = (_pluginId, event, _req, _resp, val) => {
    if (event === "close-requested") {
      closeCallsB.push(val.windowId);
      return { preventClose: preventB };
    }
    return { accepted: true };
  };
  rt.platform.platformState.loadedModules.set("libiso_mod_a.so", modA);
  rt.platform.platformState.loadedModules.set("libiso_mod_b.so", modB);

  const ability = new rt.ability.NativeAbility();
  ability.moduleName = ["iso_mod_a", "iso_mod_b"];
  ability.loadMode = "sync";
  ability.defaultPage = false;
  ability.bridgePlugins = [new rt.ability.LazyPlugin(() => new rt.windowPluginMod.WindowPlugin())];
  ability.onCreate({ abilityName: "EntryAbility", uri: "" }, { launchReason: 0 });
  ability.onWindowStageCreate(stage);
  await ability.enqueueLifecycleOperation("drain-iso", async () => {});
  const sessionId = globalThis.AppStorage.get("bridgeSessionId");

  const xcompA = new rt.defaultXComp.DefaultXComponent();
  xcompA.moduleName = "iso_mod_a";
  xcompA.windowId = 0;
  xcompA.loadMode = "sync";
  xcompA.bridgeSessionId = sessionId;
  xcompA.getUIContext = () => mainWin.__uiContext;
  await xcompA.aboutToAppear();

  const xcompB = new rt.defaultXComp.DefaultXComponent();
  xcompB.moduleName = "iso_mod_b";
  xcompB.windowId = 0;
  xcompB.loadMode = "sync";
  xcompB.bridgeSessionId = sessionId;
  xcompB.getUIContext = () => subWin.__uiContext;
  await xcompB.aboutToAppear();

  // 1. Surface blur isolation: Module B set-blur(0, 20) updates ONLY xcompB, never xcompA or attachments[0].
  await rt.ability.BridgeHostRegistry.invokeAsync(
    sessionId,
    "iso_mod_b",
    "ohos.window",
    "set-blur",
    "ohos.window.BlurRequest",
    "ohos.window.Acknowledgement",
    { windowId: 0, radius: 20 },
    5000,
  );
  assert.equal(xcompB.blurRadius, 20);
  assert.equal(xcompA.blurRadius, 0, "Module B local-0 blur must never affect Module A");
  assert.equal(
    rt.ability.WindowManager.getInstance().getPendingBlur(0),
    0,
    "unmanaged sub-window blur must not pollute attachments key 0",
  );

  // Module A set-blur(0, 12) updates ONLY xcompA, never xcompB.
  await rt.ability.BridgeHostRegistry.invokeAsync(
    sessionId,
    "iso_mod_a",
    "ohos.window",
    "set-blur",
    "ohos.window.BlurRequest",
    "ohos.window.Acknowledgement",
    { windowId: 0, radius: 12 },
    5000,
  );
  assert.equal(xcompA.blurRadius, 12);
  assert.equal(xcompB.blurRadius, 20);

  // 2. Close-interception isolation: main window close must NOT ask Module B (even though preventB=true)!
  const mainWillCloseListeners = mainWin.__savedListeners("windowWillClose");
  assert.equal(mainWillCloseListeners.length, 1);
  assert.equal(await mainWillCloseListeners[0](), false);
  assert.deepEqual(closeCallsA, [0]);
  assert.deepEqual(closeCallsB, [], "main window close must not invoke sub-window Module B");

  // Unmanaged component sub-window 202 windowWillClose invokes ONLY Module B (vetoed!).
  const subWillCloseListeners = subWin.__savedListeners("windowWillClose");
  assert.equal(
    subWillCloseListeners.length,
    1,
    "BridgeHost must subscribe windowWillClose for unmanaged sub-window",
  );
  assert.equal(await subWillCloseListeners[0](), true);
  assert.deepEqual(closeCallsA, [0], "sub-window close must not invoke main Module A");
  assert.deepEqual(closeCallsB, [0]);

  // 3. menu.ets Close honors veto for BOTH unmanaged sub-window 202 and managed Float 25!
  const subExec = new rt.menuMod.PredefinedActionExecutor(() => {});
  subExec.setWindow(subWin);
  subExec.setContext(rt.platform.createMockAbilityContext());
  await subExec.execute("close", undefined, 0);
  assert.equal(
    subWin.__counters.destroyWindow,
    0,
    "menu Close must honor veto on unmanaged sub-window",
  );

  const wm = rt.ability.WindowManager.getInstance();
  await wm.createSubWindow({ name: "r2_iso_float", windowId: 25, width: 600, height: 500 });
  const floatExec = new rt.menuMod.PredefinedActionExecutor(() => {});
  floatExec.setWindow(floatWin);
  floatExec.setContext(rt.platform.createMockAbilityContext());
  // Module B vetoes close -> menu Close must NOT destroy or notify close for Float 25.
  modA.__events.closeRequested.length = 0;
  await floatExec.execute("close", undefined, 25);
  assert.equal(floatWin.__counters.destroyWindow, 0, "menu Close must honor veto on managed Float");
  assert.equal(modA.__events.closeRequested.length, 0);

  // Even when veto is off, closable=false blocks menu Close on managed Float 25.
  preventB = false;
  wm.setDecorationFlags(25, 0b1110); // closable = false
  await floatExec.execute("close", undefined, 25);
  assert.equal(floatWin.__counters.destroyWindow, 0, "menu Close must honor closable=false");

  // 4. Focus & windowStatusChange isolation for local windowId=0.
  modA.__events.focusChanges.length = 0;
  modB.__events.focusChanges.length = 0;
  modA.__events.statusChanges.length = 0;
  modB.__events.statusChanges.length = 0;

  mainWin.__emit("windowEvent", rt.platform.window.WindowEventType.WINDOW_ACTIVE);
  mainWin.__emit("windowEvent", rt.platform.window.WindowEventType.WINDOW_INACTIVE);
  mainWin.__emit("windowStatusChange", rt.platform.window.WindowStatusType.MAXIMIZE);

  assert.deepEqual(modA.__events.focusChanges, [
    { windowId: 0, focused: true },
    { windowId: 0, focused: false },
  ]);
  assert.deepEqual(modB.__events.focusChanges, [], "main window focus must never leak to Module B");
  assert.deepEqual(modA.__events.statusChanges, [
    { windowId: 0, status: rt.platform.window.WindowStatusType.MAXIMIZE },
  ]);
  assert.deepEqual(
    modB.__events.statusChanges,
    [],
    "main window status must never leak to Module B",
  );

  subWin.__emit("windowEvent", rt.platform.window.WindowEventType.WINDOW_ACTIVE);
  subWin.__emit("windowStatusChange", rt.platform.window.WindowStatusType.FULL_SCREEN);
  assert.deepEqual(modB.__events.focusChanges, [{ windowId: 0, focused: true }]);
  assert.deepEqual(modB.__events.statusChanges, [
    { windowId: 0, status: rt.platform.window.WindowStatusType.FULL_SCREEN },
  ]);
  assert.equal(
    modA.__events.focusChanges.length,
    2,
    "sub-window focus must never leak to Module A",
  );
  assert.equal(
    modA.__events.statusChanges.length,
    1,
    "sub-window status must never leak to Module A",
  );

  xcompA.aboutToDisappear();
  xcompB.aboutToDisappear();
  await ability.onDestroy();
});

test("Round 2 #8 & #12: FloatPage live edge resize after resize-inner + cross-DPI + set-resize-by-drag sync + close rollback", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const { floatWin, wm, host } = await setupFloatFixture(rt, {
    name: "r2_fp",
    windowId: 26,
    nativeId: 226,
    width: 600,
    height: 524,
    density: 2,
    titleBarPx: 74,
  });
  try {
    rt.platform.platformState.windowsByName.set("r2_fp_float", floatWin);
    const page = new rt.floatPage.FloatPage();
    page.windowId = 26;
    page.isDesktop = true;
    page.getUIContext = () => floatWin.__uiContext;
    page.aboutToAppear();

    // Programmatic resize-inner grows Float outer size to 700x574.
    await host.resizeInner(26, 700, 500);
    assert.deepEqual(floatWin.__state.windowRect, { left: 100, top: 100, width: 700, height: 574 });

    // Drag right edge by +50vp at 2x DPI -> MUST keep live height 574 (NOT stale 524!).
    page.__triggerRightResizeStart();
    page.__triggerRightResizeUpdate({ offsetX: 50, offsetY: 0 });
    assert.deepEqual(floatWin.__counters.resize.at(-1), { width: 800, height: 574 });

    // Move window to 1.5x display (default display stays 2x!) and drag bottom & corner.
    floatWin.__state.density = 1.5;
    page.__triggerBottomResizeStart();
    page.__triggerBottomResizeUpdate({ offsetX: 0, offsetY: 40 }); // 40vp * 1.5 = +60px -> 634
    assert.deepEqual(floatWin.__counters.resize.at(-1), { width: 800, height: 634 });

    page.__triggerCornerResizeStart();
    page.__triggerCornerResizeUpdate({ offsetX: 20, offsetY: 20 }); // +30px each -> 830x664
    assert.deepEqual(floatWin.__counters.resize.at(-1), { width: 830, height: 664 });

    // set-resize-by-drag syncs Float LocalStorage "resizable".
    await host.invoke(
      "set-resize-by-drag",
      "ohos.window.DraggableRequest",
      "ohos.window.Acknowledgement",
      { windowId: 26, enable: false },
    );
    assert.equal(floatWin.__state.loadedStorage.get("resizable"), false);
    await host.invoke(
      "set-resize-by-drag",
      "ohos.window.DraggableRequest",
      "ohos.window.Acknowledgement",
      { windowId: 26, enable: true },
    );
    assert.equal(floatWin.__state.loadedStorage.get("resizable"), true);

    // FloatPage CSD close rollback when destroyWindow() rejects: window stays registered & usable!
    const origDestroy = floatWin.destroyWindow.bind(floatWin);
    let failedAttempts = 0;
    floatWin.destroyWindow = async () => {
      failedAttempts += 1;
      throw new Error("WMS failed to disconnect child session");
    };
    await page.closeWindow();
    assert.equal(failedAttempts, 1, "first closeWindow must attempt destroyWindow()");
    assert.equal(wm.getWindow(26), floatWin, "failed CSD close must not unregister live window");
    assert.equal(wm.isWindowDestroying(26), false);
    assert.equal(page.isCurrentWindow(), true);
    assert.equal(
      page.closeNotified,
      false,
      "closeNotified must roll back on destroyWindow failure",
    );

    // Subsequent close succeeds cleanly.
    floatWin.destroyWindow = origDestroy;
    await page.closeWindow();
    assert.equal(floatWin.__counters.destroyWindow, 1);
    assert.equal(wm.getWindow(26), undefined);
  } finally {
    await host.dispose();
  }
});

test("Round 2 #9: legacy get-geometry-on-display and get-window-rects allow 0x0 drawable before first paint", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({
    nativeId: 101,
    name: "r2_legacy_zero",
    windowRect: { left: 10, top: 20, width: 800, height: 600 },
    drawableRect: { left: 0, top: 0, width: 0, height: 0 },
  });
  const stage = createMockWindowStage(mainWin);
  registerMainStage(rt, stage);
  const host = await createHostFixture(rt, { moduleName: "r2_legacy_mod", win: mainWin, stage });
  try {
    const readsBeforeGeom = mainWin.__counters.getWindowProperties;
    const geom = await host.displayGeometry(0);
    assert.equal(mainWin.__counters.getWindowProperties - readsBeforeGeom, 1);
    assert.deepEqual(plainRect(geom.bounds), { left: 10, top: 20, width: 800, height: 600 });
    assert.deepEqual(plainRect(geom.contentBounds), { left: 10, top: 20, width: 0, height: 0 });

    const readsBeforeRects = mainWin.__counters.getWindowProperties;
    const rects = await host.windowRects(0);
    assert.equal(mainWin.__counters.getWindowProperties - readsBeforeRects, 1);
    assert.deepEqual(plainRect(rects.windowRect), { left: 10, top: 20, width: 800, height: 600 });
    assert.deepEqual(plainRect(rects.drawableRect), { left: 0, top: 0, width: 0, height: 0 });

    // Strict client-area operations still reject 0x0 unready drawable.
    await assert.rejects(host.clientRects(0), /non-positive dimensions/);
    await assert.rejects(host.resizeInner(0, 600, 400), /non-positive dimensions/);
    await assert.rejects(host.setClientLimits(0, 200, 200), /non-positive dimensions/);

    // Transient containment mismatch during resize: legacy get-window-rects succeeds, strict fails.
    mainWin.__state.windowRect = { left: 0, top: 0, width: 500, height: 400 };
    mainWin.__state.drawableRect = { left: 0, top: 40, width: 600, height: 500 };
    const transient = await host.windowRects(0);
    assert.equal(transient.windowRect.width, 500);
    assert.equal(transient.drawableRect.width, 600);
    await assert.rejects(host.clientRects(0), /extends outside windowRect/);
  } finally {
    await host.dispose();
  }
});

test("Round 2 #11: BridgeHost.invalidateWindowStage synchronously invalidates ui-context calls and component listeners", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  let releasePendingResize;
  const mainWin = createMockWindow({
    nativeId: 101,
    name: "r2_inv_main",
    windowRect: { left: 0, top: 0, width: 800, height: 600 },
    drawableRect: { left: 0, top: 40, width: 800, height: 560 },
  });
  mainWin.resize = () =>
    new Promise((resolve) => {
      releasePendingResize = resolve;
    });
  const stage = createMockWindowStage(mainWin);
  registerMainStage(rt, stage);
  const host = await createHostFixture(rt, { moduleName: "r2_inv_mod", win: mainWin, stage });
  try {
    const savedRectListeners = mainWin.__savedListeners("windowRectChange");
    assert.equal(savedRectListeners.length, 1);

    const pendingCall = host.invoke(
      "resize",
      "ohos.window.ResizeRequest",
      "ohos.window.Acknowledgement",
      { windowId: 0, width: 900, height: 700 },
    );
    await new Promise((r) => setTimeout(r, 10));

    // Synchronously invalidate WindowStage (as NativeAbility.onWindowStageDestroy does) BEFORE clearWindowStage runs!
    rt.ability.BridgeHostRegistry.invalidateWindowStage(host.sessionId, host.moduleName);

    // 1. Pending ui-context call is cancelled immediately!
    await assert.rejects(pendingCall, /lost its required context|cancelled/i);
    releasePendingResize();

    // 2. Component window listeners were synchronously detached and saved callbacks are dead.
    assert.equal(mainWin.__listeners.get("windowRectChange")?.size ?? 0, 0);
    host.mod.__events.rectChanges.length = 0;
    savedRectListeners[0]({
      reason: rt.platform.window.RectChangeReason.MOVE,
      rect: { left: 0, top: 0, width: 800, height: 600 },
    });
    assert.equal(host.mod.__events.rectChanges.length, 0);

    // 3. Queued clearWindowStage still delivers ui-context-destroy BEFORE window-stage-destroy.
    host.mod.__events.bridgeLifecycles.length = 0;
    await rt.ability.BridgeHostRegistry.clearWindowStage(host.sessionId, host.moduleName);
    assert.deepEqual(host.mod.__events.bridgeLifecycles, ["ui-context-destroy"]);
  } finally {
    await host.dispose();
  }
});

test("Round 2 #13, #14, #15, #16, #17: indep decor, preMaximize recovery, API<14 maximize, single 801 seed, cold-B RECOVER", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  // 1. Independent UIAbility decorations: false applies setWindowDecorVisible(false) after loadContentByName (and tolerates 801).
  const mainWin = createMockWindow({
    nativeId: 101,
    name: "r2_misc_main",
    windowRect: { left: 0, top: 0, width: 1000, height: 800 },
    drawableRect: { left: 0, top: 40, width: 1000, height: 760 },
  });
  const indepWin = createMockWindow({
    nativeId: 230,
    name: "r2_misc_indep",
    contentLoaded: false,
    windowRect: { left: 0, top: 0, width: 800, height: 600 },
    drawableRect: { left: 0, top: 0, width: 800, height: 600 },
  });
  const mainStage = createMockWindowStage(mainWin);
  const indepStage = createMockWindowStage(indepWin);
  const wm = registerMainStage(rt, mainStage);
  wm.setIndependentWindowAbility("SecondaryWindowAbility");
  rt.platform.platformState.startAbilityHook = async (want) => {
    const wid = want.parameters["openharmony.ability.windowId"];
    await wm.attachAbilityWindow(wid, indepStage, rt.platform.createMockAbilityContext());
  };
  await wm.createSubWindow({
    name: "r2_misc_indep",
    windowId: 30,
    nativeModuleName: "indep_mod_30",
    independent: true,
    decorations: false,
    width: 800,
    height: 600,
  });
  assert.deepEqual(indepWin.__counters.setWindowDecorVisible, [false]);
  assert.equal(indepWin.__state.loadedStorage.get("decorations"), false);

  // Mobile 801 on independent UIAbility decorations does not fail creation.
  const indepWinMobile = createMockWindow({
    nativeId: 231,
    name: "r2_misc_indep_m",
    contentLoaded: false,
    throwOnSetDecorVisible: true,
  });
  const indepStageMobile = createMockWindowStage(indepWinMobile);
  rt.platform.platformState.startAbilityHook = async (want) => {
    const wid = want.parameters["openharmony.ability.windowId"];
    await wm.attachAbilityWindow(wid, indepStageMobile, rt.platform.createMockAbilityContext());
  };
  await wm.createSubWindow({
    name: "r2_misc_indep_m",
    windowId: 31,
    nativeModuleName: "indep_mod_31",
    independent: true,
    decorations: false,
    width: 800,
    height: 600,
  });
  assert.equal(wm.getWindow(31), indepWinMobile);

  // 2. External RECOVER clears preMaximizeRects; programmatic recover preserves local snapshot across sync RECOVER.
  const floatWin = createMockWindow({
    nativeId: 232,
    name: "r2_premax_float",
    windowRect: { left: 50, top: 60, width: 600, height: 500 },
    drawableRect: { left: 0, top: 0, width: 600, height: 500 },
  });
  const floatStage = createMockWindowStage(mainWin, async () => floatWin);
  wm.registerUIAbilityStage(0, floatStage, rt.platform.createMockAbilityContext(), false);
  await wm.createSubWindow({
    name: "r2_premax_float",
    windowId: 32,
    x: 50,
    y: 60,
    width: 600,
    height: 500,
  });
  const host = await createHostFixture(rt, {
    moduleName: "r2_premax_mod",
    win: mainWin,
    stage: floatStage,
  });
  try {
    // Maximize from position A (50, 60), then external gesture RECOVER -> clears preMaximizeRects!
    await host.windowCmd("maximize", 32);
    floatWin.__state.status = rt.platform.window.WindowStatusType.FLOATING;
    floatWin.__emit("windowRectChange", {
      reason: rt.platform.window.RectChangeReason.RECOVER,
      rect: { left: 50, top: 60, width: 600, height: 500 },
    });
    // Move to position B (300, 220), maximize again; a failed recover() must preserve the snapshot,
    // and the next programmatic recover (even with sync RECOVER fired inside recover()) restores B!
    floatWin.__state.windowRect = { left: 300, top: 220, width: 600, height: 500 };
    await host.windowCmd("maximize", 32);
    const origRecover = floatWin.recover.bind(floatWin);
    floatWin.recover = async () => {
      throw new Error("transient WMS recover error");
    };
    await assert.rejects(host.windowCmd("recover", 32), /transient WMS recover error/);
    floatWin.recover = async () => {
      await origRecover();
      floatWin.__emit("windowRectChange", {
        reason: rt.platform.window.RectChangeReason.RECOVER,
        rect: { left: 1900, top: 0, width: 600, height: 500 },
      });
    };
    await host.windowCmd("recover", 32);
    assert.deepEqual(
      floatWin.__counters.moveWindowTo.at(-1),
      { x: 300, y: 220 },
      "programmatic recover must restore position B (not stale A) even if sync RECOVER fires",
    );

    // 3. API < 14 FULL_SCREEN is-maximized vs immersive fullscreen.
    rt.platform.platformState.targetVersion = 12;
    floatWin.__state.status = rt.platform.window.WindowStatusType.FULL_SCREEN;
    assert.equal(
      (await host.windowState("is-maximized", 32)).value,
      true,
      "API < 14 normal maximize reports FULL_SCREEN and must be treated as maximized",
    );
    assert.equal(wm.isMaximized(32), true);

    // Entering immersive fullscreen from API < 14 maximized state captures previous.maximized=true,
    // and while in immersive fullscreen is-maximized returns false!
    floatWin.maximize = async (presentation) => {
      floatWin.__counters.maximize.push(presentation);
      floatWin.__state.status = rt.platform.window.WindowStatusType.FULL_SCREEN;
    };
    await host.setFullscreen(32, true);
    assert.equal(
      (await host.windowState("is-maximized", 32)).value,
      false,
      "immersive fullscreen must NOT report is-maximized=true",
    );
    await host.setFullscreen(32, false);
    assert.equal(
      floatWin.__counters.maximize.at(-1),
      rt.platform.window.MaximizePresentation.EXIT_IMMERSIVE,
      "exiting fullscreen must restore prior API<14 maximized state",
    );
  } finally {
    await host.dispose();
  }

  // 4. Single initial snapshot when component windowRectChange throws 801 during NativeAbility content load.
  resetFreshEnv(rt);
  const seedWin = createMockWindow({
    nativeId: 101,
    name: "r2_seed_801",
    windowRect: { left: 0, top: 0, width: 1000, height: 800 },
    drawableRect: { left: 0, top: 40, width: 1000, height: 760 },
  });
  const seedStage = createMockWindowStage(seedWin);
  rt.platform.platformState.windowsByName.set("r2_seed_801", seedWin);
  const seedMod = createMockNativeModule("r2_seed_mod", [WINDOW_PLUGIN_DECL]);
  rt.platform.platformState.loadedModules.set("libr2_seed_mod.so", seedMod);
  const seedAbility = new rt.ability.NativeAbility();
  seedAbility.moduleName = "r2_seed_mod";
  seedAbility.loadMode = "sync";
  seedAbility.defaultPage = false;
  seedAbility.bridgePlugins = [
    new rt.ability.LazyPlugin(() => new rt.windowPluginMod.WindowPlugin()),
  ];
  let seedXcomp;
  seedAbility.loadWindowStageContent = async () => {
    const sid = globalThis.AppStorage.get("bridgeSessionId");
    seedWin.__state.throwOnOnChannels.add("windowRectChange");
    seedXcomp = new rt.defaultXComp.DefaultXComponent();
    seedXcomp.moduleName = "r2_seed_mod";
    seedXcomp.windowId = 0;
    seedXcomp.loadMode = "sync";
    seedXcomp.bridgeSessionId = sid;
    seedXcomp.getUIContext = () => seedWin.__uiContext;
    await seedXcomp.aboutToAppear();
    seedWin.__state.throwOnOnChannels.clear();
  };
  seedAbility.onCreate({ abilityName: "EntryAbility", uri: "" }, { launchReason: 0 });
  seedAbility.onWindowStageCreate(seedStage);
  await seedAbility.enqueueLifecycleOperation("drain-seed", async () => {});
  assert.equal(
    seedMod.__events.rectChanges.length,
    1,
    "bound component with failed windowRectChange listener must still get strictly 1 initial snapshot",
  );
  // Subsequent real WMS windowRectChange still falls back via NativeAbility!
  seedWin.__emit("windowRectChange", {
    reason: rt.platform.window.RectChangeReason.MOVE,
    rect: { left: 0, top: 0, width: 1000, height: 800 },
  });
  assert.equal(seedMod.__events.rectChanges.length, 2);
  seedXcomp.aboutToDisappear();
  await seedAbility.onDestroy();

  // 5. Cold unregistered window B RECOVER while window A has a registered menu: strictly 1 getWindowProperties() read!
  resetFreshEnv(rt);
  const winA = createMockWindow({ nativeId: 501, name: "r2_cold_a" });
  const winB = createMockWindow({
    nativeId: 502,
    name: "r2_cold_b",
    isSubWindow: true,
    contentLoaded: true,
    windowRect: { left: 0, top: 0, width: 700, height: 500 },
    drawableRect: { left: 0, top: 0, width: 700, height: 500 },
  });
  const unregA = rt.ability.registerWindowMenuBar(
    winA,
    globalThis.wrapBuilder(() => {}),
    { onKeyPreIme: () => false, onMenubarVisibility() {}, onMenuShown() {} },
    0,
  );
  const coldStage = createMockWindowStage(winA);
  registerMainStage(rt, coldStage);
  const hostB = await createHostFixture(rt, {
    moduleName: "r2_cold_b_mod",
    win: winB,
    stage: coldStage,
  });
  try {
    const readsBefore = winB.__counters.getWindowProperties;
    winB.__emit("windowRectChange", {
      reason: rt.platform.window.RectChangeReason.RECOVER,
      rect: { left: 0, top: 0, width: 700, height: 500 },
    });
    assert.equal(
      winB.__counters.getWindowProperties - readsBefore,
      1,
      "cold unregistered window B RECOVER must do strictly 1 getWindowProperties() read even when window A has a menu",
    );
  } finally {
    unregA();
    await hostB.dispose();
  }
});

test("Round 3 §1.1: multi-Ability main-window ownership, owner-safe listeners, callback Sets, and stage promotion", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const winA = createMockWindow({ nativeId: 601, name: "r3_multi_a" });
  const winB = createMockWindow({ nativeId: 602, name: "r3_multi_b" });
  const winC = createMockWindow({ nativeId: 603, name: "r3_multi_c" });
  const mountOne = async (name, win) => {
    const stage = createMockWindowStage(win);
    rt.platform.platformState.windowsByName.set(win.__state.name, win);
    const mod = createMockNativeModule(name, [WINDOW_PLUGIN_DECL]);
    rt.platform.platformState.loadedModules.set(`lib${name}.so`, mod);
    const ability = new rt.ability.NativeAbility();
    ability.moduleName = name;
    ability.loadMode = "sync";
    ability.defaultPage = false;
    ability.bridgePlugins = [
      new rt.ability.LazyPlugin(() => new rt.windowPluginMod.WindowPlugin()),
    ];
    let xcomp;
    ability.loadWindowStageContent = async () => {
      const sid = globalThis.AppStorage.get("bridgeSessionId");
      xcomp = new rt.defaultXComp.DefaultXComponent();
      xcomp.moduleName = name;
      xcomp.windowId = 0;
      xcomp.loadMode = "sync";
      xcomp.bridgeSessionId = sid;
      xcomp.getUIContext = () => win.__uiContext;
      await xcomp.aboutToAppear();
    };
    ability.onCreate({ abilityName: name, uri: "" }, { launchReason: 0 });
    ability.onWindowStageCreate(stage);
    await ability.enqueueLifecycleOperation("drain", async () => {});
    const sid = xcomp.bridgeSessionId;
    return { ability, xcomp, mod, stage, sid };
  };

  const a = await mountOne("r3_ab_a", winA);
  const b = await mountOne("r3_ab_b", winB);
  const wm = rt.ability.WindowManager.getInstance();

  // Both Ability main windows remain classified as UIAbility windows even after B overwrites wid=0.
  assert.equal(wm.isUIAbilityWindow(winA), true);
  assert.equal(wm.isUIAbilityWindow(winB), true);

  // Each Ability intercepts its own main window's windowWillClose independently.
  const closeCallsA = [];
  const closeCallsB = [];
  a.mod.onBridgeSyncEvent = (_pluginId, event, _req, _resp, val) => {
    if (event === "close-requested") {
      closeCallsA.push(val.windowId);
      return { preventClose: true };
    }
    return { accepted: true };
  };
  b.mod.onBridgeSyncEvent = (_pluginId, event, _req, _resp, val) => {
    if (event === "close-requested") {
      closeCallsB.push(val.windowId);
      return { preventClose: false };
    }
    return { accepted: true };
  };
  const aClose = winA.__savedListeners("windowWillClose");
  const bClose = winB.__savedListeners("windowWillClose");
  assert.equal(aClose.length, 1);
  assert.equal(bClose.length, 1);
  assert.equal(await aClose[0](), true);
  assert.equal(await bClose[0](), false);
  assert.deepEqual(closeCallsA, [0]);
  assert.deepEqual(closeCallsB, [0]);

  // menu.ets closeWindow on Ability A calls Ability A's context.hideAbility(), never winA.destroyWindow().
  let aCtxHideCalls = 0;
  const execA = new rt.menuMod.PredefinedActionExecutor(() => {});
  execA.setWindow(winA);
  execA.setContext({
    ...rt.platform.createMockAbilityContext(),
    async hideAbility() {
      aCtxHideCalls += 1;
    },
  });
  await execA.execute("close", undefined, 0);
  assert.equal(aCtxHideCalls, 1);
  assert.equal(winA.__counters.destroyWindow, 0);

  // WindowPlugin on Ability A treats winA as a UIAbility main window (setResizeByDragEnabled, containerColor, restore).
  await rt.ability.BridgeHostRegistry.invokeAsync(
    a.sid,
    "r3_ab_a",
    "ohos.window",
    "set-resize-by-drag",
    "ohos.window.DraggableRequest",
    "ohos.window.Acknowledgement",
    { windowId: 0, enable: false },
    5000,
  );
  assert.deepEqual(winA.__counters.setResizeByDragEnabled, [false]);
  assert.deepEqual(winA.__counters.enableDrag, []);
  await rt.ability.BridgeHostRegistry.invokeAsync(
    a.sid,
    "r3_ab_a",
    "ohos.window",
    "set-background-color",
    "ohos.window.ColorRequest",
    "ohos.window.Acknowledgement",
    { windowId: 0, color: 0x80112233 },
    5000,
  );
  assert.equal(winA.__counters.setWindowContainerColor.length, 1);
  winA.__state.status = rt.platform.window.WindowStatusType.MINIMIZE;
  await rt.ability.BridgeHostRegistry.invokeAsync(
    a.sid,
    "r3_ab_a",
    "ohos.window",
    "show",
    "ohos.window.WindowIdRequest",
    "ohos.window.Acknowledgement",
    { windowId: 0 },
    5000,
  );
  assert.equal(winA.__counters.restore, 1);

  // Tearing down Ability A detaches ONLY A's listeners and callbacks; B stays fully functional.
  a.xcomp.aboutToDisappear();
  a.ability.onWindowStageDestroy();
  await a.ability.onDestroy();
  assert.equal(winA.__savedListeners("windowWillClose").length, 0);
  assert.equal(winB.__savedListeners("windowWillClose").length, 1);
  assert.equal(wm.isUIAbilityWindow(winA), false);
  assert.equal(wm.isUIAbilityWindow(winB), true);
  wm.notifyWindowStatusChange(42, rt.platform.window.WindowStatusType.MAXIMIZE);
  assert.ok(
    b.mod.__events.statusChanges.some((e) => e.windowId === 42),
    "Ability B WindowManager callbacks must survive Ability A teardown",
  );

  // Tearing down newer Ability C while B survives promotes B back into getWindow(0).
  const c = await mountOne("r3_ab_c", winC);
  assert.equal(wm.getWindow(0), winC);
  c.xcomp.aboutToDisappear();
  c.ability.onWindowStageDestroy();
  await c.ability.onDestroy();
  assert.equal(wm.getWindow(0), winB);
  assert.equal(wm.isUIAbilityWindow(winB), true);
  assert.equal(wm.isUIAbilityWindow(winC), false);

  b.xcomp.aboutToDisappear();
  b.ability.onWindowStageDestroy();
  await b.ability.onDestroy();
  assert.equal(wm.getWindow(0), undefined);
});

test("Round 3 §1.2 & §2.4 #11: raw OS window decor-toggle, API 19+ maximize, 1300002 fallback, and windowWillClose", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({ nativeId: 101, name: "r3_raw_main" });
  const rawWin = createMockWindow({
    nativeId: 350,
    name: "r3_raw_cap",
    windowRect: { left: 10, top: 20, width: 500, height: 400 },
    drawableRect: { left: 0, top: 0, width: 500, height: 400 },
  });
  const stage = createMockWindowStage(mainWin, async () => rawWin);
  registerMainStage(rt, stage);
  const host = await createHostFixture(rt, { moduleName: "r3_raw_cap_mod", win: mainWin, stage });
  try {
    // Create initially undecorated on API 26: decorEnabled:true + maximizeSupported:true, then hide decor.
    const created = await host.createRawWindow("r3_raw_cap", { decorations: false });
    assert.equal(created.windowId, 350);
    assert.deepEqual(stage.__counters.createSubWindowWithOptions[0].opts, {
      title: "",
      decorEnabled: true,
      maximizeSupported: true,
    });
    assert.deepEqual(rawWin.__counters.setWindowDecorVisible, [false]);

    // Later set-decorations(350, true) succeeds because container-modal decorEnabled was true!
    await host.setDecorations(350, true);
    assert.deepEqual(rawWin.__counters.setWindowDecorVisible, [false, true]);

    // API 19+ maximize & desktop fullscreen succeed because maximizeSupported was true!
    await host.windowCmd("maximize", 350);
    await host.setFullscreen(350, true);
    await host.setFullscreen(350, false);
    assert.ok(rawWin.__counters.maximize.length >= 2);

    // §2.4 P2 #11: raw OS window intercepts windowWillClose on API 15+ and detaches on destroy.
    const willClose = rawWin.__savedListeners("windowWillClose");
    assert.equal(willClose.length, 1);
    const rawCloseCalls = [];
    let preventRawClose = true;
    host.mod.onBridgeSyncEvent = (_pluginId, event, _req, _resp, val) => {
      if (event === "close-requested") {
        rawCloseCalls.push(val.windowId);
        return { preventClose: preventRawClose };
      }
      return { accepted: true };
    };
    assert.equal(await willClose[0](), true);
    assert.deepEqual(rawCloseCalls, [350]);
    preventRawClose = false;
    assert.equal(await willClose[0](), false);
    await host.windowCmd("destroy-window", 350);
    assert.equal(rawWin.__savedListeners("windowWillClose").length, 0);

    // 1300002 from createSubWindowWithOptions falls back to createSubWindow.
    const fallbackWin = createMockWindow({
      nativeId: 351,
      name: "r3_raw_1300002",
      throwOnSetDecorVisible: true,
    });
    stage.createSubWindowWithOptions = async () => {
      const err = new Error("WM_ERROR_STATE_ABNORMALLY");
      err.code = 1300002;
      throw err;
    };
    stage.createSubWindow = async (name) => {
      stage.__counters.createSubWindow.push(name);
      fallbackWin.__state.isSubWindow = true;
      fallbackWin.__state.contentLoaded = false;
      fallbackWin.__state.decorEnabled = false;
      fallbackWin.__state.maximizeSupported = false;
      return fallbackWin;
    };
    const fb = await host.createRawWindow("r3_raw_1300002", { decorations: false });
    assert.equal(fb.windowId, 351);
    assert.deepEqual(stage.__counters.createSubWindow, ["r3_raw_1300002"]);
  } finally {
    await host.dispose();
  }
});

test("Round 3 §1.3 & §1.4: WindowStage destruction during getMainWindow & post-await cancellation in fullscreen/focus/recover", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  // §1.3: stage destroyed while windowStage.getMainWindow() is pending must abort before registerDisplayListeners / loadWindowStageContent.
  const win = createMockWindow({ nativeId: 610, name: "r3_stage_cancel" });
  let resolveMainWin;
  let signalMainWinCalled;
  const mainWinCalled = new Promise((resolve) => {
    signalMainWinCalled = resolve;
  });
  const stage = createMockWindowStage(win);
  stage.getMainWindow = () =>
    new Promise((resolve) => {
      resolveMainWin = () => resolve(win);
      signalMainWinCalled();
    });
  const mod = createMockNativeModule("r3_cancel_mod", []);
  rt.platform.platformState.loadedModules.set("libr3_cancel_mod.so", mod);
  const ability = new rt.ability.NativeAbility();
  ability.moduleName = "r3_cancel_mod";
  ability.loadMode = "sync";
  ability.defaultPage = false;
  let loadContentCalls = 0;
  ability.loadWindowStageContent = async () => {
    loadContentCalls += 1;
  };
  ability.onCreate({ abilityName: "r3_cancel_mod", uri: "" }, { launchReason: 0 });
  ability.onWindowStageCreate(stage);
  await mainWinCalled;
  ability.onWindowStageDestroy();
  resolveMainWin();
  await ability.enqueueLifecycleOperation("drain-cancel", async () => {});
  assert.equal(loadContentCalls, 0, "loadWindowStageContent must not run after stage destroy");
  assert.equal(
    rt.platform.platformState.displayListeners.get("add")?.size ?? 0,
    0,
    "display listeners must not stay registered after cancelled stage create",
  );
  await ability.onDestroy();

  // §1.4: post-await cancellation checks in set-fullscreen (enter & exit), focus, and recover.
  resetFreshEnv(rt);
  const mainWin = createMockWindow({
    nativeId: 620,
    name: "r3_p14_main",
    windowRect: { left: 100, top: 80, width: 800, height: 600 },
    drawableRect: { left: 0, top: 40, width: 800, height: 560 },
  });
  const floatWin = createMockWindow({
    nativeId: 621,
    name: "r3_p14_float",
    windowRect: { left: 50, top: 60, width: 600, height: 500 },
    drawableRect: { left: 0, top: 0, width: 600, height: 500 },
  });
  const p14Stage = createMockWindowStage(mainWin, async () => floatWin);
  const wm = registerMainStage(rt, p14Stage);
  await wm.createSubWindow({
    name: "r3_p14_float",
    windowId: 14,
    x: 50,
    y: 60,
    width: 600,
    height: 500,
  });
  let menuVisCalls = 0;
  rt.ability.setMenuBarPort({
    onKeyPreIme: () => false,
    onMenubarVisibility() {
      menuVisCalls += 1;
    },
    onMenuShown() {},
  });

  // 1) Cancel mid set-fullscreen(0, true) during maximize(): skips setTitleAndDockHoverShown & menuPort, records restore state.
  let host = await createHostFixture(rt, { moduleName: "r3_p14_a", win: mainWin, stage: p14Stage });
  const origMax = mainWin.maximize.bind(mainWin);
  mainWin.maximize = async (p) => {
    await origMax(p);
    rt.ability.BridgeHostRegistry.invalidateWindowStage(host.sessionId, host.moduleName);
  };
  await assert.rejects(
    host.setFullscreen(0, true),
    /no longer active|cancelled|lost its required context/i,
  );
  await new Promise((r) => setTimeout(r, 5));
  assert.equal(mainWin.__counters.setTitleAndDockHoverShown.length, 0);
  assert.equal(menuVisCalls, 0);
  assert.equal(wm.isWindowMaximized(mainWin), true); // status is MAXIMIZE (not FULL_SCREEN)
  mainWin.maximize = origMax;
  await host.dispose();

  // 2) Cancel mid set-fullscreen(0, false) during recover(): skips resize/moveWindowTo/setTitleAndDockHoverShown & clears restore state.
  host = await createHostFixture(rt, { moduleName: "r3_p14_b", win: mainWin, stage: p14Stage });
  const origRec = mainWin.recover.bind(mainWin);
  mainWin.recover = async () => {
    await origRec();
    rt.ability.BridgeHostRegistry.invalidateWindowStage(host.sessionId, host.moduleName);
  };
  await assert.rejects(
    host.setFullscreen(0, false),
    /no longer active|cancelled|lost its required context/i,
  );
  await new Promise((r) => setTimeout(r, 5));
  assert.equal(mainWin.__counters.resize.length, 0);
  assert.equal(mainWin.__counters.moveWindowTo.length, 0);
  assert.equal(mainWin.__counters.setTitleAndDockHoverShown.length, 0);
  mainWin.recover = origRec;
  await host.dispose();

  // 3) Cancel mid focus(0) during restore(): skips shiftAppWindowFocus.
  host = await createHostFixture(rt, { moduleName: "r3_p14_c", win: mainWin, stage: p14Stage });
  wm.setUserInteractedWindow(14);
  mainWin.__state.status = rt.platform.window.WindowStatusType.MINIMIZE;
  const origRestore = mainWin.restore.bind(mainWin);
  mainWin.restore = async () => {
    await origRestore();
    rt.ability.BridgeHostRegistry.invalidateWindowStage(host.sessionId, host.moduleName);
  };
  await assert.rejects(
    host.windowCmd("focus", 0),
    /no longer active|cancelled|lost its required context/i,
  );
  await new Promise((r) => setTimeout(r, 5));
  assert.equal(rt.platform.platformState.shiftAppWindowFocusCalls.length, 0);
  mainWin.restore = origRestore;
  await host.dispose();

  // 4) Cancel mid recover(14) during floatWin.recover(): skips restorePreMaximizeRect moveWindowTo.
  host = await createHostFixture(rt, { moduleName: "r3_p14_d", win: mainWin, stage: p14Stage });
  await host.windowCmd("maximize", 14);
  const movesBefore = floatWin.__counters.moveWindowTo.length;
  const origFloatRec = floatWin.recover.bind(floatWin);
  floatWin.recover = async () => {
    await origFloatRec();
    rt.ability.BridgeHostRegistry.invalidateWindowStage(host.sessionId, host.moduleName);
  };
  await assert.rejects(
    host.windowCmd("recover", 14),
    /no longer active|cancelled|lost its required context/i,
  );
  await new Promise((r) => setTimeout(r, 5));
  assert.equal(floatWin.__counters.moveWindowTo.length, movesBefore);
  floatWin.recover = origFloatRec;
  await host.dispose();
});

test("Round 3 §1.5: raw OS window takes precedence over colliding deferred managed window ID", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({ nativeId: 101, name: "r3_raw_prec_main" });
  const rawWin = createMockWindow({
    nativeId: 340,
    name: "r3_raw_340",
    windowRect: { left: 10, top: 20, width: 500, height: 400 },
    drawableRect: { left: 0, top: 0, width: 500, height: 400 },
  });
  const stage = createMockWindowStage(mainWin, async () => rawWin);
  const wm = registerMainStage(rt, stage);
  wm.setIndependentWindowAbility("SecondaryWindowAbility");

  // Start a deferred managed Ability window with windowId=340 and register a fake managed root on 340.
  const deferredPromise = wm.createSubWindow({
    name: "deferred_340",
    windowId: 340,
    nativeModuleName: "def_mod_340",
    independent: true,
    show: false,
  });
  assert.equal(wm.isWindowCreationDeferred(340), true);
  let managedRootRead = false;
  wm.registerComponentRoot(340, {
    getPositionToWindowWithTransform: () => {
      managedRootRead = true;
      return { x: 0, y: 0 };
    },
    getMeasuredSize: () => ({ width: 100, height: 100 }),
  });

  const host = await createHostFixture(rt, { moduleName: "r3_prec_mod", win: mainWin, stage });
  try {
    const created = await host.createRawWindow("r3_raw_340", { width: 500, height: 400 });
    assert.equal(created.windowId, 340);

    await host.invoke(
      "set-background-color",
      "ohos.window.ColorRequest",
      "ohos.window.Acknowledgement",
      {
        windowId: 340,
        color: 0xff112233,
      },
    );
    await host.invoke("move-to", "ohos.window.MoveRequest", "ohos.window.Acknowledgement", {
      windowId: 340,
      x: 40,
      y: 50,
    });
    await host.invoke("resize", "ohos.window.ResizeRequest", "ohos.window.Acknowledgement", {
      windowId: 340,
      width: 640,
      height: 480,
    });
    await host.invoke(
      "set-bounds-on-display",
      "ohos.window.DisplayBoundsRequest",
      "ohos.window.Acknowledgement",
      { windowId: 340, displayId: 0, x: 45, y: 55, width: 650, height: 490 },
    );
    await host.displayGeometry(340);
    await host.windowCmd("focus", 340);
    await host.windowCmd("show", 340);
    await host.windowCmd("restore", 340);

    assert.equal(
      managedRootRead,
      false,
      "raw get-geometry-on-display must not use managed component root",
    );
    assert.equal(rawWin.__counters.setWindowBackgroundColor.at(-1), "#ff112233");
    assert.deepEqual(rawWin.__counters.moveWindowTo.at(-1), { x: 40, y: 50 });
    assert.deepEqual(rawWin.__counters.resize.at(-1), { width: 650, height: 490 });
    assert.equal(
      wm.isWindowCreationDeferred(340),
      true,
      "deferred managed 340 must remain untouched",
    );
    assert.equal(rt.platform.platformState.startAbilityCalls.length, 0);

    await host.windowCmd("destroy-window", 340);
    assert.equal(rawWin.__counters.destroyWindow, 1);
    assert.equal(
      wm.isWindowCreationDeferred(340),
      true,
      "raw destroy-window must not cancel deferred 340",
    );
  } finally {
    wm.cancelDeferredWindowCreation(340);
    await deferredPromise;
    await host.dispose();
  }
});

test("Round 3 §2.1–§2.4: phone maximize gate, single-read/fault-isolated RECOVER, CSD set-title, concurrent destroy dedup, FloatPage isCurrentWindow", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  // §2.1: phone FULL_SCREEN is NOT maximized; MAXIMIZE is maximized; desktop API<14 FULL_SCREEN is maximized.
  rt.platform.platformState.targetVersion = 12;
  const phoneWin = createMockWindow({ nativeId: 701, name: "r3_phone" });
  const wm = rt.ability.WindowManager.getInstance();
  rt.platform.platformState.deviceType = "phone";
  globalThis.AppStorage.setOrCreate("__openharmony_ability_is_desktop__", false);
  phoneWin.__state.status = rt.platform.window.WindowStatusType.FULL_SCREEN;
  assert.equal(wm.isWindowMaximized(phoneWin), false);
  phoneWin.__state.status = rt.platform.window.WindowStatusType.MAXIMIZE;
  assert.equal(wm.isWindowMaximized(phoneWin), true);
  rt.platform.platformState.deviceType = "2in1";
  globalThis.AppStorage.setOrCreate("__openharmony_ability_is_desktop__", true);
  phoneWin.__state.status = rt.platform.window.WindowStatusType.FULL_SCREEN;
  assert.equal(wm.isWindowMaximized(phoneWin), true);

  // §2.2: RECOVER with 0x0 drawable & throwing menuPort does strictly 1 property read and never drops windowRectChange.
  resetFreshEnv(rt);
  const menuOwnerWin = createMockWindow({ nativeId: 710, name: "r3_rec_owner" });
  const targetWin = createMockWindow({
    nativeId: 711,
    name: "r3_rec_target",
    windowRect: { left: 0, top: 0, width: 700, height: 500 },
    drawableRect: { left: 0, top: 0, width: 0, height: 0 }, // temporarily 0x0!
  });
  let throwMenuCalls = 0;
  const unregOwner = rt.ability.registerWindowMenuBar(
    menuOwnerWin,
    globalThis.wrapBuilder(() => {}),
    { onKeyPreIme: () => false, onMenubarVisibility() {}, onMenuShown() {} },
    0,
  );
  rt.ability.setMenuBarPort({
    onKeyPreIme: () => false,
    onMenubarVisibility() {
      throwMenuCalls += 1;
      throw new Error("menu port boom");
    },
    onMenuShown() {},
  });
  const recStage = createMockWindowStage(menuOwnerWin);
  registerMainStage(rt, recStage);
  const recHost = await createHostFixture(rt, {
    moduleName: "r3_rec_mod",
    win: targetWin,
    stage: recStage,
  });
  try {
    const readsBefore = targetWin.__counters.getWindowProperties;
    const eventsBefore = recHost.mod.__events.rectChanges.length;
    targetWin.__emit("windowRectChange", {
      reason: rt.platform.window.RectChangeReason.RECOVER,
      rect: { left: 0, top: 0, width: 700, height: 500 },
    });
    assert.equal(
      targetWin.__counters.getWindowProperties - readsBefore,
      1,
      "0x0 drawable RECOVER must still do strictly 1 getWindowProperties() read",
    );
    assert.equal(throwMenuCalls, 1);
    assert.equal(
      recHost.mod.__events.rectChanges.length,
      eventsBefore + 1,
      "throwing onMenubarVisibility must not drop windowRectChange",
    );
  } finally {
    unregOwner();
    rt.ability.setMenuBarPort(null);
    await recHost.dispose();
  }

  // §2.3 & §2.4 (#9, #10): CSD Float set-title skips win.setWindowTitle; concurrent destroy calls destroyWindow ONCE; FloatPage suppresses status while destroying.
  resetFreshEnv(rt);
  const {
    mainWin,
    floatWin,
    wm: wm2,
    host,
  } = await setupFloatFixture(rt, {
    name: "r3_p2_float",
    windowId: 24,
    nativeId: 724,
  });
  try {
    // §2.3: floatWin has decorEnabled=false (mock throws 1300002 on setWindowTitle), yet set-title succeeds via CSD LocalStorage!
    await host.invoke("set-title", "ohos.window.TitleRequest", "ohos.window.Acknowledgement", {
      windowId: 24,
      title: "CSD Title",
    });
    assert.equal(floatWin.__state.loadedStorage.get("title"), "CSD Title");
    assert.deepEqual(floatWin.__counters.setWindowTitle, []);
    await host.invoke("set-title", "ohos.window.TitleRequest", "ohos.window.Acknowledgement", {
      windowId: 0,
      title: "Main Title",
    });
    assert.deepEqual(mainWin.__counters.setWindowTitle, ["Main Title"]);

    // §2.4 #9 & #10: mount FloatPage, hold destroyWindow() pending, issue 2 concurrent destroys, emit status while destroying.
    const statusEvents = [];
    const closeReqEvents = [];
    wm2.registerWindowStatusChangeCallback((wid, st) => statusEvents.push({ wid, st }));
    wm2.registerWindowCloseRequestedCallback((wid) => closeReqEvents.push(wid));
    rt.platform.platformState.windowsByName.set("r3_p2_float_float", floatWin);
    const page = new rt.floatPage.FloatPage();
    page.windowId = 24;
    page.getUIContext = () => floatWin.__uiContext;
    page.aboutToAppear();
    statusEvents.length = 0;

    let finishDestroy;
    const origDestroy = floatWin.destroyWindow.bind(floatWin);
    floatWin.destroyWindow = () =>
      new Promise((resolve) => {
        floatWin.__counters.destroyWindow += 1;
        finishDestroy = () => {
          floatWin.__state.destroyed = true;
          resolve();
        };
      });
    const d1 = wm2.destroyWindow(24);
    const d2 = wm2.destroyWindow(24);
    assert.equal(
      floatWin.__counters.destroyWindow,
      1,
      "concurrent destroys must call destroyWindow once",
    );
    assert.equal(
      wm2.isCurrentWindow(24, floatWin),
      false,
      "isCurrentWindow must be false while destroying",
    );
    floatWin.__emit("windowStatusChange", rt.platform.window.WindowStatusType.MAXIMIZE);
    assert.equal(
      statusEvents.length,
      0,
      "FloatPage must ignore windowStatusChange while destroying",
    );
    page.aboutToDisappear();
    assert.equal(
      closeReqEvents.length,
      0,
      "aboutToDisappear must not double-notify while destroying",
    );
    finishDestroy();
    await Promise.all([d1, d2]);
    assert.equal(wm2.getWindow(24), undefined);
    floatWin.destroyWindow = origDestroy;

    // §2.4 #9: concurrent raw destroy-window + dispose calls raw destroyWindow ONCE.
    const rawWin = createMockWindow({ nativeId: 725, name: "r3_p2_raw" });
    const stage2 = createMockWindowStage(mainWin, async () => rawWin);
    const rawHost = await createHostFixture(rt, {
      moduleName: "r3_p2_raw_mod",
      win: mainWin,
      stage: stage2,
    });
    const created = await rawHost.createRawWindow("r3_p2_raw");
    let finishRawDestroy;
    let signalRawDestroy;
    const rawDestroyStarted = new Promise((resolve) => {
      signalRawDestroy = resolve;
    });
    rawWin.destroyWindow = () =>
      new Promise((resolve) => {
        rawWin.__counters.destroyWindow += 1;
        finishRawDestroy = () => {
          rawWin.__state.destroyed = true;
          resolve();
        };
        signalRawDestroy();
      });
    const rd1 = rawHost.windowCmd("destroy-window", created.windowId);
    await rawDestroyStarted;
    const rd2 = rawHost.windowCmd("destroy-window", created.windowId);
    await new Promise((r) => setTimeout(r, 5));
    assert.equal(
      rawWin.__counters.destroyWindow,
      1,
      "concurrent raw destroy-window must call destroyWindow once",
    );
    finishRawDestroy();
    await Promise.all([rd1, rd2]);
    await rawHost.dispose();
  } finally {
    await host.dispose();
  }
});

test("Round 4 P1-01: stateful WMS setWindowLimits clears max limits (0->0x7fffffff) with 0 geometry reads", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const { floatWin, host } = await setupFloatFixture(rt, {
    name: "r4_p101",
    windowId: 41,
    nativeId: 741,
  });
  try {
    await host.setClientLimits(41, 300, 200, 1000, 800);
    assert.deepEqual(floatWin.__state.activeLimits, {
      minWidth: 300,
      minHeight: 274,
      maxWidth: 1000,
      maxHeight: 874,
    });

    // Clearing all limits must do 0 getWindowProperties() reads AND actually clear WMS max limits.
    const readsBeforeClear = floatWin.__counters.getWindowProperties;
    await host.setClientLimits(41, 0, 0, 0, 0);
    assert.equal(floatWin.__counters.getWindowProperties - readsBeforeClear, 0);
    assert.deepEqual(floatWin.__counters.setWindowLimits.at(-1), {
      minWidth: 1,
      minHeight: 1,
      maxWidth: 0x7fffffff,
      maxHeight: 0x7fffffff,
    });
    assert.deepEqual(floatWin.__state.activeLimits, {
      minWidth: 100,
      minHeight: 100,
      maxWidth: 8192,
      maxHeight: 8192,
    });

    // Partial-axis clear after tight limits: maxWidth=0 clears to systemMax while maxHeight updates.
    await host.setClientLimits(41, 250, 180, 900, 700);
    await host.setClientLimits(41, 300, 0, 0, 600);
    assert.deepEqual(floatWin.__state.activeLimits, {
      minWidth: 300,
      minHeight: 100,
      maxWidth: 8192,
      maxHeight: 674,
    });

    // Legacy outer-frame set-limits(0,0,0,0) also clears max limits with 0 reads.
    const readsBeforeLegacyClear = floatWin.__counters.getWindowProperties;
    await host.setLimits(41, 0, 0, 0, 0);
    assert.equal(floatWin.__counters.getWindowProperties - readsBeforeLegacyClear, 0);
    assert.deepEqual(floatWin.__state.activeLimits, {
      minWidth: 100,
      minHeight: 100,
      maxWidth: 8192,
      maxHeight: 8192,
    });
  } finally {
    await host.dispose();
  }
});

test("Round 4 P1-02 & P2-01: queued stage destroy never clobbers live Ability; promotion restores WindowManager.getContext()", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const winA = createMockWindow({ nativeId: 810, name: "r4_ab_a" });
  const winB = createMockWindow({ nativeId: 811, name: "r4_ab_b" });
  const winC = createMockWindow({ nativeId: 812, name: "r4_ab_c" });
  const winD = createMockWindow({ nativeId: 813, name: "r4_ab_d" });

  const a = await mountAbilityFixture(rt, { moduleName: "r4_ab_a", win: winA });
  const wm = rt.ability.WindowManager.getInstance();
  assert.equal(wm.getWindow(0), winA);
  assert.equal(wm.getContext(), a.ability.context);

  // P1-02: Ability B is destroyed while its queued window-stage-create has NOT registered stageB yet.
  const stageB = createMockWindowStage(winB);
  const modB = createMockNativeModule("r4_ab_b", [WINDOW_PLUGIN_DECL]);
  rt.platform.platformState.loadedModules.set("libr4_ab_b.so", modB);
  const abilityB = new rt.ability.NativeAbility();
  abilityB.moduleName = "r4_ab_b";
  abilityB.loadMode = "sync";
  abilityB.defaultPage = false;
  abilityB.bridgePlugins = [new rt.ability.LazyPlugin(() => new rt.windowPluginMod.WindowPlugin())];
  abilityB.onCreate({ abilityName: "EntryAbilityB", uri: "" }, { launchReason: 0 });
  await abilityB.enqueueLifecycleOperation("wait-create-b", async () => {});
  assert.equal(wm.getContext(), a.ability.context);
  abilityB.onWindowStageCreate(stageB);
  // Synchronous destroy before queued window-stage-create reaches registerUIAbilityStage.
  abilityB.onWindowStageDestroy();
  assert.equal(wm.getWindow(0), winA, "unregistered Ability B must not clobber live Ability A");
  assert.equal(wm.getContext(), a.ability.context);
  await abilityB.onDestroy();
  assert.equal(wm.getWindow(0), winA);
  assert.equal(wm.getContext(), a.ability.context);
  assert.equal(wm.isUIAbilityWindow(winA), true);

  // P2-01: Ability C mounts over A, then tears down -> A is promoted AND wm.getContext() is restored to A.
  const c = await mountAbilityFixture(rt, { moduleName: "r4_ab_c", win: winC });
  assert.equal(wm.getWindow(0), winC);
  assert.equal(wm.getContext(), c.ability.context);
  c.xcomp.aboutToDisappear();
  c.ability.onWindowStageDestroy();
  await c.ability.onDestroy();
  assert.equal(wm.getWindow(0), winA);
  assert.equal(
    wm.getContext(),
    a.ability.context,
    "promoting Ability A must also restore WindowManager.getContext()",
  );

  // Direct onDestroy() without prior onWindowStageDestroy() also unregisters owned stage and promotes A.
  const d = await mountAbilityFixture(rt, { moduleName: "r4_ab_d", win: winD });
  assert.equal(wm.getWindow(0), winD);
  assert.equal(wm.getContext(), d.ability.context);
  d.xcomp.aboutToDisappear();
  await d.ability.onDestroy();
  assert.equal(wm.getWindow(0), winA);
  assert.equal(wm.getContext(), a.ability.context);

  a.xcomp.aboutToDisappear();
  a.ability.onWindowStageDestroy();
  await a.ability.onDestroy();
  assert.equal(wm.getWindow(0), undefined);
});

test("Round 4 P2-02: WindowFocusEventWrap carries sourceWindow to isolate multi-Ability main-window focus", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const winA = createMockWindow({ nativeId: 820, name: "r4_focus_a" });
  const winB = createMockWindow({ nativeId: 821, name: "r4_focus_b" });
  const a = await mountAbilityFixture(rt, {
    moduleName: "r4_focus_a",
    win: winA,
    autoAppear: false,
  });
  const b = await mountAbilityFixture(rt, {
    moduleName: "r4_focus_b",
    win: winB,
    autoAppear: false,
  });

  a.mod.__events.focusChanges.length = 0;
  b.mod.__events.focusChanges.length = 0;

  winB.__emit("windowEvent", rt.platform.window.WindowEventType.WINDOW_ACTIVE);
  winB.__emit("windowEvent", rt.platform.window.WindowEventType.WINDOW_INACTIVE);
  assert.equal(
    a.mod.__events.focusChanges.length,
    0,
    "Ability B main-window focus events must never leak to Ability A",
  );
  assert.deepEqual(b.mod.__events.focusChanges, [
    { windowId: 0, focused: true },
    { windowId: 0, focused: false },
  ]);
  assert.equal("sourceWindow" in b.mod.__events.focusChanges[0], false);

  winA.__emit("windowEvent", rt.platform.window.WindowEventType.WINDOW_ACTIVE);
  assert.deepEqual(a.mod.__events.focusChanges, [{ windowId: 0, focused: true }]);
  assert.equal("sourceWindow" in a.mod.__events.focusChanges[0], false);
  assert.equal(b.mod.__events.focusChanges.length, 2);

  // Sub-window focus delivery must also strip sourceWindow before invoking Rust callback.
  const wm = rt.ability.WindowManager.getInstance();
  const floatWin = createMockWindow({ nativeId: 822, name: "r4_focus_float" });
  b.stage.createSubWindowWithOptions = async () => {
    floatWin.__state.isSubWindow = true;
    floatWin.__state.contentLoaded = false;
    return floatWin;
  };
  await wm.createSubWindow({ name: "r4_focus_float", windowId: 42, width: 400, height: 300 });
  a.mod.__events.focusChanges.length = 0;
  floatWin.__emit("windowEvent", rt.platform.window.WindowEventType.WINDOW_ACTIVE);
  assert.deepEqual(a.mod.__events.focusChanges, [{ windowId: 42, focused: true }]);
  assert.equal("sourceWindow" in a.mod.__events.focusChanges[0], false);

  await wm.destroyWindow(42);
  b.ability.onWindowStageDestroy();
  await b.ability.onDestroy();
  a.ability.onWindowStageDestroy();
  await a.ability.onDestroy();
});

test("Round 4 P2-03: isWindowMaximized treats desktop FULL_SCREEN as maximized only for targetApi < 14", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const win = createMockWindow({ nativeId: 830, name: "r4_target_api" });
  globalThis.AppStorage.setOrCreate("__openharmony_ability_is_desktop__", true);

  // Default API 20: real FULL_SCREEN is NOT maximized; MAXIMIZE is maximized.
  let wm = rt.ability.WindowManager.getInstance();
  win.__state.status = rt.platform.window.WindowStatusType.FULL_SCREEN;
  assert.equal(wm.isWindowMaximized(win), false);
  assert.equal(rt.platform.platformState.bundleInfoCalls, 1);
  assert.equal(wm.isWindowMaximized(win), false);
  assert.equal(
    rt.platform.platformState.bundleInfoCalls,
    1,
    "targetVersion probe must be cached per WindowManager",
  );
  win.__state.status = rt.platform.window.WindowStatusType.MAXIMIZE;
  assert.equal(wm.isWindowMaximized(win), true);

  // HarmonyOS encoded 6.0.0(20) -> api=20 -> false.
  resetFreshEnv(rt);
  rt.platform.platformState.targetVersion = 60000020;
  globalThis.AppStorage.setOrCreate("__openharmony_ability_is_desktop__", true);
  wm = rt.ability.WindowManager.getInstance();
  win.__state.status = rt.platform.window.WindowStatusType.FULL_SCREEN;
  assert.equal(wm.isWindowMaximized(win), false);

  // OpenHarmony plain targetVersion=12 -> api=12 -> true.
  resetFreshEnv(rt);
  rt.platform.platformState.targetVersion = 12;
  globalThis.AppStorage.setOrCreate("__openharmony_ability_is_desktop__", true);
  wm = rt.ability.WindowManager.getInstance();
  win.__state.status = rt.platform.window.WindowStatusType.FULL_SCREEN;
  assert.equal(wm.isWindowMaximized(win), true);

  // HarmonyOS encoded 5.0.0(12) -> api=12 -> true outside fullscreenRestoreStates, false inside.
  resetFreshEnv(rt);
  rt.platform.platformState.targetVersion = 50000012;
  globalThis.AppStorage.setOrCreate("__openharmony_ability_is_desktop__", true);
  wm = rt.ability.WindowManager.getInstance();
  const stage = createMockWindowStage(win);
  wm.registerUIAbilityStage(0, stage, rt.platform.createMockAbilityContext(), false);
  win.__state.status = rt.platform.window.WindowStatusType.FULL_SCREEN;
  assert.equal(wm.isWindowMaximized(win), true);
  win.maximize = async (presentation) => {
    win.__counters.maximize.push(presentation);
    win.__state.status = rt.platform.window.WindowStatusType.FULL_SCREEN;
  };
  await wm.setFullscreenForWindow(win, 0, true);
  assert.equal(wm.isWindowMaximized(win), false);
  await wm.setFullscreenForWindow(win, 0, false);
  assert.equal(
    win.__counters.maximize.at(-1),
    rt.platform.window.MaximizePresentation.EXIT_IMMERSIVE,
  );

  // Throwing bundleManager defaults safely to false without throwing.
  resetFreshEnv(rt);
  rt.platform.platformState.throwOnBundleInfo = true;
  globalThis.AppStorage.setOrCreate("__openharmony_ability_is_desktop__", true);
  wm = rt.ability.WindowManager.getInstance();
  win.__state.status = rt.platform.window.WindowStatusType.FULL_SCREEN;
  assert.equal(wm.isWindowMaximized(win), false);
});

test("Round 4 P2-04: colliding raw window ID never mutates managed Float blur or input-region attachments", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({ nativeId: 101, name: "r4_p204_main" });
  const floatWin340 = createMockWindow({ nativeId: 901, name: "r4_p204_float340" });
  const floatWin341 = createMockWindow({ nativeId: 902, name: "r4_p204_float341" });
  const rawWin340 = createMockWindow({ nativeId: 340, name: "r4_p204_raw340" });
  let nextSub = floatWin340;
  const stage = createMockWindowStage(mainWin, async () => nextSub);
  const wm = registerMainStage(rt, stage);

  await wm.createSubWindow({ name: "r4_p204_float340", windowId: 340, width: 500, height: 400 });
  nextSub = floatWin341;
  await wm.createSubWindow({ name: "r4_p204_float341", windowId: 341, width: 500, height: 400 });

  const floatRoot340 = new rt.platform.FrameNode(floatWin340.__uiContext);
  const floatRoot341 = new rt.platform.FrameNode(floatWin341.__uiContext);
  wm.registerComponentRoot(340, floatRoot340);
  wm.registerComponentRoot(341, floatRoot341);

  wm.applyWindowBlur(340, 10);
  const blurRefreshCalls = [];
  const surfaceBlurCalls = [];
  wm.registerBlurRefreshCallback(340, (r) => blurRefreshCalls.push(r));
  const unsubSurface = wm.registerSurfaceBlurCallback(340, (r) => surfaceBlurCalls.push(r));

  const host = await createHostFixture(rt, { moduleName: "r4_p204_mod", win: mainWin, stage });
  try {
    nextSub = rawWin340;
    const created = await host.createRawWindow("r4_p204_raw340", { width: 400, height: 300 });
    assert.equal(created.windowId, 340);

    // 1. set-blur on raw window 340 updates ONLY rawWin340's surface blur, never managed Float 340's attachments.
    await host.invoke("set-blur", "ohos.window.BlurRequest", "ohos.window.Acknowledgement", {
      windowId: 340,
      radius: 25,
    });
    assert.equal(wm.getPendingSurfaceBlur(340, rawWin340), 25);
    assert.equal(wm.getPendingBlur(340), 10);
    assert.equal(wm.getPendingSurfaceBlur(340, floatWin340), 10);
    assert.deepEqual(blurRefreshCalls, []);
    assert.deepEqual(surfaceBlurCalls, []);

    // 2. set-input-region on raw window 340 (fallback path) must NOT touch managed Float 340's root FrameNode.
    const fallbackAck = await host.invoke(
      "set-input-region",
      "ohos.window.InputRegionRequest",
      "ohos.window.Acknowledgement",
      { windowId: 340, rects: [{ left: 0, top: 0, width: 100, height: 100 }], reset: false },
    );
    assert.equal(fallbackAck.accepted, false);
    assert.equal(floatRoot340.responseRegionCalls.length, 0);

    // 3. set-input-region on raw window 340 (API 26 setTouchableAreas path) also leaves floatRoot340 untouched.
    const touchAreasCalls = [];
    rawWin340.setTouchableAreas = async (areas) => {
      touchAreasCalls.push(areas);
    };
    const areasAck = await host.invoke(
      "set-input-region",
      "ohos.window.InputRegionRequest",
      "ohos.window.Acknowledgement",
      { windowId: 340, rects: [{ left: 10, top: 20, width: 100, height: 80 }], reset: false },
    );
    assert.equal(areasAck.accepted, true);
    assert.equal(touchAreasCalls.length, 1);
    assert.equal(floatRoot340.responseRegionCalls.length, 0);

    // 4. Non-colliding managed Float 341 still updates its own component root FrameNode.
    const managedAck = await host.invoke(
      "set-input-region",
      "ohos.window.InputRegionRequest",
      "ohos.window.Acknowledgement",
      { windowId: 341, rects: [{ left: 20, top: 40, width: 200, height: 100 }], reset: false },
    );
    assert.equal(managedAck.accepted, true);
    assert.equal(floatRoot341.responseRegionCalls.length, 1);
  } finally {
    unsubSurface();
    await host.dispose();
  }
});

test("Round 5 P1-01: freeform vs ordinary tablet fullscreen & API < 14 maximize detection", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  // Mobile build on tablet (is_desktop=false) in freeform FLOATING status.
  rt.platform.platformState.deviceType = "tablet";
  rt.platform.platformState.targetVersion = 20;
  globalThis.AppStorage.setOrCreate("__openharmony_ability_is_desktop__", false);

  const win = createMockWindow({
    nativeId: 840,
    name: "r5_tablet_freeform",
    windowRect: { left: 40, top: 50, width: 700, height: 500 },
    status: rt.platform.window.WindowStatusType.FLOATING,
  });
  let layoutFullScreenCalls = 0;
  win.setWindowLayoutFullScreen = async () => {
    layoutFullScreenCalls += 1;
  };
  win.maximize = async (presentation) => {
    win.__counters.maximize.push(presentation);
    win.__state.status =
      presentation === rt.platform.window.MaximizePresentation.ENTER_IMMERSIVE
        ? rt.platform.window.WindowStatusType.FULL_SCREEN
        : rt.platform.window.WindowStatusType.MAXIMIZE;
  };
  const stage = createMockWindowStage(win);
  const wm = registerMainStage(rt, stage);

  await wm.setFullscreenForWindow(win, 0, true);
  assert.equal(
    layoutFullScreenCalls,
    0,
    "tablet freeform fullscreen must not use mobile layout API",
  );
  assert.equal(
    win.__counters.maximize.at(-1),
    rt.platform.window.MaximizePresentation.ENTER_IMMERSIVE,
  );
  assert.equal(wm.isWindowMaximized(win), false);

  await wm.setFullscreenForWindow(win, 0, false);
  assert.equal(layoutFullScreenCalls, 0);
  assert.equal(win.__counters.recover, 1);
  assert.deepEqual(win.__counters.resize.at(-1), { width: 700, height: 500 });
  assert.deepEqual(win.__counters.moveWindowTo.at(-1), { x: 40, y: 50 });

  // API 20 tablet in non-freeform FULL_SCREEN is NOT maximized and uses mobile layout API.
  win.__state.status = rt.platform.window.WindowStatusType.FULL_SCREEN;
  assert.equal(wm.isWindowMaximized(win), false);
  await wm.setFullscreenForWindow(win, 0, true);
  assert.equal(layoutFullScreenCalls, 1);

  // Ordinary non-freeform tablet (isInFreeWindowMode() => false, FULL_SCREEN with API 12 target):
  // is-maximized must be false and set-fullscreen(false) must use setWindowLayoutFullScreen, NOT recover().
  resetFreshEnv(rt);
  rt.platform.platformState.deviceType = "tablet";
  rt.platform.platformState.sdkApiVersion = 26;
  rt.platform.platformState.targetVersion = 12;
  globalThis.AppStorage.setOrCreate("__openharmony_ability_is_desktop__", false);
  const nonFreeWin = createMockWindow({
    nativeId: 841,
    name: "r5_tablet_ordinary",
    status: rt.platform.window.WindowStatusType.FULL_SCREEN,
  });
  const nonFreeLayoutCalls = [];
  nonFreeWin.isInFreeWindowMode = () => false;
  nonFreeWin.setWindowLayoutFullScreen = async (on) => {
    nonFreeLayoutCalls.push(on);
  };
  const nonFreeStage = createMockWindowStage(nonFreeWin);
  const nonFreeWm = registerMainStage(rt, nonFreeStage);
  const nonFreeHost = await createHostFixture(rt, {
    moduleName: "r5_tablet_ordinary_mod",
    win: nonFreeWin,
    stage: nonFreeStage,
  });
  try {
    assert.equal(nonFreeWm.isWindowMaximized(nonFreeWin), false);
    assert.equal(
      (await nonFreeHost.windowState("is-maximized", 0)).value,
      false,
      "ordinary non-freeform tablet FULL_SCREEN with API 12 target must NOT report is-maximized",
    );
    await nonFreeHost.setFullscreen(0, false);
    assert.deepEqual(
      nonFreeLayoutCalls,
      [false],
      "ordinary non-freeform tablet set-fullscreen(false) must use setWindowLayoutFullScreen",
    );
    assert.equal(
      nonFreeWin.__counters.recover,
      0,
      "ordinary non-freeform tablet set-fullscreen(false) must NOT call recover()",
    );
    assert.equal(nonFreeWin.__counters.maximize.length, 0);

    // Throwing isInFreeWindowMode() and sdkApiVersion < 22 both default safely to false.
    nonFreeWin.isInFreeWindowMode = () => {
      throw new Error("isInFreeWindowMode unsupported");
    };
    assert.equal(nonFreeWm.isWindowMaximized(nonFreeWin), false);
    rt.platform.platformState.sdkApiVersion = 21;
    nonFreeWin.isInFreeWindowMode = () => true;
    assert.equal(nonFreeWm.isWindowMaximized(nonFreeWin), false);
  } finally {
    await nonFreeHost.dispose();
  }

  // Freeform tablet via API 22+ isInFreeWindowMode() => true (with API 12 target in FULL_SCREEN):
  // treated as maximized and uses maximize(ENTER_IMMERSIVE) / recover() + maximize(EXIT_IMMERSIVE).
  resetFreshEnv(rt);
  rt.platform.platformState.deviceType = "tablet";
  rt.platform.platformState.sdkApiVersion = 26;
  rt.platform.platformState.targetVersion = 12;
  globalThis.AppStorage.setOrCreate("__openharmony_ability_is_desktop__", false);
  const freeTabletWin = createMockWindow({
    nativeId: 842,
    name: "r5_tablet_free_mode",
    status: rt.platform.window.WindowStatusType.FULL_SCREEN,
  });
  let freeLayoutCalls = 0;
  freeTabletWin.isInFreeWindowMode = () => true;
  freeTabletWin.setWindowLayoutFullScreen = async () => {
    freeLayoutCalls += 1;
  };
  freeTabletWin.maximize = async (presentation) => {
    freeTabletWin.__counters.maximize.push(presentation);
    freeTabletWin.__state.status = rt.platform.window.WindowStatusType.FULL_SCREEN;
  };
  const freeTabletWm = registerMainStage(rt, createMockWindowStage(freeTabletWin));
  assert.equal(freeTabletWm.isWindowMaximized(freeTabletWin), true);
  await freeTabletWm.setFullscreenForWindow(freeTabletWin, 0, true);
  assert.equal(freeLayoutCalls, 0);
  assert.equal(freeTabletWm.isWindowMaximized(freeTabletWin), false);
  assert.equal(
    freeTabletWin.__counters.maximize.at(-1),
    rt.platform.window.MaximizePresentation.ENTER_IMMERSIVE,
  );
  await freeTabletWm.setFullscreenForWindow(freeTabletWin, 0, false);
  assert.equal(freeLayoutCalls, 0);
  assert.equal(freeTabletWin.__counters.recover, 1);
  assert.equal(
    freeTabletWin.__counters.maximize.at(-1),
    rt.platform.window.MaximizePresentation.EXIT_IMMERSIVE,
  );
});

test("Round 5 P1-02: managed createSubWindow preserves owner stage/context, rejects unready stage, and supports sync modal in Event::WindowCreate", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const winA = createMockWindow({ nativeId: 850, name: "r5_owner_a" });
  const winB = createMockWindow({ nativeId: 851, name: "r5_owner_b" });
  const modalWin = createMockWindow({ nativeId: 852, name: "r5_modal_a", isSubWindow: true });

  const a = await mountAbilityFixture(rt, { moduleName: "r5_owner_a", win: winA });
  const b = await mountAbilityFixture(rt, { moduleName: "r5_owner_b", win: winB });
  const wm = rt.ability.WindowManager.getInstance();
  wm.setIndependentWindowAbility("IndependentWindowAbility");
  assert.equal(wm.getWindow(0), winB, "Ability B is active in slot 0");

  // 1. Modal created by Ability A must parent to Ability A's stage, NOT Ability B's slot-0 stage.
  const origCreateA = a.stage.createSubWindowWithOptions.bind(a.stage);
  a.stage.createSubWindowWithOptions = async (name, opts) => {
    a.stage.__counters.createSubWindowWithOptions.push({ name, opts });
    modalWin.__state.contentLoaded = false;
    return modalWin;
  };
  await rt.processInit.ProcessInitializer.createSubWindowForModule("r5_owner_a", {
    name: "r5_modal_a",
    windowId: 60,
    modal: true,
    width: 400,
    height: 300,
  });
  assert.equal(a.stage.__counters.createSubWindowWithOptions.length, 1);
  assert.equal(a.stage.__counters.createSubWindowWithOptions[0].opts.isModal, true);
  assert.equal(b.stage.__counters.createSubWindowWithOptions.length, 0);
  a.stage.createSubWindowWithOptions = origCreateA;
  await wm.destroyWindow(60);

  // 2. Starting A's deferred window while Ability B owns slot 0 still launches from Ability A's context!
  const defALaunch = rt.processInit.ProcessInitializer.createSubWindowForModule("r5_owner_a", {
    name: "r5_def_a_launch",
    windowId: 61,
    independent: true,
    nativeModuleName: "r5_owner_a",
    show: false,
    width: 500,
    height: 400,
  });
  const indepWin61 = createMockWindow({ nativeId: 853, name: "r5_indep_61" });
  const indepStage61 = createMockWindowStage(indepWin61);
  rt.platform.platformState.startAbilityHook = async (want) => {
    const wid = want.parameters["openharmony.ability.windowId"];
    await wm.attachAbilityWindow(wid, indepStage61, rt.platform.createMockAbilityContext());
  };
  assert.equal(wm.getContext(), b.ability.context);
  wm.startDeferredWindowCreation(61);
  assert.equal(await defALaunch, 61);
  assert.equal(rt.platform.platformState.startAbilityCalls.length, 1);
  assert.equal(
    rt.platform.platformState.startAbilityCalls[0].context,
    a.ability.context,
    "deferred window owned by Ability A must launch via Ability A's context even when B owns slot 0",
  );
  rt.platform.platformState.startAbilityHook = null;
  rt.platform.platformState.startAbilityCalls.length = 0;
  await wm.destroyWindow(61);

  // 3. Deferred windows owned by A and B: tearing down B (slot-0 promotion) cancels ONLY B's deferred request.
  const defA = rt.processInit.ProcessInitializer.createSubWindowForModule("r5_owner_a", {
    name: "r5_def_a",
    windowId: 62,
    independent: true,
    nativeModuleName: "r5_owner_a",
    show: false,
  });
  const defB = rt.processInit.ProcessInitializer.createSubWindowForModule("r5_owner_b", {
    name: "r5_def_b",
    windowId: 63,
    independent: true,
    nativeModuleName: "r5_owner_b",
    show: false,
  });
  assert.equal(wm.isWindowCreationDeferred(62), true);
  assert.equal(wm.isWindowCreationDeferred(63), true);

  b.xcomp.aboutToDisappear();
  b.ability.onWindowStageDestroy();
  await b.ability.onDestroy();
  assert.equal(
    await defB,
    63,
    "Ability B teardown must cancel its own deferred window before promotion",
  );
  assert.equal(wm.isWindowCreationDeferred(63), false);
  assert.equal(
    wm.isWindowCreationDeferred(62),
    true,
    "Ability A deferred window must survive B teardown",
  );
  assert.equal(rt.platform.platformState.startAbilityCalls.length, 0);

  // 4. Non-slot-0 teardown: mount Ability C over A, create deferred window for C, tear down A first.
  const winC = createMockWindow({ nativeId: 854, name: "r5_owner_c" });
  const c = await mountAbilityFixture(rt, { moduleName: "r5_owner_c", win: winC });
  wm.setIndependentWindowAbility("IndependentWindowAbility");
  const defC = rt.processInit.ProcessInitializer.createSubWindowForModule("r5_owner_c", {
    name: "r5_def_c",
    windowId: 64,
    independent: true,
    nativeModuleName: "r5_owner_c",
    show: false,
  });
  a.xcomp.aboutToDisappear();
  a.ability.onWindowStageDestroy();
  await a.ability.onDestroy();
  assert.equal(
    await defA,
    62,
    "non-slot-0 Ability A teardown must cancel its owned deferred window",
  );
  assert.equal(wm.isWindowCreationDeferred(62), false);
  assert.equal(
    wm.isWindowCreationDeferred(64),
    true,
    "Ability C deferred window must stay pending",
  );

  c.xcomp.aboutToDisappear();
  c.ability.onWindowStageDestroy();
  await c.ability.onDestroy();
  assert.equal(await defC, 64);
  assert.equal(wm.isWindowCreationDeferred(64), false);

  // 5. Synchronous modal creation during Event::WindowCreate (onWindowStageCreate) sees its own
  // WindowStage even when another Ability already occupies slot 0; unready/destroyed modules reject
  // immediately instead of falling back to another Ability's slot-0 stage.
  const winE = createMockWindow({ nativeId: 855, name: "r5_owner_e" });
  const e = await mountAbilityFixture(rt, { moduleName: "r5_owner_e", win: winE });
  const winD = createMockWindow({ nativeId: 856, name: "r5_owner_d" });
  const modalWinD = createMockWindow({ nativeId: 857, name: "r5_sync_modal_d", isSubWindow: true });
  const stageD = createMockWindowStage(winD, async () => modalWinD);
  rt.platform.platformState.windowsByName.set(winD.__state.name, winD);
  const modD = createMockNativeModule("r5_owner_d", [WINDOW_PLUGIN_DECL]);
  rt.platform.platformState.loadedModules.set("libr5_owner_d.so", modD);

  const abilityD = new rt.ability.NativeAbility();
  abilityD.moduleName = "r5_owner_d";
  abilityD.loadMode = "sync";
  abilityD.defaultPage = false;
  abilityD.bridgePlugins = [new rt.ability.LazyPlugin(() => new rt.windowPluginMod.WindowPlugin())];
  abilityD.onCreate({ abilityName: "EntryAbility", uri: "" }, { launchReason: 0 });
  await abilityD.enqueueLifecycleOperation("drain-d-create", async () => {});

  // Before D's WindowStage is ready, createSubWindowForModule must reject rather than borrow E's slot-0 stage.
  await assert.rejects(
    rt.processInit.ProcessInitializer.createSubWindowForModule("r5_owner_d", {
      name: "r5_unready_modal",
      windowId: 65,
      modal: true,
    }),
    /WindowStage not ready for module/,
  );
  assert.equal(e.stage.__counters.createSubWindowWithOptions.length, 0);

  // Trigger a modal creation synchronously from Event::WindowCreate (onWindowStageCreate).
  let syncModalPromise = null;
  const origStageCreateD = modD.__getLifecycle().windowStageEventCallback.onWindowStageCreate;
  modD.__getLifecycle().windowStageEventCallback.onWindowStageCreate = (nativeId) => {
    const tracked = origStageCreateD(nativeId);
    syncModalPromise = modD.__getBindings().createSubWindow({
      name: "r5_sync_modal_d",
      windowId: 66,
      modal: true,
      width: 320,
      height: 240,
    });
    return tracked;
  };
  abilityD.onWindowStageCreate(stageD);
  await abilityD.enqueueLifecycleOperation("drain-d-stage", async () => {});
  assert.ok(syncModalPromise !== null, "onWindowStageCreate must have fired synchronously");
  assert.equal(await syncModalPromise, 66);
  assert.equal(stageD.__counters.createSubWindowWithOptions.length, 1);
  assert.equal(stageD.__counters.createSubWindowWithOptions[0].opts.isModal, true);
  assert.equal(
    e.stage.__counters.createSubWindowWithOptions.length,
    0,
    "synchronous modal during Event::WindowCreate must parent to D's own stage, not E's slot-0 stage",
  );
  await wm.destroyWindow(66);

  // Once D's WindowStage is destroyed, createSubWindowForModule must reject instead of borrowing E's stage.
  abilityD.onWindowStageDestroy();
  await abilityD.enqueueLifecycleOperation("drain-d-stage-destroy", async () => {});
  await assert.rejects(
    rt.processInit.ProcessInitializer.createSubWindowForModule("r5_owner_d", {
      name: "r5_after_destroy_modal",
      windowId: 67,
      modal: true,
    }),
    /WindowStage not ready for module/,
  );
  assert.equal(e.stage.__counters.createSubWindowWithOptions.length, 0);

  await abilityD.onDestroy();
  e.xcomp.aboutToDisappear();
  e.ability.onWindowStageDestroy();
  await e.ability.onDestroy();
});

test("Round 5 P2-01: maximize -> fullscreen -> exit fullscreen -> recover preserves original (80, 90) position (sync & delayed RECOVER)", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const mainWin = createMockWindow({ nativeId: 860, name: "r5_p201_main" });
  const floatWin = createMockWindow({
    nativeId: 861,
    name: "r5_p201_float",
    windowRect: { left: 80, top: 90, width: 640, height: 480 },
    status: rt.platform.window.WindowStatusType.FLOATING,
  });
  const stage = createMockWindowStage(mainWin, async () => floatWin);
  const wm = registerMainStage(rt, stage);
  await wm.createSubWindow({
    name: "r5_p201_float",
    windowId: 70,
    x: 80,
    y: 90,
    width: 640,
    height: 480,
  });
  floatWin.__state.windowRect = { left: 80, top: 90, width: 640, height: 480 };
  floatWin.__state.status = rt.platform.window.WindowStatusType.FLOATING;

  floatWin.maximize = async (presentation) => {
    floatWin.__counters.maximize.push(presentation);
    floatWin.__state.windowRect = { left: 0, top: 0, width: 1920, height: 1080 };
    floatWin.__state.status =
      presentation === rt.platform.window.MaximizePresentation.ENTER_IMMERSIVE
        ? rt.platform.window.WindowStatusType.FULL_SCREEN
        : rt.platform.window.WindowStatusType.MAXIMIZE;
  };
  const baseRecover = floatWin.recover.bind(floatWin);
  floatWin.recover = async () => {
    await baseRecover();
    // Simulate WMS firing synchronous RECOVER rect change (clears preMaximizeRects unless preserved).
    floatWin.__state.windowRect = { left: 1200, top: 20, width: 640, height: 480 };
    floatWin.__emit("windowRectChange", {
      reason: rt.platform.window.RectChangeReason.RECOVER,
      rect: { left: 1200, top: 20, width: 640, height: 480 },
    });
  };

  const host = await createHostFixture(rt, { moduleName: "r5_p201_mod", win: mainWin, stage });
  try {
    await host.windowCmd("maximize", 70);
    await host.setFullscreen(70, true);
    await host.setFullscreen(70, false);
    assert.equal(floatWin.__state.status, rt.platform.window.WindowStatusType.MAXIMIZE);
    await host.windowCmd("recover", 70);
    assert.deepEqual(
      floatWin.__counters.moveWindowTo.at(-1),
      { x: 80, y: 90 },
      "recover after maximize -> fullscreen -> exit fullscreen must restore original (80, 90) position",
    );

    // Delayed/asynchronous RECOVER arriving AFTER fullscreen-exit re-maximization has returned the
    // window to MAXIMIZE must NOT erase preMaximizeRects.
    floatWin.recover = async () => {
      await baseRecover();
      floatWin.__state.windowRect = { left: 1200, top: 20, width: 640, height: 480 };
    };
    floatWin.__state.windowRect = { left: 80, top: 90, width: 640, height: 480 };
    floatWin.__state.status = rt.platform.window.WindowStatusType.FLOATING;
    await host.windowCmd("maximize", 70);
    await host.setFullscreen(70, true);
    await host.setFullscreen(70, false);
    assert.equal(floatWin.__state.status, rt.platform.window.WindowStatusType.MAXIMIZE);
    floatWin.__emit("windowRectChange", {
      reason: rt.platform.window.RectChangeReason.RECOVER,
      rect: { left: 1200, top: 20, width: 640, height: 480 },
    });
    await host.windowCmd("recover", 70);
    assert.deepEqual(
      floatWin.__counters.moveWindowTo.at(-1),
      { x: 80, y: 90 },
      "delayed RECOVER while already re-maximized must not erase preMaximizeRects",
    );

    // Genuine external RECOVER once the window is FLOATING still clears preMaximizeRects.
    await host.windowCmd("maximize", 70);
    floatWin.__state.status = rt.platform.window.WindowStatusType.FLOATING;
    floatWin.__emit("windowRectChange", {
      reason: rt.platform.window.RectChangeReason.RECOVER,
      rect: { left: 80, top: 90, width: 640, height: 480 },
    });
    floatWin.__state.windowRect = { left: 210, top: 220, width: 640, height: 480 };
    await host.windowCmd("maximize", 70);
    await host.windowCmd("recover", 70);
    assert.deepEqual(
      floatWin.__counters.moveWindowTo.at(-1),
      { x: 210, y: 220 },
      "external RECOVER in FLOATING status must clear stale preMaximizeRects",
    );
  } finally {
    await host.dispose();
  }
});

test("Round 5 P2-02: MenuBarSlotHost and Navigation*SlotHost perform 0 extra getWindowProperties reads on window B", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  const winA = createMockWindow({ nativeId: 910, name: "r5_slot_a" });
  const winB = createMockWindow({ nativeId: 911, name: "r5_slot_b" });
  const winBWrapper = createMockWindow({ nativeId: 911, name: "r5_slot_b" });
  rt.platform.platformState.windowsByName.set("r5_slot_a", winA);
  rt.platform.platformState.windowsByName.set("r5_slot_b", winB);

  const menuHostB = new rt.menuSlot.MenuBarSlotHost();
  menuHostB.getUIContext = () => winB.__uiContext;
  const navTopHostB = new rt.navSlot.NavigationTopSlotHost();
  navTopHostB.getUIContext = () => winB.__uiContext;
  const navBottomHostB = new rt.navSlot.NavigationBottomSlotHost();
  navBottomHostB.getUIContext = () => winB.__uiContext;

  menuHostB.aboutToAppear();
  navTopHostB.aboutToAppear();
  navBottomHostB.aboutToAppear();
  assert.equal(
    winB.__counters.getWindowProperties,
    3,
    "each slot host reads winB properties strictly once during aboutToAppear",
  );

  // Register menu + navigation on window A and notify window B's slot hosts repeatedly.
  const menuBuilderA = globalThis.wrapBuilder(() => {});
  const navTopA = globalThis.wrapBuilder(() => {});
  const navBottomA = globalThis.wrapBuilder(() => {});
  const unregMenuA = rt.ability.registerWindowMenuBar(
    winA,
    menuBuilderA,
    { onKeyPreIme: () => false, onMenubarVisibility() {}, onMenuShown() {} },
    0,
  );
  const unregNavA = rt.ability.registerWindowNavigation(
    winA,
    navTopA,
    navBottomA,
    { onBackPress: () => false },
    0,
  );

  for (let i = 0; i < 10; i++) {
    menuHostB.onSlotRegistered();
    navTopHostB.onSlotRegistered();
    navBottomHostB.onSlotRegistered();
  }
  assert.equal(
    winB.__counters.getWindowProperties,
    3,
    "slot-version updates from window A must perform 0 extra getWindowProperties() calls on window B",
  );
  assert.equal(menuHostB.slot, null);
  assert.equal(navTopHostB.slot, null);
  assert.equal(navBottomHostB.slot, null);

  // Register window B via a distinct JS wrapper sharing nativeId 911 -> still 0 extra reads on winB.
  const menuBuilderB = globalThis.wrapBuilder(() => {});
  const navTopB = globalThis.wrapBuilder(() => {});
  const navBottomB = globalThis.wrapBuilder(() => {});
  const unregMenuB = rt.ability.registerWindowMenuBar(
    winBWrapper,
    menuBuilderB,
    { onKeyPreIme: () => false, onMenubarVisibility() {}, onMenuShown() {} },
    0,
  );
  const unregNavB = rt.ability.registerWindowNavigation(
    winBWrapper,
    navTopB,
    navBottomB,
    { onBackPress: () => false },
    0,
  );

  menuHostB.onSlotRegistered();
  navTopHostB.onSlotRegistered();
  navBottomHostB.onSlotRegistered();
  assert.equal(winB.__counters.getWindowProperties, 3);
  assert.equal(menuHostB.slot, menuBuilderB);
  assert.equal(navTopHostB.slot, navTopB);
  assert.equal(navBottomHostB.slot, navBottomB);

  menuHostB.aboutToDisappear();
  navTopHostB.aboutToDisappear();
  navBottomHostB.aboutToDisappear();
  unregMenuA();
  unregNavA();
  unregMenuB();
  unregNavB();
});

test("Round 6 polish: freeform-first query, per-module independentWindowAbility, early-stage deferred cancel, and delayed RECOVER fullscreen guard", async () => {
  const rt = await loadRuntime();
  resetFreshEnv(rt);

  // 1. isFreeformDesktopWindow checks API 22+ isInFreeWindowMode() FIRST so non-freeform
  // FLOATING sub-windows on tablet/phone never false-positive as desktop freeform.
  rt.platform.platformState.deviceType = "tablet";
  rt.platform.platformState.sdkApiVersion = 26;
  globalThis.AppStorage.setOrCreate("__openharmony_ability_is_desktop__", false);
  const nonFreeFloat = createMockWindow({
    nativeId: 920,
    name: "r6_nonfree_float",
    isSubWindow: true,
    maximizeSupported: true,
    status: rt.platform.window.WindowStatusType.FLOATING,
  });
  const nonFreeLayoutCalls = [];
  nonFreeFloat.isInFreeWindowMode = () => false;
  nonFreeFloat.setWindowLayoutFullScreen = async (on) => {
    nonFreeLayoutCalls.push(on);
  };
  const wm1 = registerMainStage(rt, createMockWindowStage(nonFreeFloat));
  await wm1.setFullscreenForWindow(nonFreeFloat, 0, true);
  assert.deepEqual(nonFreeLayoutCalls, [true]);
  assert.equal(nonFreeFloat.__counters.maximize.length, 0);

  // Throwing isInFreeWindowMode() on API 22+ tablet FLOATING also must NOT false-positive.
  nonFreeFloat.isInFreeWindowMode = () => {
    throw new Error("window abnormal");
  };
  await wm1.setFullscreenForWindow(nonFreeFloat, 0, false);
  assert.deepEqual(nonFreeLayoutCalls, [true, false]);
  assert.equal(nonFreeFloat.__counters.recover, 0);

  // Pre-API-22 phone FLOATING sub-window must NOT false-positive as desktop freeform.
  rt.platform.platformState.deviceType = "phone";
  rt.platform.platformState.sdkApiVersion = 20;
  delete nonFreeFloat.isInFreeWindowMode;
  await wm1.setFullscreenForWindow(nonFreeFloat, 0, true);
  assert.deepEqual(nonFreeLayoutCalls, [true, false, true]);
  assert.equal(nonFreeFloat.__counters.maximize.length, 0);

  // Freeform window keeps recover() exit path even if isInFreeWindowMode() toggles false while fullscreen.
  resetFreshEnv(rt);
  rt.platform.platformState.deviceType = "tablet";
  rt.platform.platformState.sdkApiVersion = 26;
  globalThis.AppStorage.setOrCreate("__openharmony_ability_is_desktop__", false);
  const freeWin = createMockWindow({
    nativeId: 921,
    name: "r6_free_toggle",
    windowRect: { left: 50, top: 60, width: 640, height: 480 },
    status: rt.platform.window.WindowStatusType.FLOATING,
  });
  let freeMode = true;
  freeWin.isInFreeWindowMode = () => freeMode;
  freeWin.maximize = async (presentation) => {
    freeWin.__counters.maximize.push(presentation);
    freeWin.__state.status = rt.platform.window.WindowStatusType.FULL_SCREEN;
  };
  const wmFree = registerMainStage(rt, createMockWindowStage(freeWin));
  await wmFree.setFullscreenForWindow(freeWin, 0, true);
  assert.equal(
    freeWin.__counters.maximize.at(-1),
    rt.platform.window.MaximizePresentation.ENTER_IMMERSIVE,
  );
  freeMode = false;
  await wmFree.setFullscreenForWindow(freeWin, 0, false);
  assert.equal(freeWin.__counters.recover, 1);
  assert.deepEqual(freeWin.__counters.moveWindowTo.at(-1), { x: 50, y: 60 });

  // 2. Per-module independentWindowAbility isolation (no leak A -> B or B -> A).
  resetFreshEnv(rt);
  const winA = createMockWindow({ nativeId: 930, name: "r6_indep_a" });
  const winB = createMockWindow({ nativeId: 931, name: "r6_indep_b" });
  const a = await mountAbilityFixture(rt, {
    moduleName: "r6_indep_a",
    win: winA,
    independentWindowAbility: "IndependentWindowAbilityA",
  });
  const b = await mountAbilityFixture(rt, {
    moduleName: "r6_indep_b",
    win: winB,
  });
  const wm2 = rt.ability.WindowManager.getInstance();

  // Ability A keeps its configured independentWindowAbility even after Ability B initialized without one.
  const defA = rt.processInit.ProcessInitializer.createSubWindowForModule("r6_indep_a", {
    name: "r6_def_a",
    windowId: 71,
    independent: true,
    nativeModuleName: "r6_indep_a",
    show: false,
  });
  assert.equal(wm2.isWindowCreationDeferred(71), true);
  const indepWin71 = createMockWindow({ nativeId: 932, name: "r6_indep_71" });
  const indepStage71 = createMockWindowStage(indepWin71);
  rt.platform.platformState.startAbilityHook = async (want) => {
    assert.equal(want.abilityName, "IndependentWindowAbilityA");
    await wm2.attachAbilityWindow(
      want.parameters["openharmony.ability.windowId"],
      indepStage71,
      rt.platform.createMockAbilityContext(),
    );
  };
  wm2.startDeferredWindowCreation(71);
  assert.equal(await defA, 71);
  assert.equal(rt.platform.platformState.startAbilityCalls.length, 1);
  assert.equal(
    rt.platform.platformState.startAbilityCalls[0].want.abilityName,
    "IndependentWindowAbilityA",
  );
  rt.platform.platformState.startAbilityHook = null;
  rt.platform.platformState.startAbilityCalls.length = 0;
  await wm2.destroyWindow(71);

  // Ability B (without independentWindowAbility) must create a child sub-window, NOT inherit A's ability.
  await rt.processInit.ProcessInitializer.createSubWindowForModule("r6_indep_b", {
    name: "r6_child_b",
    windowId: 72,
    independent: true,
    nativeModuleName: "r6_indep_b",
    width: 400,
    height: 300,
  });
  assert.equal(rt.platform.platformState.startAbilityCalls.length, 0);
  assert.equal(b.stage.__counters.createSubWindowWithOptions.length, 1);
  await wm2.destroyWindow(72);

  // Reverse order: Ability C (with independentWindowAbility) initialized AFTER B still must not leak into B.
  const winC = createMockWindow({ nativeId: 934, name: "r6_indep_c" });
  const c = await mountAbilityFixture(rt, {
    moduleName: "r6_indep_c",
    win: winC,
    independentWindowAbility: "IndependentWindowAbilityC",
  });
  await rt.processInit.ProcessInitializer.createSubWindowForModule("r6_indep_b", {
    name: "r6_child_b2",
    windowId: 74,
    independent: true,
    nativeModuleName: "r6_indep_b",
    width: 400,
    height: 300,
  });
  assert.equal(rt.platform.platformState.startAbilityCalls.length, 0);
  assert.equal(b.stage.__counters.createSubWindowWithOptions.length, 2);
  await wm2.destroyWindow(74);
  c.xcomp.aboutToDisappear();
  c.ability.onWindowStageDestroy();
  await c.ability.onDestroy();

  // 3. Deferred creation requested before registerUIAbilityStage is still cancelled on early stage destroy.
  const winEarly = createMockWindow({ nativeId: 933, name: "r6_early_stage" });
  const stageEarly = createMockWindowStage(winEarly);
  rt.platform.platformState.windowsByName.set(winEarly.__state.name, winEarly);
  const blockerDecl = {
    id: "test.blocker",
    execution: "async",
    requires: ["ability", "window-stage"],
  };
  const modEarly = createMockNativeModule("r6_early_stage", [blockerDecl]);
  rt.platform.platformState.loadedModules.set("libr6_early_stage.so", modEarly);
  let releaseHook;
  let abilityEarly;
  const hookEntered = new Promise((resolve) => {
    const blockingPlugin = {
      id: "test.blocker",
      execution: "async",
      requires: ["ability", "window-stage"],
      async invokeAsync() {
        return { typeName: "std.bool", value: true };
      },
      async onLifecycle(event) {
        if (event.kind === "window-stage-create") {
          resolve();
          await new Promise((done) => {
            releaseHook = done;
          });
        }
      },
    };
    abilityEarly = new rt.ability.NativeAbility();
    abilityEarly.moduleName = "r6_early_stage";
    abilityEarly.loadMode = "sync";
    abilityEarly.defaultPage = false;
    abilityEarly.independentWindowAbility = "EarlyIndependentAbility";
    abilityEarly.bridgePlugins = [new rt.ability.LazyPlugin(() => blockingPlugin)];
    abilityEarly.onCreate({ abilityName: "EntryAbility", uri: "" }, { launchReason: 0 });
  });
  await abilityEarly.enqueueLifecycleOperation("drain-early-create", async () => {});

  let earlyDeferredPromise = null;
  const origStageCreate = modEarly.__getLifecycle().windowStageEventCallback.onWindowStageCreate;
  modEarly.__getLifecycle().windowStageEventCallback.onWindowStageCreate = (nativeId) => {
    const tracked = origStageCreate(nativeId);
    earlyDeferredPromise = modEarly.__getBindings().createSubWindow({
      name: "r6_early_deferred",
      windowId: 73,
      independent: true,
      nativeModuleName: "r6_early_stage",
      show: false,
    });
    return tracked;
  };
  abilityEarly.onWindowStageCreate(stageEarly);
  await hookEntered;
  assert.equal(wm2.isWindowCreationDeferred(73), true);
  // Destroy stageEarly BEFORE registerUIAbilityStage ever ran (slot 0 is still held by B).
  abilityEarly.onWindowStageDestroy();
  assert.equal(
    wm2.isWindowCreationDeferred(73),
    false,
    "early stage destroy before registerUIAbilityStage must cancel its deferred window",
  );
  assert.equal(await earlyDeferredPromise, 73);
  releaseHook();
  await abilityEarly.onDestroy();
  b.xcomp.aboutToDisappear();
  b.ability.onWindowStageDestroy();
  await b.ability.onDestroy();
  a.xcomp.aboutToDisappear();
  a.ability.onWindowStageDestroy();
  await a.ability.onDestroy();

  // Inverse teardown: Ability A registered in slot 0; Ability B enters onWindowStageCreate,
  // binds stageB, creates a hidden deferred independent window while B's async
  // window-stage-create plugin hook is pending; A closes before B reaches registerUIAbilityStage
  // -> B's deferred window survives A's teardown, completes registration, and starts on B's
  // context/independentWindowAbility when shown.
  resetFreshEnv(rt);
  const winInvA = createMockWindow({ nativeId: 935, name: "r6_inv_a" });
  const invA = await mountAbilityFixture(rt, {
    moduleName: "r6_inv_a",
    win: winInvA,
    independentWindowAbility: "IndependentWindowAbilityInvA",
  });
  const wmInv = rt.ability.WindowManager.getInstance();
  assert.equal(wmInv.getWindow(0), winInvA);

  const winInvB = createMockWindow({ nativeId: 936, name: "r6_inv_b" });
  const stageInvB = createMockWindowStage(winInvB);
  rt.platform.platformState.windowsByName.set(winInvB.__state.name, winInvB);
  const modInvB = createMockNativeModule("r6_inv_b", [blockerDecl]);
  rt.platform.platformState.loadedModules.set("libr6_inv_b.so", modInvB);
  let releaseInvBHook;
  let abilityInvB;
  const invBHookEntered = new Promise((resolve) => {
    const blockingPluginB = {
      id: "test.blocker",
      execution: "async",
      requires: ["ability", "window-stage"],
      async invokeAsync() {
        return { typeName: "std.bool", value: true };
      },
      async onLifecycle(event) {
        if (event.kind === "window-stage-create") {
          resolve();
          await new Promise((done) => {
            releaseInvBHook = done;
          });
        }
      },
    };
    abilityInvB = new rt.ability.NativeAbility();
    abilityInvB.moduleName = "r6_inv_b";
    abilityInvB.loadMode = "sync";
    abilityInvB.defaultPage = false;
    abilityInvB.independentWindowAbility = "IndependentWindowAbilityInvB";
    abilityInvB.bridgePlugins = [new rt.ability.LazyPlugin(() => blockingPluginB)];
    abilityInvB.onCreate({ abilityName: "EntryAbility", uri: "" }, { launchReason: 0 });
  });
  await abilityInvB.enqueueLifecycleOperation("drain-inv-b-create", async () => {});

  abilityInvB.onWindowStageCreate(stageInvB);
  await invBHookEntered;
  const invBDeferredPromise = modInvB.__getBindings().createSubWindow({
    name: "r6_inv_b_deferred",
    windowId: 75,
    independent: true,
    nativeModuleName: "r6_inv_b",
    show: false,
  });
  assert.equal(wmInv.isWindowCreationDeferred(75), true);

  // Close Ability A (the sole active stage in slot 0) before Ability B reaches registerUIAbilityStage.
  invA.xcomp.aboutToDisappear();
  invA.ability.onWindowStageDestroy();
  await invA.ability.onDestroy();
  assert.equal(
    wmInv.isWindowCreationDeferred(75),
    true,
    "Ability B deferred window must survive Ability A teardown while B's window-stage-create hook is pending",
  );

  // Release B's async hook so B completes registerUIAbilityStage, then show B's deferred window.
  releaseInvBHook();
  await abilityInvB.enqueueLifecycleOperation("drain-inv-b-stage", async () => {});
  assert.equal(wmInv.getWindow(0), winInvB);
  assert.equal(wmInv.isWindowCreationDeferred(75), true);

  const indepWin75 = createMockWindow({ nativeId: 937, name: "r6_indep_75" });
  const indepStage75 = createMockWindowStage(indepWin75);
  rt.platform.platformState.startAbilityHook = async (want) => {
    assert.equal(want.abilityName, "IndependentWindowAbilityInvB");
    await wmInv.attachAbilityWindow(
      want.parameters["openharmony.ability.windowId"],
      indepStage75,
      rt.platform.createMockAbilityContext(),
    );
  };
  wmInv.startDeferredWindowCreation(75);
  assert.equal(await invBDeferredPromise, 75);
  assert.equal(rt.platform.platformState.startAbilityCalls.length, 1);
  assert.equal(
    rt.platform.platformState.startAbilityCalls[0].context,
    abilityInvB.context,
    "surviving Ability B deferred window must launch via Ability B's context",
  );
  assert.equal(
    rt.platform.platformState.startAbilityCalls[0].want.abilityName,
    "IndependentWindowAbilityInvB",
    "surviving Ability B deferred window must launch via Ability B's independentWindowAbility",
  );
  rt.platform.platformState.startAbilityHook = null;
  rt.platform.platformState.startAbilityCalls.length = 0;
  await wmInv.destroyWindow(75);
  abilityInvB.onWindowStageDestroy();
  await abilityInvB.onDestroy();

  // 4. Delayed RECOVER arriving while already in immersive FULL_SCREEN must NOT clear
  // fullscreenRestoreStates, Float LocalStorage "fullscreen", or menubar visibility.
  resetFreshEnv(rt);
  const f = await setupFloatFixture(rt, {
    name: "r6_delayed_recover",
    windowId: 76,
    nativeId: 940,
    width: 640,
    height: 480,
    x: 90,
    y: 110,
    titleBarPx: 70,
    decorations: true,
  });
  try {
    const menubarEvents = [];
    const unregMenu = rt.ability.registerWindowMenuBar(
      f.floatWin,
      globalThis.wrapBuilder(() => {}),
      {
        onKeyPreIme: () => false,
        onMenubarVisibility: (wid, vis) => menubarEvents.push({ wid, vis }),
        onMenuShown() {},
      },
      76,
    );
    const rectEvents = [];
    const onRect = (ev) => {
      if (ev.windowId === 76) rectEvents.push(ev);
    };
    f.wm.registerRectChangeCallback(onRect);

    f.floatWin.maximize = async (presentation) => {
      f.floatWin.__counters.maximize.push(presentation);
      f.floatWin.__state.windowRect = { left: 0, top: 0, width: 1920, height: 1080 };
      f.floatWin.__state.drawableRect = { left: 0, top: 0, width: 1920, height: 1080 };
      f.floatWin.__state.status = rt.platform.window.WindowStatusType.FULL_SCREEN;
      // Title bar unmounts when fullscreen becomes true.
      f.floatWin.__setTitleBarNode(76, null);
    };

    await f.host.setFullscreen(76, true);
    assert.equal(f.floatWin.__state.loadedStorage.get("fullscreen"), true);
    assert.deepEqual(menubarEvents, [{ wid: 76, vis: false }]);

    // Emit delayed RECOVER from an earlier transition while status is still FULL_SCREEN.
    f.floatWin.__emit("windowRectChange", {
      reason: rt.platform.window.RectChangeReason.RECOVER,
      rect: { left: 0, top: 0, width: 1920, height: 1080 },
    });

    assert.equal(
      f.floatWin.__state.loadedStorage.get("fullscreen"),
      true,
      "delayed RECOVER during FULL_SCREEN must NOT reset Float fullscreen flag",
    );
    assert.deepEqual(
      menubarEvents,
      [{ wid: 76, vis: false }],
      "delayed RECOVER during FULL_SCREEN must NOT falsely show menubar",
    );
    assert.equal(
      rectEvents.some((ev) => ev.reason === rt.platform.window.RectChangeReason.RECOVER),
      true,
      "original RECOVER windowRectChange event must still be delivered",
    );
    // Client-rects query must still succeed with 0 CSD deduction.
    const fsClient = await f.host.clientRects(76);
    assert.deepEqual({ ...fsClient.clientRect }, { left: 0, top: 0, width: 1920, height: 1080 });

    // Exiting fullscreen must still restore the saved pre-fullscreen bounds via recover().
    await f.host.setFullscreen(76, false);
    assert.equal(f.floatWin.__counters.recover, 1);
    assert.deepEqual(f.floatWin.__counters.resize.at(-1), { width: 640, height: 480 });
    assert.deepEqual(f.floatWin.__counters.moveWindowTo.at(-1), { x: 90, y: 110 });
    assert.equal(f.floatWin.__state.loadedStorage.get("fullscreen"), false);

    f.wm.unregisterRectChangeCallback(onRect);
    unregMenu();
  } finally {
    await f.host.dispose();
  }
});
