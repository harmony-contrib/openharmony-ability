#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync, unlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { setTimeout as delay } from "node:timers/promises";
import {
  boundsCenter,
  collectTexts,
  findButton,
  findButtonById,
  findNodeById,
  findScroll,
  findText,
  hasText,
  isValidScreenshotName,
  parseSmokeOptions,
  publishStagedScreenshot,
  remainingBudgetMs,
  validateScenario,
} from "./demo-smoke-lib.mjs";

// Single-column phone cards are taller than tablet grid rows, so locating a
// lower card needs more swipes than the original 12-swipe tablet budget.
const DEFAULT_MAX_SCROLLS = 32;

const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const demoDir = join(repoRoot, "demo");
const defaultScenario = "demo/scenarios/bridge-lab-smoke.json";
const hapPath = join(demoDir, "entry/build/default/outputs/default/entry-default-signed.hap");
const remoteLayout = "/data/local/tmp/openharmony-demo-smoke-layout.json";
const remoteShot = "/data/local/tmp/openharmony-demo-smoke.jpeg";
const localLayout = join(tmpdir(), `openharmony-demo-smoke-${process.pid}.json`);
const denyPermissionLabels = ["不允许", "Don't allow", "Not allow"];

const argv = process.argv.slice(2);
const usage = [
  "Usage: pnpm run demo:smoke -- [options]",
  "",
  "Options:",
  "  --scenario <path>   Scenario JSON (default: demo/scenarios/bridge-lab-smoke.json)",
  "  --device <id>      Device id when more than one is connected",
  "  --capture <dir>    Save screenshot steps under this directory",
  "  --build            Rebuild the signed HAP before installing",
  "  --skip-install     Use the installed HAP",
  "  --validate         Validate the scenario without touching a device",
  "  --list             Print the ordered steps without touching a device",
  "  --help             Show this help",
].join("\n");

let options;
try {
  options = parseSmokeOptions(argv, defaultScenario, usage);
} catch (error) {
  console.error(error.message);
  process.exit(1);
}
if (options.help) {
  console.log(usage);
  process.exit(0);
}

const DEFAULT_COMMAND_TIMEOUT_MS = 60_000;
const DEFAULT_CLEANUP_TIMEOUT_MS = 15_000;
const DEFAULT_BUILD_TIMEOUT_MS = 600_000;

function run(command, args, runOptions = {}) {
  const timeout = runOptions.timeoutMs ?? DEFAULT_COMMAND_TIMEOUT_MS;
  const result = spawnSync(command, args, {
    cwd: runOptions.cwd ?? repoRoot,
    env: runOptions.env ?? process.env,
    encoding: "utf8",
    timeout,
    windowsHide: true,
  });
  if (result.error) {
    if (result.error.code === "ETIMEDOUT") {
      throw new Error(`${command} ${args.join(" ")} timed out after ${timeout}ms`);
    }
    throw new Error(`Unable to start ${command}: ${result.error.message}`);
  }
  const output = `${result.stdout ?? ""}${result.stderr ?? ""}`.trim();
  if (result.status !== 0 && !runOptions.allowFailure) {
    throw new Error(`${command} ${args.join(" ")} failed (${result.status})\n${output}`);
  }
  return { status: result.status ?? 1, output };
}

function runShell(commandLine, runOptions = {}) {
  const timeout = runOptions.timeoutMs ?? DEFAULT_BUILD_TIMEOUT_MS;
  const result = spawnSync(commandLine, {
    cwd: runOptions.cwd ?? repoRoot,
    env: runOptions.env ?? process.env,
    encoding: "utf8",
    shell: true,
    timeout,
    windowsHide: true,
  });
  if (result.error) {
    if (result.error.code === "ETIMEDOUT") {
      throw new Error(`Build timed out after ${timeout}ms`);
    }
    throw new Error(`Unable to start build: ${result.error.message}`);
  }
  const output = `${result.stdout ?? ""}${result.stderr ?? ""}`.trim();
  if (result.status !== 0) {
    throw new Error(`Build failed (${result.status})\n${output}`);
  }
  return output;
}

function selectDevice() {
  if (options.device) {
    return options.device;
  }
  const output = run("hdc", ["list", "targets"]).output;
  const devices = [
    ...new Set(
      output
        .split(/\r?\n/)
        .map((line) => line.trim())
        .filter((line) => line.length > 0 && !line.startsWith("[")),
    ),
  ];
  if (devices.length !== 1) {
    throw new Error(
      devices.length === 0
        ? "No connected device. Unlock it and check `hdc list targets`, or pass --device."
        : `Found ${devices.length} devices; pass --device <id> to choose one.`,
    );
  }
  return devices[0];
}

