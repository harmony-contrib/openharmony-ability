#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, unlinkSync } from "node:fs";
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
  validateScenario,
} from "./demo-smoke-lib.mjs";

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
  'Usage: pnpm run demo:smoke -- [options]',
  '',
  'Options:',
  '  --scenario <path>   Scenario JSON (default: demo/scenarios/bridge-lab-smoke.json)',
  '  --device <id>      Device id when more than one is connected',
  '  --capture <dir>    Save screenshot steps under this directory',
  '  --build            Rebuild the signed HAP before installing',
  '  --skip-install     Use the installed HAP',
  '  --validate         Validate the scenario without touching a device',
  '  --list             Print the ordered steps without touching a device',
  '  --help             Show this help',
].join("\n");

function parseOptions(args) {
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
        throw new Error(`${argument} needs a value\n\n${usage}`);
      }
      parsed[argument.slice(2)] = value;
      index += 1;
    } else {
      throw new Error(`Unknown option: ${argument}\n\n${usage}`);
    }
  }
  return parsed;
}

let options;
try {
  options = parseOptions(argv);
} catch (error) {
  console.error(error.message);
  process.exit(1);
}
if (options.help) {
  console.log(usage);
  process.exit(0);
}

function run(command, args, runOptions = {}) {
  const result = spawnSync(command, args, {
    cwd: runOptions.cwd ?? repoRoot,
    env: runOptions.env ?? process.env,
    encoding: "utf8",
    windowsHide: true,
  });
  if (result.error) {
    throw new Error(`Unable to start ${command}: ${result.error.message}`);
  }
  const output = `${result.stdout ?? ""}${result.stderr ?? ""}`.trim();
  if (result.status !== 0 && !runOptions.allowFailure) {
    throw new Error(`${command} ${args.join(" ")} failed (${result.status})\n${output}`);
  }
  return { status: result.status ?? 1, output };
}

function runShell(commandLine, runOptions = {}) {
  const result = spawnSync(commandLine, {
    cwd: runOptions.cwd ?? repoRoot,
    env: runOptions.env ?? process.env,
    encoding: "utf8",
    shell: true,
    windowsHide: true,
  });
  if (result.error) {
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

function attachDevice() {
  device = selectDevice();
  h = (...args) => run("hdc", ["-t", device, ...args]).output;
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

async function dumpLayout() {
  h("shell", `uitest dumpLayout -p ${remoteLayout}`);
  h("file", "recv", remoteLayout, localLayout);
  return JSON.parse(readFileSync(localLayout, "utf8"));
}

async function waitForLayout(predicate, description, timeoutMs = 15000) {
  const deadline = Date.now() + timeoutMs;
  let lastError;
  while (Date.now() < deadline) {
    try {
      const layout = await dumpLayout();
      if (predicate(layout)) {
        return layout;
      }
      const deny = findText(layout, denyPermissionLabels);
      if (deny) {
        const center = boundsCenter(deny.bounds);
        h("shell", `uitest uiInput click ${center.x} ${center.y}`);
        console.log("  declined an OS permission prompt (the runner grants no permissions)");
        await delay(700);
        continue;
      }
    } catch (error) {
      lastError = error;
    }
    await delay(350);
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

function swipeContent(layout, direction) {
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
  h("shell", `uitest uiInput swipe ${bounds.x} ${fromY} ${bounds.x} ${toY} 700`);
  return true;
}

async function clickTarget(step) {
  let layout = await dumpLayout();
  let button = findTargetButton(layout, step);
  if (!button && step.scroll !== "none") {
    const maxScrolls = step.maxScrolls ?? 12;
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

function capture(name) {
  if (!options.capture) {
    return;
  }
  const directory = resolve(repoRoot, options.capture);
  mkdirSync(directory, { recursive: true });
  h("shell", `snapshot_display -f ${remoteShot}`);
  const target = join(directory, `${name}.jpeg`);
  h("file", "recv", remoteShot, target);
  console.log(`  screenshot ${target}`);
}

async function waitForTextStep(step) {
  const labels = Array.isArray(step.text) ? step.text : [step.text];
  const matches = (layout) =>
    step.absent === true
      ? labels.every((label) => !hasText(layout, label))
      : labels.some((label) => hasText(layout, label));
  if (step.absent !== true && (step.scroll === "up" || step.scroll === "down")) {
    const deadline = Date.now() + (step.timeoutMs ?? 15000);
    const maxScrolls = step.maxScrolls ?? 12;
    let attempts = 0;
    let layout = await dumpLayout();
    while (!matches(layout) && Date.now() < deadline) {
      const deny = findText(layout, denyPermissionLabels);
      if (deny) {
        const center = boundsCenter(deny.bounds);
        h("shell", `uitest uiInput click ${center.x} ${center.y}`);
        console.log("  declined an OS permission prompt (the runner grants no permissions)");
        await delay(700);
        layout = await dumpLayout();
        continue;
      }
      if (attempts < maxScrolls && swipeContent(layout, step.scroll)) {
        attempts += 1;
        await delay(450);
      } else {
        await delay(350);
      }
      layout = await dumpLayout();
    }
    if (!matches(layout)) {
      throw new Error(`Timed out waiting for text ${JSON.stringify(labels)}`);
    }
    return;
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
    await waitForLayout(
      (layout) => findTargetButton(layout, step) !== null,
      `button ${step.id ?? JSON.stringify(step.text)}`,
      step.timeoutMs ?? 15000,
    );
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
    mkdirSync(directory, { recursive: true });
    h("shell", `snapshot_display -f ${remoteShot}`);
    const target = join(directory, "demo-smoke-failure.jpeg");
    h("file", "recv", remoteShot, target);
    console.error(`Failure screenshot: ${target}`);
  } catch {
    // A screenshot is best effort; preserve the original failure.
  }
  process.exitCode = 1;
} finally {
  try {
    h("shell", `rm -f ${remoteLayout} ${remoteShot}`);
  } catch {
    // Device cleanup is best effort.
  }
  if (existsSync(localLayout)) {
    unlinkSync(localLayout);
  }
}
