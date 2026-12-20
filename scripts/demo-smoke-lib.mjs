const BOUNDS_PATTERN = /^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$/;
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
    if (step.action === "screenshot" && !isNonEmptyString(step.name)) {
      throw new Error(`${where} screenshot needs a non-empty name`);
    }
    if (step.action === "wait" && (!Number.isFinite(step.ms) || step.ms <= 0)) {
      throw new Error(`${where} wait needs a positive ms value`);
    }
    if (step.action === "scroll" && step.direction !== "up" && step.direction !== "down") {
      throw new Error(`${where} scroll needs direction "up" or "down"`);
    }
    if (step.action === "inputText" && (!isNonEmptyString(step.id) || !isNonEmptyString(step.text))) {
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