let device = "";
let h = (..._args) => {
  throw new Error("No device selected");
};
let hTimed = (_timeoutMs, ..._args) => {
  throw new Error("No device selected");
};
let hDeadline = (_deadline, ..._args) => {
  throw new Error("No device selected");
};

function attachDevice() {
  device = selectDevice();
  hTimed = (timeoutMs, ...args) => run("hdc", ["-t", device, ...args], { timeoutMs }).output;
  hDeadline = (deadline, ...args) =>
    hTimed(remainingBudgetMs(deadline, DEFAULT_COMMAND_TIMEOUT_MS), ...args);
  h = (...args) => hTimed(DEFAULT_COMMAND_TIMEOUT_MS, ...args);
}

function loadScenario() {
  const scenarioPath = resolve(repoRoot, options.scenario);
  const scenario = JSON.parse(readFileSync(scenarioPath, "utf8"));
  validateScenario(scenario);
  return scenario;
}

function buildDemo() {
  if (!options.build) {
    return;
  }
  const env = { ...process.env };
  const windowsSdk = "C:\\Program Files\\Huawei\\DevEco Studio\\sdk";
  if (!env.DEVECO_SDK_HOME && process.platform === "win32" && existsSync(windowsSdk)) {
    env.DEVECO_SDK_HOME = windowsSdk;
  }
  if (!env.DEVECO_SDK_HOME) {
    throw new Error(
      "DEVECO_SDK_HOME is not set. Point it at the DevEco Studio SDK root, then rerun with --build.",
    );
  }
  const windowsHvigor = "C:\\Program Files\\Huawei\\DevEco Studio\\tools\\hvigor\\bin\\hvigorw.bat";
  const hvigor =
    process.platform === "win32" && existsSync(windowsHvigor) ? windowsHvigor : "hvigorw";
  const command = `"${hvigor}" assembleHap --mode module -p product=default -p module=entry@default -p buildMode=debug --no-daemon`;
  console.log("Building signed demo HAP...");
  runShell(command, { cwd: demoDir, env });
}

async function sleepUntil(ms, deadline) {
  if (deadline === undefined) {
    await delay(ms);
    return;
  }
  const remaining = deadline - Date.now();
  if (remaining <= 0) {
    return;
  }
  await delay(Math.min(ms, remaining));
}

async function dumpLayout(deadline) {
  hDeadline(deadline, "shell", `uitest dumpLayout -p ${remoteLayout}`);
  hDeadline(deadline, "file", "recv", remoteLayout, localLayout);
  return JSON.parse(readFileSync(localLayout, "utf8"));
}

async function waitForLayout(predicate, description, timeoutMs = 15000) {
  const deadline = Date.now() + timeoutMs;
  let lastError;
  while (Date.now() < deadline) {
    try {
      const layout = await dumpLayout(deadline);
      if (predicate(layout) && Date.now() <= deadline) {
        return layout;
      }
      const deny = findText(layout, denyPermissionLabels);
      if (deny && Date.now() < deadline) {
        const center = boundsCenter(deny.bounds);
        hDeadline(deadline, "shell", `uitest uiInput click ${center.x} ${center.y}`);
        console.log("  declined an OS permission prompt (the runner grants no permissions)");
        await sleepUntil(700, deadline);
        continue;
      }
    } catch (error) {
      lastError = error;
    }
    await sleepUntil(350, deadline);
  }
  throw new Error(
    `Timed out waiting for ${description}${lastError ? ` (${lastError.message})` : ""}`,
  );
}

function targetLabels(step) {
  if (step.text === undefined) {
    return null;
  }
  return Array.isArray(step.text) ? step.text : [step.text];
}

function findTargetButton(layout, step) {
  if (step.id !== undefined) {
    const button = findButtonById(layout, step.id);
    if (!button) {
      return null;
    }
    const labels = targetLabels(step);
    return labels === null || labels.includes(button.text) ? button : null;
  }
  return findButton(layout, targetLabels(step));
}

function swipeContent(layout, direction, deadline) {
  const scroll = findScroll(layout);
  if (!scroll) {
    return false;
  }
  const bounds = boundsCenter(scroll.bounds);
  const span = bounds.y2 - bounds.y1;
  const fromY =
    direction === "down"
      ? Math.round(bounds.y1 + span * 0.72)
      : Math.round(bounds.y1 + span * 0.35);
  const toY =
    direction === "down"
      ? Math.round(bounds.y1 + span * 0.35)
      : Math.round(bounds.y1 + span * 0.72);
  hDeadline(deadline, "shell", `uitest uiInput swipe ${bounds.x} ${fromY} ${bounds.x} ${toY} 700`);
  return true;
}

