const test = require("node:test");
const assert = require("node:assert/strict");
const {
  existsSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} = require("node:fs");
const { tmpdir } = require("node:os");
const { join, resolve } = require("node:path");

const repoRoot = resolve(__dirname, "..");
const demoDir = join(repoRoot, "demo");
const etsDir = join(demoDir, "entry/src/main/ets");

async function smokeLib() {
  return import("./demo-smoke-lib.mjs");
}

function fixtureLayout() {
  return {
    attributes: { type: "root", bounds: "[0,0][1080,2400]" },
    children: [
      {
        attributes: {
          type: "Text",
          text: "Run login",
          bounds: "[10,10][100,100]",
          clickable: false,
        },
        children: [],
      },
      {
        attributes: {
          type: "Scroll",
          text: "",
          bounds: "[20,500][1060,2300]",
          clickable: false,
        },
        children: [
          {
            attributes: {
              type: "Button",
              text: "Run login",
              bounds: "[100,600][500,700]",
              clickable: true,
            },
            children: [],
          },
          {
            attributes: {
              type: "Button",
              text: "Other",
              bounds: "[500,600][900,700]",
              clickable: true,
            },
            children: [],
          },
        ],
      },
    ],
  };
}

function collectCheckIds() {
  const ids = [];
  const scan = (directory) => {
    for (const entry of readdirSync(directory, { withFileTypes: true })) {
      const fullPath = join(directory, entry.name);
      if (entry.isDirectory()) {
        scan(fullPath);
      } else if (entry.name.endsWith(".ets")) {
        const source = readFileSync(fullPath, "utf8");
        for (const match of source.matchAll(/checkId:\s*"([A-Z]+-\d+)"/g)) {
          ids.push(match[1]);
        }
      }
    }
  };
  scan(etsDir);
  return ids;
}

function loadColors(relativePath) {
  const document = JSON.parse(readFileSync(join(etsDir, "..", "resources", relativePath), "utf8"));
  return Object.fromEntries(document.color.map((entry) => [entry.name, entry.value]));
}

function loadStrings(locale) {
  const file = join(demoDir, "entry/src/main/resources", locale, "element/string.json");
  const document = JSON.parse(readFileSync(file, "utf8"));
  return Object.fromEntries(document.string.map((entry) => [entry.name, entry.value]));
}

function collectEtsFiles(directory) {
  const files = [];
  for (const entry of readdirSync(directory, { withFileTypes: true })) {
    const fullPath = join(directory, entry.name);
    if (entry.isDirectory()) {
      files.push(...collectEtsFiles(fullPath));
    } else if (entry.name.endsWith(".ets")) {
      files.push(fullPath);
    }
  }
  return files;
}

function contrastRatio(foreground, background) {
  const luminance = (hex) => {
    const channels = [1, 3, 5]
      .map((offset) => parseInt(hex.slice(offset, offset + 2), 16) / 255)
      .map((value) => (value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4));
    return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2];
  };
  const first = luminance(foreground);
  const second = luminance(background);
  return (Math.max(first, second) + 0.05) / (Math.min(first, second) + 0.05);
}

test("smoke layout helpers find the clickable button and ignore matching plain text", async () => {
  const { findButton, boundsCenter } = await smokeLib();
  const button = findButton(fixtureLayout(), ["Run login"]);
  assert.ok(button);
  assert.equal(button.clickable, true);
  assert.deepEqual(boundsCenter(button.bounds), {
    x: 300,
    y: 650,
    x1: 100,
    y1: 600,
    x2: 500,
    y2: 700,
  });
});

test("smoke layout helpers reject malformed bounds and locate the scroll container", async () => {
  const { boundsCenter, findScroll } = await smokeLib();
  assert.throws(() => boundsCenter("not-bounds"), /Invalid layout bounds/);
  assert.equal(findScroll(fixtureLayout()).bounds, "[20,500][1060,2300]");
});

