import {
  closeSync,
  constants as fsConstants,
  lstatSync,
  mkdirSync,
  openSync,
  readFileSync,
  realpathSync,
  renameSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import { isAbsolute, join, relative, resolve } from "node:path";

const BOUNDS_PATTERN = /^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$/;
const SCREENSHOT_NAME_PATTERN = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;

export function isValidScreenshotName(value) {
  return typeof value === "string" && SCREENSHOT_NAME_PATTERN.test(value);
}

/** Compute remaining command timeout budget from an absolute deadline, rejecting expired budgets. */
export function remainingBudgetMs(deadline, defaultMs = 60_000, now = Date.now()) {
  if (deadline === undefined) {
    return defaultMs;
  }
  const remaining = deadline - now;
  if (remaining <= 0) {
    throw new Error("Step deadline expired");
  }
  return Math.min(defaultMs, remaining);
}

/**
 * Atomically publish a staged screenshot file into `directory/${name}.jpeg`, refusing
 * directory symlinks, existing file symlinks, dangling file symlinks, and non-regular targets.
 */
export function publishStagedScreenshot(stagedPath, directory, name) {
  if (!isValidScreenshotName(name)) {
    throw new Error(`Invalid screenshot name: ${JSON.stringify(name)}`);
  }
  mkdirSync(directory, { recursive: true });
  const dirStat = lstatSync(directory);
  if (dirStat.isSymbolicLink() || !dirStat.isDirectory()) {
    throw new Error(`Refusing non-directory screenshot root: ${directory}`);
  }
  const realDirectory = realpathSync(directory);
  const target = resolve(realDirectory, `${name}.jpeg`);
  const rel = relative(realDirectory, target);
  if (rel.startsWith("..") || isAbsolute(rel) || rel === "") {
    throw new Error(`Screenshot target escapes capture directory: ${target}`);
  }
  try {
    const existing = lstatSync(target);
    if (existing.isSymbolicLink() || !existing.isFile()) {
      throw new Error(`Refusing to overwrite non-regular screenshot target: ${target}`);
    }
  } catch (error) {
    if (error.code !== "ENOENT") {
      throw error;
    }
  }
  const bytes = readFileSync(stagedPath);
  const tempTarget = join(
    realDirectory,
    `.${name}.${process.pid}.${Date.now()}.${Math.random().toString(16).slice(2)}.tmp`,
  );
  const flags =
    fsConstants.O_WRONLY | fsConstants.O_CREAT | fsConstants.O_EXCL | (fsConstants.O_NOFOLLOW ?? 0);
  let fd;
  try {
    fd = openSync(tempTarget, flags, 0o644);
    writeFileSync(fd, bytes);
    closeSync(fd);
    fd = undefined;
    try {
      const recheck = lstatSync(target);
      if (recheck.isSymbolicLink() || !recheck.isFile()) {
        throw new Error(`Refusing to overwrite non-regular screenshot target: ${target}`);
      }
    } catch (error) {
      if (error.code !== "ENOENT") {
        throw error;
      }
    }
    renameSync(tempTarget, target);
  } catch (error) {
    if (fd !== undefined) {
      closeSync(fd);
    }
    try {
      unlinkSync(tempTarget);
    } catch {
      // Temp file cleanup is best effort.
    }
    throw error;
  }
  return target;
}
const SCENARIO_ACTIONS = new Set([
  "launch",
  "click",
  "waitForText",
  "waitForButton",
  "screenshot",
  "wait",
  "scroll",
  "inputText",
]);

function isNonEmptyString(value) {
  return typeof value === "string" && value.trim().length > 0;
}

function isNonEmptyStringList(value) {
  return Array.isArray(value) && value.length > 0 && value.every(isNonEmptyString);
}

/** Validate the JSON shape of a configurable click scenario before any device action runs. */
export function validateScenario(scenario) {
  if (scenario === null || typeof scenario !== "object" || Array.isArray(scenario)) {
    throw new Error("Scenario must be an object");
  }
  if (!isNonEmptyString(scenario.name)) {
    throw new Error("Scenario needs a non-empty name");
  }
  if (!Array.isArray(scenario.steps) || scenario.steps.length === 0) {
    throw new Error("Scenario needs at least one step");
  }
  for (const [index, step] of scenario.steps.entries()) {
    const where = `step ${index + 1}`;
    if (step === null || typeof step !== "object" || Array.isArray(step)) {
      throw new Error(`${where} must be an object`);
    }
    if (!SCENARIO_ACTIONS.has(step.action)) {
      throw new Error(`${where} has unsupported action ${JSON.stringify(step.action)}`);
    }
    if (step.action === "click" || step.action === "waitForButton") {
      if (
        !isNonEmptyString(step.id) &&
        !isNonEmptyStringList(step.text) &&
        !isNonEmptyString(step.text)
      ) {
        throw new Error(`${where} ${step.action} needs an id or text target`);
      }
    }
    if (
      step.action === "waitForText" &&
      !isNonEmptyString(step.text) &&
      !isNonEmptyStringList(step.text)
    ) {
      throw new Error(`${where} waitForText needs non-empty text or a non-empty list of texts`);
    }
    if (step.action === "screenshot") {
      if (!isValidScreenshotName(step.name)) {
        throw new Error(
          `${where} screenshot needs a simple filename matching ${SCREENSHOT_NAME_PATTERN}`,
        );
      }
    }
    if (step.action === "wait" && (!Number.isFinite(step.ms) || step.ms <= 0)) {
      throw new Error(`${where} wait needs a positive ms value`);
    }
    if (step.action === "scroll" && step.direction !== "up" && step.direction !== "down") {
      throw new Error(`${where} scroll needs direction "up" or "down"`);
    }
    if (
      step.action === "inputText" &&
      (!isNonEmptyString(step.id) || !isNonEmptyString(step.text))
    ) {
      throw new Error(`${where} inputText needs a non-empty id and text`);
    }
    if (
      (step.action === "click" || step.action === "waitForText") &&
      step.scroll !== undefined &&
      step.scroll !== "up" &&
      step.scroll !== "down" &&
      !(step.action === "click" && step.scroll === "none")
    ) {
      throw new Error(`${where} ${step.action} scroll must be "up" or "down"`);
    }
  }
  return scenario;
}

/** Visit every attributes object in a `uitest dumpLayout` result (one root or an array of roots). */
export function walkNodes(root, visitor) {
  const visit = (value) => {
    if (Array.isArray(value)) {
      for (const item of value) {
        visit(item);
      }
      return;
    }
    if (value === null || typeof value !== "object") {
      return;
    }
    if (value.attributes && typeof value.attributes === "object") {
      visitor(value.attributes, value);
    }
    if (Array.isArray(value.children)) {
      for (const child of value.children) {
        visit(child);
      }
    }
  };
  visit(root);
}

/** Parse `[x1,y1][x2,y2]` and return its integer center for `uitest uiInput click`. */
export function boundsCenter(bounds) {
  const match = BOUNDS_PATTERN.exec(String(bounds ?? "").trim());
  if (!match) {
    throw new Error(`Invalid layout bounds: ${String(bounds)}`);
  }
  const [x1, y1, x2, y2] = match.slice(1).map(Number);
  return {
    x: Math.round((x1 + x2) / 2),
    y: Math.round((y1 + y2) / 2),
    x1,
    y1,
    x2,
    y2,
  };
}

function intersectBounds(first, second) {
  const left = Math.max(first.x1, second.x1);
  const top = Math.max(first.y1, second.y1);
  const right = Math.min(first.x2, second.x2);
  const bottom = Math.min(first.y2, second.y2);
  return left < right && top < bottom
    ? {
        x: Math.round((left + right) / 2),
        y: Math.round((top + bottom) / 2),
        x1: left,
        y1: top,
        x2: right,
        y2: bottom,
      }
    : null;
}

function findButtonBy(layout, predicate) {
  let found = null;
  const visit = (value, clip) => {
    if (found !== null || value === null || typeof value !== "object") {
      return;
    }
    if (Array.isArray(value)) {
      for (const item of value) {
        visit(item, clip);
      }
      return;
    }
    const attributes = value.attributes;
    let nextClip = clip;
    if (attributes) {
      try {
        const bounds = boundsCenter(attributes.bounds);
        nextClip = clip === null ? bounds : intersectBounds(clip, bounds);
      } catch {
        // Nodes without layout bounds do not narrow the visible clip rectangle.
      }
      if (nextClip !== null && predicate(attributes, value)) {
        const center = boundsCenter(attributes.bounds);
        if (
          center.x >= nextClip.x1 &&
          center.x <= nextClip.x2 &&
          center.y >= nextClip.y1 + 12 &&
          center.y <= nextClip.y2 - 12
        ) {
          found = attributes;
          return;
        }
      }
    }
    if (Array.isArray(value.children)) {
      for (const child of value.children) {
        visit(child, nextClip);
      }
    }
  };
  visit(layout, null);
  return found;
}

/** Find a clickable ArkUI button whose displayed text exactly matches one of `labels`. */
export function findButton(layout, labels) {
  const accepted = new Set(Array.isArray(labels) ? labels : [labels]);
  const hasLabelText = (node) => {
    if (node === null || typeof node !== "object") {
      return false;
    }
    if (Array.isArray(node)) {
      return node.some(hasLabelText);
    }
    if (node.attributes && accepted.has(node.attributes.text)) {
      return true;
    }
    return Array.isArray(node.children) && node.children.some(hasLabelText);
  };
  return findButtonBy(
    layout,
    (attributes, value) =>
      attributes &&
      (attributes.clickable === true || attributes.clickable === "true") &&
      String(attributes.type).toLowerCase() === "button" &&
      (accepted.has(attributes.text) || hasLabelText(value)),
  );
}

/** Find a visible clickable button by the stable `.id(...)` rendered into uitest's `id` attribute. */
export function findButtonById(layout, id) {
  return findButtonBy(
    layout,
    (attributes) =>
      attributes.id === id &&
      String(attributes.type).toLowerCase() === "button" &&
      (attributes.clickable === true || attributes.clickable === "true"),
  );
}

/** Find a visible node (input, text, etc.) by its stable `.id(...)` value. */
export function findNodeById(layout, id) {
  return findButtonBy(layout, (attributes) => attributes.id === id);
}

/** Find a node whose text exactly matches one of `labels`. */
export function findText(layout, labels) {
  const accepted = new Set(Array.isArray(labels) ? labels : [labels]);
  let found = null;
  walkNodes(layout, (attributes) => {
    if (found === null && accepted.has(attributes.text)) {
      found = attributes;
    }
  });
  return found;
}

/** True when any node contains `needle`. */
export function hasText(layout, needle) {
  let found = false;
  walkNodes(layout, (attributes) => {
    if (!found && typeof attributes.text === "string" && attributes.text.includes(needle)) {
      found = true;
    }
  });
  return found;
}

/** Return all visible text values in layout order; useful in failure messages and tests. */
export function collectTexts(layout) {
  const texts = [];
  walkNodes(layout, (attributes) => {
    if (typeof attributes.text === "string" && attributes.text.length > 0) {
      texts.push(attributes.text);
    }
  });
  return texts;
}

/** Find the first vertical scroll container so swipes stay inside the list instead of the fixed preview. */
export function findScroll(layout) {
  let found = null;
  walkNodes(layout, (attributes) => {
    if (found === null && String(attributes.type) === "Scroll") {
      found = attributes;
    }
  });
  return found;
}

/** Parse CLI arguments for `demo-smoke.mjs`, tolerating pnpm's forwarded `--` separator. */
export function parseSmokeOptions(
  args,
  defaultScenario = "demo/scenarios/bridge-lab-smoke.json",
  usage = "",
) {
  const suffix = usage ? `\n\n${usage}` : "";
  const parsed = {
    build: false,
    skipInstall: false,
    validate: false,
    list: false,
    help: false,
    device: undefined,
    capture: undefined,
    scenario: defaultScenario,
  };
  for (let index = 0; index < args.length; index += 1) {
    const argument = args[index];
    if (argument === "--") {
      continue;
    }
    if (argument === "--build") {
      parsed.build = true;
    } else if (argument === "--skip-install") {
      parsed.skipInstall = true;
    } else if (argument === "--validate") {
      parsed.validate = true;
    } else if (argument === "--list") {
      parsed.list = true;
    } else if (argument === "--help") {
      parsed.help = true;
    } else if (argument === "--device" || argument === "--capture" || argument === "--scenario") {
      const value = args[index + 1];
      if (!value || value.startsWith("--")) {
        throw new Error(`${argument} needs a value${suffix}`);
      }
      parsed[argument.slice(2)] = value;
      index += 1;
    } else {
      throw new Error(`Unknown option: ${argument}${suffix}`);
    }
  }
  return parsed;
}