async function clickTarget(step) {
  let layout = await dumpLayout();
  let button = findTargetButton(layout, step);
  if (!button && step.scroll !== "none") {
    const maxScrolls = step.maxScrolls ?? DEFAULT_MAX_SCROLLS;
    for (const direction of ["down", "up"]) {
      for (let attempt = 0; attempt < maxScrolls && !button; attempt += 1) {
        if (!swipeContent(layout, direction)) {
          break;
        }
        await delay(450);
        layout = await dumpLayout();
        button = findTargetButton(layout, step);
      }
      if (button) {
        break;
      }
    }
  }
  if (!button) {
    const description = step.id ?? JSON.stringify(step.text);
    const visible = collectTexts(layout).slice(0, 60).join(" | ");
    throw new Error(`Button not found: ${description}. Visible text: ${visible}`);
  }
  const center = boundsCenter(button.bounds);
  h("shell", `uitest uiInput click ${center.x} ${center.y}`);
  await delay(step.waitMs ?? 600);
}

function saveDeviceScreenshot(directory, name, timeoutMs = DEFAULT_COMMAND_TIMEOUT_MS) {
  if (!isValidScreenshotName(name)) {
    throw new Error(`Invalid screenshot name: ${JSON.stringify(name)}`);
  }
  const stageDir = mkdtempSync(join(tmpdir(), "openharmony-demo-shot-"));
  const stagedPath = join(stageDir, `${name}.jpeg`);
  try {
    const deadline = Date.now() + timeoutMs;
    hDeadline(deadline, "shell", `snapshot_display -f ${remoteShot}`);
    hDeadline(deadline, "file", "recv", remoteShot, stagedPath);
    return publishStagedScreenshot(stagedPath, directory, name);
  } finally {
    rmSync(stageDir, { recursive: true, force: true });
  }
}

function capture(name) {
  if (!options.capture) {
    return;
  }
  const directory = resolve(repoRoot, options.capture);
  const target = saveDeviceScreenshot(directory, name);
  console.log(`  screenshot ${target}`);
}

async function waitForTextStep(step) {
  const labels = Array.isArray(step.text) ? step.text : [step.text];
  const matches = (layout) =>
    step.absent === true
      ? labels.every((label) => !hasText(layout, label))
      : labels.some((label) => hasText(layout, label));
  if (step.absent !== true && (step.scroll === "up" || step.scroll === "down")) {
    const deadline = Date.now() + (step.timeoutMs ?? 30000);
    const maxScrolls = step.maxScrolls ?? DEFAULT_MAX_SCROLLS;
    let attempts = 0;
    let lastError;
    while (Date.now() < deadline) {
      try {
        const layout = await dumpLayout(deadline);
        if (matches(layout) && Date.now() <= deadline) {
          return;
        }
        const deny = findText(layout, denyPermissionLabels);
        if (deny && Date.now() < deadline) {
          const center = boundsCenter(deny.bounds);
          hDeadline(deadline, "shell", `uitest uiInput click ${center.x} ${center.y}`);
          console.log("  declined an OS permission prompt (the runner grants no permissions)");
          await sleepUntil(700, deadline);
          continue;
        }
        if (
          attempts < maxScrolls &&
          Date.now() < deadline &&
          swipeContent(layout, step.scroll, deadline)
        ) {
          attempts += 1;
          await sleepUntil(450, deadline);
        } else {
          await sleepUntil(350, deadline);
        }
      } catch (error) {
        lastError = error;
        await sleepUntil(200, deadline);
      }
    }
    throw new Error(
      `Timed out waiting for text ${JSON.stringify(labels)}${lastError ? ` (${lastError.message})` : ""}`,
    );
  }
  await waitForLayout(
    matches,
    `text ${step.absent === true ? "to be absent" : ""} ${JSON.stringify(labels)}`,
    step.timeoutMs ?? 15000,
  );
}