test("smoke button lookup follows Resource-backed button labels rendered as child text", async () => {
  const { findButton, boundsCenter } = await smokeLib();
  const layout = {
    attributes: { type: "root", bounds: "[0,0][1080,2400]" },
    children: [
      {
        attributes: { type: "Button", text: "", bounds: "[100,600][500,744]", clickable: true },
        children: [
          {
            attributes: { type: "Text", text: "运行登录", bounds: "[150,620][450,720]" },
            children: [],
          },
        ],
      },
    ],
  };
  const button = findButton(layout, ["Run login", "运行登录"]);
  assert.ok(button);
  assert.deepEqual(boundsCenter(button.bounds), {
    x: 300,
    y: 672,
    x1: 100,
    y1: 600,
    x2: 500,
    y2: 744,
  });
});

test("smoke button lookup accepts string booleans emitted by uitest JSON", async () => {
  const { findButton } = await smokeLib();
  const layout = {
    attributes: { type: "root", bounds: "[0,0][1080,2400]" },
    children: [
      {
        attributes: {
          type: "Button",
          text: "运行登录",
          bounds: "[74,1804][263,1903]",
          clickable: "true",
        },
        children: [],
      },
    ],
  };
  assert.ok(findButton(layout, ["Run login", "运行登录"]));
});

test("smoke button lookup ignores buttons scrolled outside the current screen bounds", async () => {
  const { findButton } = await smokeLib();
  const layout = {
    attributes: { type: "root", bounds: "[0,0][1080,2400]" },
    children: [
      {
        attributes: {
          type: "Button",
          text: "Run login",
          bounds: "[100,2450][500,2550]",
          clickable: "true",
        },
        children: [],
      },
    ],
  };
  assert.equal(findButton(layout, ["Run login"]), null);
});

test("demo check IDs are unique and documented in the test map", () => {
  const ids = collectCheckIds();
  assert.ok(ids.length >= 18, `expected at least 18 check IDs, got ${ids.length}`);
  assert.equal(new Set(ids).size, ids.length, "check IDs must be unique");
  const english = readFileSync(join(demoDir, "README.md"), "utf8");
  const chinese = readFileSync(join(demoDir, "README.zh-CN.md"), "utf8");
  assert.match(english, /^English \| \[简体中文\]\(README\.zh-CN\.md\)$/m);
  assert.match(chinese, /^\[English\]\(README\.md\) \| 简体中文$/m);
  for (const name of ["README.md", "README.zh-CN.md"]) {
    const readme = name === "README.md" ? english : chinese;
    for (const id of ids) {
      assert.ok(readme.includes(`| ${id} |`), `demo/${name} test map is missing ${id}`);
    }
  }
});

function extractDemoCardBlocks(source) {
  const blocks = [];
  const pattern = /\b(?:FullDemoCard|DemoCard)\(\{/g;
  for (const match of source.matchAll(pattern)) {
    let depth = 0;
    const start = match.index + match[0].length - 2; // points at '('
    for (let index = start; index < source.length; index += 1) {
      const ch = source[index];
      if (ch === "(") {
        depth += 1;
      } else if (ch === ")") {
        depth -= 1;
        if (depth === 0) {
          blocks.push(source.slice(start + 2, index - 1));
          break;
        }
      }
    }
  }
  return blocks;
}

test("every demo card has a non-empty technical reference and localized label", () => {
  const ids = collectCheckIds();
  const referenceIds = new Set();
  for (const file of collectEtsFiles(etsDir)) {
    const source = readFileSync(file, "utf8");
    for (const body of extractDemoCardBlocks(source)) {
      const checkMatch = /checkId:\s*"([A-Z]+-\d+)"/.exec(body);
      const refMatch = /reference:\s*\n?\s*"([^"]+)"/.exec(body);
      if (checkMatch && refMatch && refMatch[1].trim().length > 0) {
        referenceIds.add(checkMatch[1]);
      }
    }
  }
  assert.equal(
    referenceIds.size,
    ids.length,
    `expected a reference on every DemoCard, got ${referenceIds.size}/${ids.length}`,
  );
  for (const [locale, strings] of Object.entries({
    base: loadStrings("base"),
    en_US: loadStrings("en_US"),
    zh_CN: loadStrings("zh_CN"),
  })) {
    assert.ok(strings.demo_reference_label?.trim(), `${locale} is missing demo_reference_label`);
  }
});