async function executeStep(step) {
  if (step.action === "launch") {
    h("shell", "aa force-stop com.ohos.ability_demo");
    const started = h("shell", "aa start -a EntryAbility -b com.ohos.ability_demo -m entry");
    if (!started.includes("start ability successfully")) {
      throw new Error(`Unable to start demo: ${started}`);
    }
    await delay(step.waitMs ?? 900);
    return;
  }
  if (step.action === "click") {
    await clickTarget(step);
    return;
  }
  if (step.action === "waitForText") {
    await waitForTextStep(step);
    return;
  }
  if (step.action === "waitForButton") {
    if (step.scroll === "up" || step.scroll === "down") {
      const deadline = Date.now() + (step.timeoutMs ?? 30000);
      const maxScrolls = step.maxScrolls ?? DEFAULT_MAX_SCROLLS;
      let attempts = 0;
      let layout = await dumpLayout();
      while (findTargetButton(layout, step) === null && Date.now() < deadline) {
        if (attempts < maxScrolls && swipeContent(layout, step.scroll)) {
          attempts += 1;
          await delay(450);
        } else {
          await delay(350);
        }
        layout = await dumpLayout();
      }
      if (findTargetButton(layout, step) === null) {
        throw new Error(`Timed out waiting for button ${step.id ?? JSON.stringify(step.text)}`);
      }
    } else {
      await waitForLayout(
        (layout) => findTargetButton(layout, step) !== null,
        `button ${step.id ?? JSON.stringify(step.text)}`,
        step.timeoutMs ?? 15000,
      );
    }
    return;
  }
  if (step.action === "screenshot") {
    capture(step.name);
    return;
  }
  if (step.action === "wait") {
    await delay(step.ms);
    return;
  }
  if (step.action === "inputText") {
    const layout = await dumpLayout();
    const node = findNodeById(layout, step.id);
    if (!node) {
      throw new Error(`Input not found: ${step.id}`);
    }
    const center = boundsCenter(node.bounds);
    h("shell", `uitest uiInput click ${center.x} ${center.y}`);
    await delay(200);
    const quoted = `'${step.text.replaceAll("'", "'\\''")}'`;
    h("shell", `uitest uiInput inputText ${center.x} ${center.y} ${quoted}`);
    await delay(step.waitMs ?? 400);
    return;
  }
  if (step.action === "scroll") {
    let layout = await dumpLayout();
    const before = collectTexts(layout).slice(0, 30).join("|");
    const retries = step.retries ?? 2;
    for (let attempt = 0; attempt <= retries; attempt += 1) {
      if (!swipeContent(layout, step.direction)) {
        throw new Error("Scrollable list not found");
      }
      await delay(step.waitMs ?? 500);
      layout = await dumpLayout();
      if (collectTexts(layout).slice(0, 30).join("|") !== before) {
        break;
      }
    }
    return;
  }
  throw new Error(`Unsupported scenario action: ${step.action}`);
}

function describeStep(step) {
  if (step.action === "launch") {
    return "launch demo";
  }
  if (step.action === "click" || step.action === "waitForButton") {
    return `${step.action} ${step.id ?? JSON.stringify(step.text)}`;
  }
  if (step.action === "waitForText") {
    return `wait ${step.absent === true ? "absent" : "text"} ${JSON.stringify(step.text)}`;
  }
  if (step.action === "screenshot") {
    return `screenshot ${step.name}`;
  }
  if (step.action === "wait") {
    return `wait ${step.ms}ms`;
  }
  if (step.action === "scroll") {
    return `scroll ${step.direction}`;
  }
  if (step.action === "inputText") {
    return `input text ${step.id} = ${JSON.stringify(step.text)}`;
  }
  return step.action;
}

let scenario;
let currentStep = -1;
try {
  scenario = loadScenario();
  console.log(`Scenario: ${scenario.name} (${scenario.steps.length} steps)`);
  if (options.validate || options.list) {
    if (options.validate) {
      console.log(`Scenario "${scenario.name}" is valid (${scenario.steps.length} steps).`);
    }
    if (options.list) {
      for (const [index, step] of scenario.steps.entries()) {
        console.log(`[${index + 1}/${scenario.steps.length}] ${describeStep(step)}`);
      }
    }
  } else {
    attachDevice();
    buildDemo();
    if (!options.skipInstall) {
      if (!existsSync(hapPath)) {
        throw new Error(
          `Signed HAP not found at ${hapPath}. Build it first or run: pnpm run demo:smoke -- --build`,
        );
      }
      console.log("Installing signed demo HAP...");
      h("install", "-r", hapPath);
    }
    for (const [index, step] of scenario.steps.entries()) {
      currentStep = index;
      console.log(`[${index + 1}/${scenario.steps.length}] ${describeStep(step)}`);
      await executeStep(step);
    }
    console.log(
      `Demo scenario "${scenario.name}" passed: ${scenario.steps.length}/${scenario.steps.length} steps`,
    );
  }
} catch (error) {
  const where =
    scenario && currentStep >= 0
      ? ` at step ${currentStep + 1} (${describeStep(scenario.steps[currentStep])})`
      : "";
  console.error(
    `\nDemo scenario ${scenario ? `"${scenario.name}" ` : ""}failed${where}: ${error.message}`,
  );
  try {
    const directory = join(repoRoot, "demo", "build");
    const target = saveDeviceScreenshot(
      directory,
      "demo-smoke-failure",
      DEFAULT_CLEANUP_TIMEOUT_MS,
    );
    console.error(`Failure screenshot: ${target}`);
  } catch {
    // A screenshot is best effort; preserve the original failure.
  }
  process.exitCode = 1;
} finally {
  try {
    hTimed(DEFAULT_CLEANUP_TIMEOUT_MS, "shell", `rm -f ${remoteLayout} ${remoteShot}`);
  } catch {
    // Device cleanup is best effort.
  }
  try {
    if (existsSync(localLayout)) {
      unlinkSync(localLayout);
    }
  } catch {
    // Local temp cleanup is best effort.
  }
}