test("the shared detail toggle hides both metadata blocks and the slim title header stays above tabs", () => {
  const header = readFileSync(join(etsDir, "components/AppHeader.ets"), "utf8");
  const card = readFileSync(join(etsDir, "components/DemoCard.ets"), "utf8");
  const index = readFileSync(join(etsDir, "pages/Index.ets"), "utf8");
  assert.match(header, /@StorageLink\("demoShowDetails"\)\s+showDetails: boolean/);
  assert.match(header, /\.id\("toggle-card-details"\)/);
  assert.match(card, /this\.showDetails && this\.verify !== ""/);
  assert.match(card, /this\.showDetails && this\.reference !== ""/);
  assert.match(index, /AppHeader\(\{ apiVersion: deviceInfo\.sdkApiVersion \}\)/);
  assert.ok(
    index.indexOf("AppHeader({") < index.indexOf("TabBar({"),
    "AppHeader must appear before the pinned TabBar",
  );
  assert.match(index, /AppStorage\.setOrCreate\("demoShowDetails", true\)/);
  for (const name of ["BridgeTab.ets", "WebviewTab.ets", "PlatformTab.ets", "ResourceTab.ets"]) {
    const tab = readFileSync(join(etsDir, "tabs", name), "utf8");
    assert.doesNotMatch(tab, /AppHeader\(/);
  }
  for (const [locale, strings] of Object.entries({
    base: loadStrings("base"),
    en_US: loadStrings("en_US"),
    zh_CN: loadStrings("zh_CN"),
  })) {
    assert.ok(strings.demo_details_hide?.trim(), `${locale} is missing demo_details_hide`);
    assert.ok(strings.demo_details_show?.trim(), `${locale} is missing demo_details_show`);
  }
});

test("base and dark themes define the same color keys with accessible text contrast", () => {
  const base = loadColors("base/element/color.json");
  const dark = loadColors("dark/element/color.json");
  assert.deepEqual(Object.keys(dark).sort(), Object.keys(base).sort());

  const pairs = [
    ["text_primary", "card_bg"],
    ["text_secondary", "card_bg"],
    ["text_hint", "card_bg"],
    ["text_hint", "surface_bg"],
    ["accent", "card_bg"],
    ["accent", "action_bg"],
    ["text_secondary", "verify_bg"],
    ["text_secondary", "tab_bg"],
    ["hero_text", "hero_bg"],
    ["hero_muted", "hero_bg"],
    ["status_running", "status_running_bg"],
    ["status_success", "status_success_bg"],
    ["status_error", "status_error_bg"],
    ["status_idle", "status_idle_bg"],
    ["tab_selected_text", "tab_selected_bg"],
  ];
  for (const [themeName, colors] of [
    ["base", base],
    ["dark", dark],
  ]) {
    for (const [foreground, background] of pairs) {
      const ratio = contrastRatio(colors[foreground], colors[background]);
      assert.ok(
        ratio >= 4.5,
        `${themeName} ${foreground}/${background} contrast ${ratio.toFixed(2)} is below 4.5`,
      );
    }
  }
});

test("interactive targets use at least 44vp and both tabs share the themed selected colors", () => {
  const card = readFileSync(join(etsDir, "components/DemoCard.ets"), "utf8");
  const tabs = readFileSync(join(etsDir, "components/TabBar.ets"), "utf8");
  assert.match(card, /Button\(button\.label\)[\s\S]*?\.height\(44\)/);
  assert.match(tabs, /Button\(label\)[\s\S]*?\.height\(44\)/);
  assert.match(tabs, /app\.color\.tab_selected_bg/);
  assert.match(tabs, /app\.color\.tab_selected_text/);
});

test("demo string references exist in base, en_US, and zh_CN; tab copy has no hardcoded fields", () => {
  const locales = {
    base: loadStrings("base"),
    en_US: loadStrings("en_US"),
    zh_CN: loadStrings("zh_CN"),
  };
  const references = new Set();
  for (const file of collectEtsFiles(etsDir)) {
    const source = readFileSync(file, "utf8");
    for (const match of source.matchAll(/app\.string\.(demo_[a-z0-9_]+)/g)) {
      references.add(match[1]);
    }
  }
  assert.ok(
    references.size >= 100,
    `expected at least 100 demo string references, got ${references.size}`,
  );
  for (const [locale, strings] of Object.entries(locales)) {
    for (const key of references) {
      assert.ok(
        typeof strings[key] === "string" && strings[key].trim().length > 0,
        `${locale} is missing non-empty string ${key}`,
      );
    }
  }
  for (const name of [
    "BridgeTab.ets",
    "WebviewTab.ets",
    "PlatformTab.ets",
    "ResourceTab.ets",
    "SubWindowPage.ets",
  ]) {
    const file =
      name === "SubWindowPage.ets" ? join(etsDir, "pages", name) : join(etsDir, "tabs", name);
    const source = readFileSync(file, "utf8");
    assert.doesNotMatch(
      source,
      /\b(?:title|description|verify):\s*"/,
      `${name} still has hardcoded card copy`,
    );
    assert.doesNotMatch(source, /new DemoButton\("/, `${name} still has hardcoded button copy`);
  }
});

function collectRenderedTargetIds() {
  const ids = new Set();
  const demoCardSource = readFileSync(join(etsDir, "components/DemoCard.ets"), "utf8");
  assert.match(
    demoCardSource,
    /\.id\(`\$\{this\.checkId\}-action-\$\{index\}`\)/,
    "DemoCard must assign `<checkId>-action-<index>` IDs to its buttons",
  );
  for (const file of collectEtsFiles(etsDir)) {
    const source = readFileSync(file, "utf8");
    for (const idCall of source.matchAll(/\.id\(([\s\S]*?)\)/g)) {
      const expr = idCall[1];
      if (expr.includes("${")) {
        continue;
      }
      for (const literal of expr.matchAll(/"([^"]+)"/g)) {
        ids.add(literal[1]);
      }
    }
    for (const body of extractDemoCardBlocks(source)) {
      const checkMatch = /checkId:\s*"([A-Z]+-\d+)"/.exec(body);
      if (!checkMatch) {
        continue;
      }
      const buttonCount = [...body.matchAll(/new DemoButton\(/g)].length;
      for (let index = 0; index < buttonCount; index += 1) {
        ids.add(`${checkMatch[1]}-action-${index}`);
      }
    }
  }
  return ids;
}

test("all checked-in demo scenarios validate, match rendered target IDs, and reject malformed steps", async () => {
  const { parseSmokeOptions, validateScenario } = await smokeLib();
  const scenariosDir = join(demoDir, "scenarios");
  const scenarioFiles = readdirSync(scenariosDir)
    .filter((name) => name.endsWith(".json"))
    .sort();
  assert.ok(
    scenarioFiles.length >= 13,
    `expected at least 13 checked-in scenarios, got ${scenarioFiles.length}`,
  );
  const renderedIds = collectRenderedTargetIds();
  for (const file of scenarioFiles) {
    const scenario = JSON.parse(readFileSync(join(scenariosDir, file), "utf8"));
    assert.doesNotThrow(() => validateScenario(scenario), `${file} failed schema validation`);
    assert.equal(`${scenario.name}.json`, file, `${file} name must match its filename`);
    for (const [index, step] of scenario.steps.entries()) {
      if (typeof step.id === "string") {
        assert.ok(
          renderedIds.has(step.id),
          `${file} step ${index + 1} targets unknown UI id ${step.id}`,
        );
      }
    }
  }
  const smoke = JSON.parse(readFileSync(join(scenariosDir, "bridge-lab-smoke.json"), "utf8"));
  assert.ok(smoke.steps.length >= 20);
  assert.throws(
    () => validateScenario({ name: "bad", steps: [{ action: "unknown" }] }),
    /unsupported action/,
  );
  assert.throws(
    () => validateScenario({ name: "bad", steps: [{ action: "click" }] }),
    /needs an id or text target/,
  );
  assert.throws(
    () => validateScenario({ name: "bad", steps: [{ action: "scroll", direction: "sideways" }] }),
    /scroll needs direction/,
  );
  assert.throws(
    () => validateScenario({ name: "bad", steps: [{ action: "screenshot", name: "../escape" }] }),
    /screenshot needs a simple filename/,
  );
  assert.throws(
    () => validateScenario({ name: "bad", steps: [{ action: "screenshot", name: ".." }] }),
    /screenshot needs a simple filename/,
  );
  assert.throws(
    () => validateScenario({ name: "bad", steps: [{ action: "screenshot", name: "..example" }] }),
    /screenshot needs a simple filename/,
  );
  const layoutScenario = JSON.parse(
    readFileSync(join(scenariosDir, "layout-options.json"), "utf8"),
  );
  const baseStrings = loadStrings("base");
  const enStrings = loadStrings("en_US");
  const zhStrings = loadStrings("zh_CN");
  const layoutWaitTexts = layoutScenario.steps
    .filter((step) => step.action === "waitForText" && Array.isArray(step.text))
    .map((step) => step.text);
  assert.deepEqual(layoutWaitTexts[0], [
    baseStrings.demo_what_verifies,
    zhStrings.demo_what_verifies,
  ]);
  assert.deepEqual(layoutWaitTexts[1], [
    baseStrings.demo_reference_label,
    zhStrings.demo_reference_label,
  ]);
  assert.deepEqual(layoutWaitTexts[2], [
    enStrings.demo_what_verifies,
    zhStrings.demo_what_verifies,
  ]);
  assert.doesNotThrow(() =>
    validateScenario({
      name: "alternatives",
      steps: [
        {
          action: "waitForText",
          text: ["first result", "second result"],
          scroll: "down",
        },
      ],
    }),
  );
  assert.throws(
    () =>
      validateScenario({
        name: "bad",
        steps: [{ action: "waitForText", text: ["ok"], scroll: "sideways" }],
      }),
    /waitForText scroll must be/,
  );
  assert.doesNotThrow(() =>
    validateScenario({
      name: "type",
      steps: [{ action: "inputText", id: "demo-search-input", text: "clipboard" }],
    }),
  );
  assert.throws(
    () =>
      validateScenario({ name: "bad", steps: [{ action: "inputText", id: "demo-search-input" }] }),
    /inputText needs a non-empty id and text/,
  );
  const parsed = parseSmokeOptions([
    "--",
    "--validate",
    "--scenario",
    "demo/scenarios/platform-safe.json",
  ]);
  assert.equal(parsed.validate, true);
  assert.equal(parsed.scenario, "demo/scenarios/platform-safe.json");
});

test("capability probes, WebView runtime routing, navigation slot, and sub-window search isolation match real contracts", () => {
  const capabilities = readFileSync(join(etsDir, "model/DemoCapabilities.ets"), "utf8");
  assert.match(capabilities, /SystemCapability\.AuthenticationServices\.HuaweiID\.Auth/);
  assert.match(capabilities, /SystemCapability\.AppGalleryService\.Distribution\.Update/);
  assert.doesNotMatch(capabilities, /SystemCapability\.Account\.AppAccount/);
  assert.doesNotMatch(capabilities, /SystemCapability\.Update\.UpdateService/);

  const webviewTab = readFileSync(join(etsDir, "tabs/WebviewTab.ets"), "utf8");
  assert.match(webviewTab, /this\.state\.activeTag = tag/);
  assert.match(webviewTab, /this\.mountWebview\(\s*DEMO_WEBVIEW_TAG/);
  assert.match(webviewTab, /this\.mountWebview\(\s*COMPOSED_WEBVIEW_TAG/);
  assert.match(webviewTab, /this\.mountWebview\(\s*BOTTOM_WEBVIEW_TAG/);
  assert.match(webviewTab, /demoWebviewSyncUrl\(this\.state\.activeTag\)/);

  const platformTab = readFileSync(join(etsDir, "tabs/PlatformTab.ets"), "utf8");
  assert.match(platformTab, /deviceInfo\.sdkApiVersion < 19/);

  const subWindow = readFileSync(join(etsDir, "pages/SubWindowPage.ets"), "utf8");
  assert.match(subWindow, /checkId:\s*"SUBWINDOW-01"[\s\S]*?searchable:\s*false/);

  const indexPage = readFileSync(join(etsDir, "pages/Index.ets"), "utf8");
  assert.match(indexPage, /NavigationBottomTabBarComponent\(\{\s*windowId:\s*0\s*\}\)/);
  assert.doesNotMatch(indexPage, /NavigationTopBarComponent/);
});

test("smoke layout helpers locate buttons by stable id and stay within the viewport", async () => {
  const { findButtonById } = await smokeLib();
  const layout = {
    attributes: { type: "root", bounds: "[0,0][1080,2400]" },
    children: [
      {
        attributes: {
          type: "Button",
          text: "运行登录",
          id: "BRIDGE-01-action-0",
          bounds: "[74,1804][263,1903]",
          clickable: "true",
        },
        children: [],
      },
      {
        attributes: {
          type: "Button",
          text: "隐藏按钮",
          id: "offscreen",
          bounds: "[74,2450][263,2550]",
          clickable: "true",
        },
        children: [],
      },
    ],
  };
  assert.ok(findButtonById(layout, "BRIDGE-01-action-0"));
  assert.equal(findButtonById(layout, "offscreen"), null);
  assert.equal(findButtonById(layout, "missing"), null);
});

test("smoke button lookup respects the active scroll clip instead of only the root bounds", async () => {
  const { findButtonById } = await smokeLib();
  const layout = {
    attributes: { type: "root", bounds: "[0,0][1080,2400]" },
    children: [
      {
        attributes: { type: "Scroll", bounds: "[20,500][1060,2300]" },
        children: [
          {
            attributes: {
              type: "Button",
              text: "完全可见",
              id: "fully-visible",
              bounds: "[74,2100][322,2200]",
              clickable: "true",
            },
          },
          {
            attributes: {
              type: "Button",
              text: "只露出一点",
              id: "clipped",
              bounds: "[74,2279][322,2300]",
              clickable: "true",
            },
          },
        ],
      },
    ],
  };
  assert.ok(findButtonById(layout, "fully-visible"));
  assert.equal(findButtonById(layout, "clipped"), null);
});

test("smoke deadline budgets shrink monotonically and screenshot publishing rejects active and dangling symlinks", async () => {
  const { publishStagedScreenshot, remainingBudgetMs } = await smokeLib();
  assert.equal(remainingBudgetMs(undefined, 60_000, 1_000), 60_000);
  assert.equal(remainingBudgetMs(16_000, 60_000, 1_000), 15_000);
  assert.equal(remainingBudgetMs(16_000, 60_000, 15_000), 1_000);
  assert.throws(() => remainingBudgetMs(16_000, 60_000, 16_000), /Step deadline expired/);
  assert.throws(() => remainingBudgetMs(16_000, 60_000, 16_500), /Step deadline expired/);

  const sandbox = mkdtempSync(join(tmpdir(), "demo-smoke-shot-test-"));
  try {
    const staged = join(sandbox, "staged.jpeg");
    const captureDir = join(sandbox, "captures");
    const outsideExisting = join(sandbox, "outside-existing.jpeg");
    const outsideMissing = join(sandbox, "outside-missing.jpeg");
    writeFileSync(staged, "jpeg-bytes");
    writeFileSync(outsideExisting, "keep-intact");

    const written = publishStagedScreenshot(staged, captureDir, "clean-shot");
    assert.equal(readFileSync(written, "utf8"), "jpeg-bytes");

    symlinkSync(outsideExisting, join(captureDir, "active-link.jpeg"));
    assert.throws(
      () => publishStagedScreenshot(staged, captureDir, "active-link"),
      /Refusing to overwrite|ELOOP/,
    );
    assert.equal(readFileSync(outsideExisting, "utf8"), "keep-intact");

    symlinkSync(outsideMissing, join(captureDir, "dangling-link.jpeg"));
    assert.throws(
      () => publishStagedScreenshot(staged, captureDir, "dangling-link"),
      /Refusing to overwrite|ELOOP/,
    );
    assert.equal(existsSync(outsideMissing), false);
  } finally {
    rmSync(sandbox, { recursive: true, force: true });
  }
});
