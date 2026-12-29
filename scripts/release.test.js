const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { test } = require("node:test");

// The OHPM registry checks these documents even when local prepublish succeeds.
test("HAR documentation contains the install command and current release", () => {
  const root = path.resolve(__dirname, "..");
  const plugins = fs.readdirSync(path.join(root, "plugins")).map((name) => `plugins/${name}`);
  const missing = [];
  for (const dir of ["native_ability", ...plugins]) {
    const manifest = path.join(root, dir, "oh-package.json5");
    if (!fs.existsSync(manifest)) continue;
    const content = fs.readFileSync(manifest, "utf8");
    // Match top-level fields like sync-release.js, excluding author.name.
    if (/^  "publish"\s*:\s*false/m.test(content)) continue;
    const name = content.match(/^  "name"\s*:\s*"([^"]+)"/m)?.[1];
    const version = content.match(/^  "version"\s*:\s*"([^"]+)"/m)?.[1];
    assert.ok(name && version, `Missing package name or version in ${dir}`);
    const readme = fs.readFileSync(path.join(root, dir, "README.md"), "utf8");
    const commands = readme.matchAll(/\bohpm\s+(?:i|install)\s+([\w@./-]+)/g);
    if (!Array.from(commands).some((match) => match[1] === name)) {
      missing.push(`${dir}/README.md needs "ohpm install ${name}"`);
    }
    const changelog = fs.readFileSync(path.join(root, dir, "CHANGELOG.md"), "utf8");
    if (!changelog.split("\n").some((line) => line.startsWith(`## [${version}]`))) {
      missing.push(`${dir}/CHANGELOG.md needs a release heading for ${version}`);
    }
  }
  assert.deepEqual(missing, []);
});

// Exercise the real release scripts and Git branches against a local bare remote.
// Only OHPM, formatting and GitHub calls are replaced, so no packages or PRs are published.
const mockCommands = ["ohpm-rs", "pnpm", "gh"];
const mockCli = `#!/usr/bin/env node
const fs = require("node:fs");
const path = require("node:path");
const args = process.argv.slice(2);
const stateFile = process.env.HAR_RELEASE_TEST_STATE;
const state = JSON.parse(fs.readFileSync(stateFile, "utf8"));
const command = path.basename(process.argv[1], ".js");
state.calls.push({ command, args });
function value(flag) { return args[args.indexOf(flag) + 1]; }
function output(value) { console.log(JSON.stringify(value)); }
if (command === "ohpm-rs") {
  if (args[0] === "version") {
    const filter = value("--filter").split(",");
    for (const dir of ["native_ability", ...fs.readdirSync("plugins").map(name => "plugins/" + name)]) {
      const file = path.join(dir, "oh-package.json5");
      const manifest = JSON.parse(fs.readFileSync(file, "utf8"));
      if (filter.includes(manifest.name)) {
        manifest.version = args[1];
        fs.writeFileSync(file, JSON.stringify(manifest, null, 2) + "\\n");
      }
    }
  } else if (args[0] === "install" && args.includes("--lockfile-only")) {
    const dir = value("--prefix");
    const manifest = JSON.parse(fs.readFileSync(path.join(dir, "oh-package.json5"), "utf8"));
    fs.writeFileSync(path.join(dir, "oh-package-lock.json5"), manifest.version + "\\n");
  } else {
    throw new Error("Unexpected OHPM call: " + args.join(" "));
  }
} else if (command === "gh") {
  if (args[1] === "list") {
    output(state.prs.filter(pr => pr.open && pr.head === value("--head") && pr.base === value("--base")));
  } else if (args[1] === "create") {
    const pr = {
      number: state.prs.length + 1,
      open: true,
      head: value("--head"),
      base: value("--base"),
      title: value("--title"),
      body: fs.readFileSync(value("--body-file"), "utf8")
    };
    state.prs.push(pr);
    output(pr);
  } else if (args[1] === "edit") {
    state.prs.find(pr => pr.number === Number(args[2])).body = fs.readFileSync(value("--body-file"), "utf8");
  } else if (args[1] === "view") {
    console.log(state.prs.find(pr => pr.number === Number(args[2])).body);
  } else {
    throw new Error("Unexpected GitHub call: " + args.join(" "));
  }
} else if (command !== "pnpm" || args.join(" ") !== "exec oxk format **/*.{ets,js,ts,json5} -t=10") {
  throw new Error("Unexpected command: " + command + " " + args.join(" "));
}
fs.writeFileSync(stateFile, JSON.stringify(state));
`;

// execFileSync cannot resolve .cmd shims without a shell on Windows. The
// fixture's Node children therefore load this hook and redirect only the three
// mock commands to the JavaScript mock; git and other commands stay real.
const windowsHook = `'use strict';
const childProcess = require("node:child_process");
const path = require("node:path");
const mocked = new Set(${JSON.stringify(mockCommands)});
function wrap(original) {
  return function (command, args, options) {
    const name = path.basename(command.toLowerCase(), ".exe");
    if (!mocked.has(name)) return original.apply(this, arguments);
    const script = path.join(__dirname, name + ".js");
    if (Array.isArray(args)) return original.call(this, process.execPath, [script, ...args], options);
    return original.call(this, process.execPath, [script], args ?? options);
  };
}
childProcess.execFileSync = wrap(childProcess.execFileSync);
childProcess.spawnSync = wrap(childProcess.spawnSync);
`;

function windowsNodeOptions(bin) {
  const hookFile = path.join(bin, "release-test-hook.cjs");
  fs.writeFileSync(hookFile, windowsHook);
  const preload = `--require "${hookFile.replaceAll("\\", "/")}"`;
  return [process.env.NODE_OPTIONS, preload].filter(Boolean).join(" ");
}

// Exercise the Windows preload in an isolated Node process on every platform.
test("Windows release mocks preserve child process options", (t) => {
  const bin = fs.mkdtempSync(path.join(os.tmpdir(), "har release mocks "));
  t.after(() => fs.rmSync(bin, { recursive: true, force: true }));
  fs.writeFileSync(
    path.join(bin, "ohpm-rs.js"),
    "process.stdout.write(process.env.HAR_RELEASE_TEST_STATE ?? process.argv[2]);",
  );
  const probe = `
    const assert = require("node:assert/strict");
    const { execFileSync, spawnSync } = require("node:child_process");
    const options = { encoding: "utf8", input: 'process.stdout.write("ok")' };
    assert.equal(execFileSync(process.execPath, undefined, options), "ok");
    assert.equal(spawnSync(process.execPath, undefined, options).stdout, "ok");

    const env = { ...process.env };
    delete env.HAR_RELEASE_TEST_STATE;
    const result = spawnSync("./ohpm-rs.exe", ["isolated"], { encoding: "utf8", env });
    assert.equal(result.stdout, "isolated");
  `;
  execFileSync(process.execPath, ["-e", probe], {
    cwd: bin,
    env: {
      ...process.env,
      HAR_RELEASE_TEST_STATE: "inherited",
      NODE_OPTIONS: windowsNodeOptions(bin),
    },
  });
});

function fixture(t, harChanged = true) {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "har-release-test-"));
  t.after(() => fs.rmSync(tmpDir, { recursive: true, force: true }));
  const repo = path.join(tmpDir, "repo");
  const bin = path.join(tmpDir, "bin");
  fs.mkdirSync(repo);
  fs.mkdirSync(bin);
  const stateFile = path.join(tmpDir, "github.json");
  fs.writeFileSync(stateFile, JSON.stringify({ prs: [], calls: [] }));
  const isWindows = process.platform === "win32";
  for (const command of mockCommands) {
    if (isWindows) {
      fs.writeFileSync(path.join(bin, `${command}.js`), mockCli);
    } else {
      fs.writeFileSync(path.join(bin, command), mockCli, { mode: 0o755 });
    }
  }
  const env = {
    ...process.env,
    PATH: `${bin}${path.delimiter}${process.env.PATH}`,
    GITHUB_REF_NAME: "main",
    PR_JSON: "{}",
    HAR_RELEASE_TEST_STATE: stateFile,
  };
  if (isWindows) env.NODE_OPTIONS = windowsNodeOptions(bin);
  function run(command, args, overrides = {}) {
    return execFileSync(command, args, {
      cwd: repo,
      env: { ...env, ...overrides },
      encoding: "utf8",
      stdio: ["ignore", "pipe", "pipe"],
    }).trim();
  }
  const git = (...args) => run("git", args);
  function write(file, content) {
    fs.mkdirSync(path.dirname(path.join(repo, file)), { recursive: true });
    fs.writeFileSync(path.join(repo, file), content);
  }
  const read = (file) => fs.readFileSync(path.join(repo, file), "utf8");
  const commit = (message) => {
    git("add", "-A");
    git("commit", "-m", message);
  };
  git("init", "--initial-branch=main");
  git("config", "user.name", "Release test");
  git("config", "user.email", "release-test@example.com");
  git("config", "commit.gpgsign", "false");
  git("config", "tag.gpgSign", "false");
  git("config", "core.hooksPath", path.join(tmpDir, "hooks"));
  for (const name of ["sync-release.js", "create-har-release-pr.js", "install-ohpm.js"]) {
    write(`scripts/${name}`, fs.readFileSync(path.join(__dirname, name), "utf8"));
  }
  const packages = [
    { dir: "native_ability", crate: "ability", name: "ability", dependencies: {} },
    { dir: "plugins/files", crate: "plugin-files", name: "ability-plugin-files", dependencies: {} },
    {
      dir: "plugins/consumer",
      crate: "plugin-consumer",
      name: "ability-plugin-consumer",
      dependencies: { "@ohos-rs/ability-plugin-files": "workspace:*" },
    },
  ];
  for (const pkg of packages) {
    write(
      `${pkg.dir}/oh-package.json5`,
      JSON.stringify(
        { name: `@ohos-rs/${pkg.name}`, version: "1.0.0-beta.5", dependencies: pkg.dependencies },
        null,
        2,
      ) + "\n",
    );
    write(`${pkg.dir}/oh-package-lock.json5`, "1.0.0-beta.5\n");
    write(`${pkg.dir}/BuildProfile.ets`, 'export const HAR_VERSION = "1.0.0-beta.5";\n');
    write(`${pkg.dir}/CHANGELOG.md`, "# Changelog\n\n## [Unreleased]\n");
    write(
      `crates/${pkg.crate}/Cargo.toml`,
      `[package]\nname = "openharmony-${pkg.name}"\nversion = "1.0.0-beta.5"\n`,
    );
  }
  write("plugins/files/src/FilesPlugin.ets", "// original picker\n");
  commit("chore: release");
  for (const pkg of packages) {
    git("tag", `openharmony-${pkg.name}-v1.0.0-beta.5`);
  }
  if (harChanged) {
    write("plugins/files/src/FilesPlugin.ets", "// atomic save picker\n");
    commit("fix(files): support atomic saves");
  }
  git("init", "--bare", path.join(tmpDir, "remote.git"));
  git("remote", "add", "origin", path.join(tmpDir, "remote.git"));
  git("push", "--set-upstream", "origin", "main");
  return {
    git,
    write,
    read,
    commit,
    run: () => run(process.execPath, ["scripts/create-har-release-pr.js"]),
    sync: (args = [], overrides = {}) =>
      run(process.execPath, ["scripts/sync-release.js", ...args], overrides),
    state: () => JSON.parse(fs.readFileSync(stateFile, "utf8")),
    setState: (state) => fs.writeFileSync(stateFile, JSON.stringify(state)),
    version: (dir) => JSON.parse(read(`${dir}/oh-package.json5`)).version,
  };
}

test("HAR-only changes create a release PR with dependency bumps and release notes", (t) => {
  const f = fixture(t);
  f.run();
  const [pr] = f.state().prs;
  assert.equal(pr.head, "release-plz-har-main");
  assert.equal(pr.base, "main");
  assert.equal(pr.title, "chore: release");
  assert.match(pr.body, /@ohos-rs\/ability-plugin-files.*1\.0\.0-beta\.5 -> 1\.0\.0-beta\.6/);
  assert.match(pr.body, /fix\(files\): support atomic saves/);
  assert.match(pr.body, /## `@ohos-rs\/ability-plugin-consumer`/);
  assert.equal(f.version("plugins/files"), "1.0.0-beta.6");
  assert.equal(f.version("plugins/consumer"), "1.0.0-beta.6");
  assert.equal(f.version("native_ability"), "1.0.0-beta.5");
  assert.equal(f.read("plugins/files/oh-package-lock.json5"), "1.0.0-beta.6\n");
  assert.match(f.read("plugins/files/BuildProfile.ets"), /1\.0\.0-beta\.6/);
  assert.equal(f.git("diff", "main", "--", "crates"), "");
  assert.equal(f.git("status", "--porcelain"), "");
  assert.match(
    f.git("ls-remote", "--heads", "origin", pr.head),
    /refs\/heads\/release-plz-har-main/,
  );
});

test("reruns reuse the open HAR PR without incrementing its proposed versions", (t) => {
  const f = fixture(t);
  f.run();
  f.git("checkout", "main");
  f.run();
  const state = f.state();
  assert.equal(state.prs.length, 1);
  assert.equal(state.calls.filter((c) => c.command === "gh" && c.args[1] === "create").length, 1);
  assert.equal(state.calls.filter((c) => c.command === "gh" && c.args[1] === "edit").length, 1);
  assert.equal(f.version("plugins/files"), "1.0.0-beta.6");
  assert.equal(f.git("rev-list", "--count", "main..HEAD"), "1");
});

test("new HAR commits refresh the pending PR from main", (t) => {
  const f = fixture(t);
  f.run();
  f.git("checkout", "main");
  f.write("plugins/files/src/FilesPlugin.ets", "// atomic save with capability guards\n");
  f.commit("fix(files): guard picker capabilities");
  f.run();
  assert.equal(f.state().prs.length, 1);
  assert.equal(f.version("plugins/files"), "1.0.0-beta.6");
  assert.match(f.state().prs[0].body, /guard picker capabilities/);
  assert.match(f.read("plugins/files/src/FilesPlugin.ets"), /capability guards/);
  assert.equal(f.git("merge-base", "main", "HEAD"), f.git("rev-parse", "main"));
});

test("a push with no HAR changes leaves main clean and creates no PR", (t) => {
  const f = fixture(t, false);
  assert.match(f.run(), /No HAR packages require a release PR/);
  assert.equal(f.state().calls.length, 0);
  assert.equal(f.git("branch", "--show-current"), "main");
  assert.equal(f.git("status", "--porcelain"), "");
});

test("a merged HAR-only release does not create another release PR", (t) => {
  const f = fixture(t);
  f.run();
  f.git("checkout", "main");
  f.git("merge", "--squash", "release-plz-har-main");
  f.commit("chore: release (#1)");
  const state = f.state();
  state.prs[0].open = false;
  f.setState(state);
  f.write("README.md", "Release infrastructure documentation\n");
  f.commit("docs: explain releases");
  assert.match(f.run(), /No HAR packages require a release PR/);
  assert.deepEqual(f.state(), state);
  assert.equal(f.version("plugins/files"), "1.0.0-beta.6");
  assert.equal(f.git("branch", "--show-current"), "main");
});

test("HAR sync still augments an existing Rust release PR", (t) => {
  const f = fixture(t);
  f.git("checkout", "-b", "release-plz-rust");
  f.write(
    "crates/plugin-files/Cargo.toml",
    '[package]\nname = "openharmony-ability-plugin-files"\nversion = "1.0.0-beta.7"\n',
  );
  f.commit("chore: release");
  const state = f.state();
  state.prs.push({
    number: 1,
    body:
      "Rust package summary\n\n" +
      "<details><summary><i><b>Changelog</b></i></summary><p>\n\n</p></details>\n",
  });
  f.setState(state);
  f.sync([], { PR_JSON: '{"number":1,"head_branch":"release-plz-rust"}' });
  assert.equal(f.version("plugins/files"), "1.0.0-beta.7");
  assert.match(f.state().prs[0].body, /Rust package summary/);
  assert.match(f.state().prs[0].body, /@ohos-rs\/ability-plugin-files.*1\.0\.0-beta\.7/);
  assert.equal(f.state().prs.length, 1);
});

test("renamed HAR directories resolve their prior release base commit instead of an initial release", (t) => {
  const f = fixture(t, false);
  f.write(
    "plugins/faultinjection/oh-package.json5",
    JSON.stringify(
      {
        name: "@ohos-rs/ability-plugin-fault-injection",
        version: "1.0.0-beta.5",
        dependencies: {},
      },
      null,
      2,
    ) + "\n",
  );
  f.write("plugins/faultinjection/oh-package-lock.json5", "1.0.0-beta.5\n");
  f.write(
    "plugins/faultinjection/BuildProfile.ets",
    'export const HAR_VERSION = "1.0.0-beta.5";\n',
  );
  f.write("plugins/faultinjection/CHANGELOG.md", "# Changelog\n\n## [Unreleased]\n");
  f.write("plugins/faultinjection/src/FaultInjectionPlugin.ets", "// v1\n");
  f.commit("feat(fault-injection): add plugin");

  // Bump the HAR version without creating a per-package git tag (mirrors HAR-only propagation).
  f.write(
    "plugins/faultinjection/oh-package.json5",
    JSON.stringify(
      {
        name: "@ohos-rs/ability-plugin-fault-injection",
        version: "1.0.0-beta.6",
        dependencies: {},
      },
      null,
      2,
    ) + "\n",
  );
  f.write("plugins/faultinjection/oh-package-lock.json5", "1.0.0-beta.6\n");
  f.write(
    "plugins/faultinjection/BuildProfile.ets",
    'export const HAR_VERSION = "1.0.0-beta.6";\n',
  );
  f.commit("chore: release faultinjection beta.6");

  // Rename the directory and update source code.
  f.git("mv", "plugins/faultinjection", "plugins/fault-injection");
  f.write("plugins/fault-injection/src/FaultInjectionPlugin.ets", "// renamed\n");
  f.commit("refactor(fault-injection): align directory name with crate");

  const dryRunOutput = f.sync(["--dry-run", "--version-only"]);
  assert.doesNotMatch(dryRunOutput, /initial unpublished package/);
  assert.match(dryRunOutput, /1\.0\.0-beta\.7: @ohos-rs\/ability-plugin-fault-injection/);

  f.run();
  const [pr] = f.state().prs;
  assert.match(
    pr.body,
    /@ohos-rs\/ability-plugin-fault-injection`: 1\.0\.0-beta\.6 -> 1\.0\.0-beta\.7/,
  );
  assert.equal(f.version("plugins/fault-injection"), "1.0.0-beta.7");
});

test("standalone companion HARs keep initial version on first release and bump on subsequent edits or dependency updates", (t) => {
  const f = fixture(t, false);
  f.write(
    "plugins/files-hms/oh-package.json5",
    JSON.stringify(
      {
        name: "@ohos-rs/ability-plugin-files-hms",
        version: "1.0.0-beta.5",
        dependencies: { "@ohos-rs/ability-plugin-files": "workspace:*" },
      },
      null,
      2,
    ) + "\n",
  );
  f.write("plugins/files-hms/oh-package-lock.json5", "1.0.0-beta.5\n");
  f.write("plugins/files-hms/BuildProfile.ets", 'export const HAR_VERSION = "1.0.0-beta.5";\n');
  f.write(
    "plugins/files-hms/CHANGELOG.md",
    "# Changelog\n\n## [Unreleased]\n\n## [1.0.0-beta.5] - 2026-12-29\n\n- Initial HMS provider.\n",
  );
  f.write("plugins/files-hms/src/HmsFilesProvider.ets", "// initial hms provider\n");
  f.write("plugins/files/src/FilesPlugin.ets", "// decoupled base plugin\n");
  f.commit("plugins: Decouple HMS providers");

  // 1. First release PR keeps files-hms at its initial version 1.0.0-beta.5 while files bumps to beta.6.
  f.run();
  assert.equal(f.version("plugins/files"), "1.0.0-beta.6");
  assert.equal(f.version("plugins/files-hms"), "1.0.0-beta.5");
  assert.match(f.state().prs[0].body, /`@ohos-rs\/ability-plugin-files-hms`: 1\.0\.0-beta\.5/);

  // Merge the first release PR into main.
  f.git("checkout", "main");
  f.git("merge", "--squash", "release-plz-har-main");
  f.commit("chore: release (#1)");
  const state1 = f.state();
  state1.prs[0].open = false;
  f.setState(state1);

  // Clean main right after release requires no new release PR.
  assert.match(f.run(), /No HAR packages require a release PR/);

  // 2. A subsequent edit exclusively in files-hms bumps files-hms from beta.5 -> beta.6.
  f.write("plugins/files-hms/src/HmsFilesProvider.ets", "// sandbox error detail fix\n");
  f.commit("files: Improve sandbox trash error detail");
  f.run();
  assert.equal(f.state().prs.length, 2);
  assert.equal(f.version("plugins/files-hms"), "1.0.0-beta.6");
  assert.match(
    f.state().prs[1].body,
    /`@ohos-rs\/ability-plugin-files-hms`: 1\.0\.0-beta\.5 -> 1\.0\.0-beta\.6/,
  );

  // Merge the second release PR into main.
  f.git("checkout", "main");
  f.git("merge", "--squash", "release-plz-har-main");
  f.commit("chore: release (#2)");
  const state2 = f.state();
  state2.prs[1].open = false;
  f.setState(state2);

  // 3. Updating the base plugin also propagates a version bump to files-hms (beta.6 -> beta.7).
  f.write("plugins/files/src/FilesPlugin.ets", "// picker filter enhancement\n");
  f.commit("files: Support additional picker filter");
  f.run();
  assert.equal(f.state().prs.length, 3);
  assert.equal(f.version("plugins/files"), "1.0.0-beta.7");
  assert.equal(f.version("plugins/files-hms"), "1.0.0-beta.7");
});

test("initial-only standalone HARs with shared manifest boilerplate do not copy-jump into older releases and still open a release PR", (t) => {
  const f = fixture(t);
  // Expand plugins/files/oh-package.json5 with realistic OHPM metadata fields and
  // merge a first release PR so Git history contains a `--diff-filter=M` commit
  // setting `"version": "1.0.0-beta.6"` on a manifest with >70% shared boilerplate.
  const sharedMetadata = {
    artifactType: "original",
    author: { name: "richerfu", email: "southorange0929@foxmail.com" },
    compatibleSdkType: "HarmonyOS",
    compatibleSdkVersion: 12,
    keywords: ["ohos-rs", "NAPI", "Rust", "node-addon", "harmonyos", "harmonynext", "files"],
    license: "MIT OR Apache-2.0",
    main: "index.ets",
    obfuscated: false,
    repository: "https://github.com/harmony-contrib/openharmony-ability.git",
  };
  f.write(
    "plugins/files/oh-package.json5",
    JSON.stringify(
      {
        ...sharedMetadata,
        dependencies: { "@ohos-rs/ability": "workspace:*" },
        description: "File dialog and file operations plugin for @ohos-rs/ability",
        homepage: "https://github.com/harmony-contrib/openharmony-ability/tree/main/plugins/files",
        name: "@ohos-rs/ability-plugin-files",
        version: "1.0.0-beta.5",
      },
      null,
      2,
    ) + "\n",
  );
  f.commit("files: Expand OHPM manifest metadata");
  f.run();
  assert.equal(f.version("plugins/files"), "1.0.0-beta.6");

  f.git("checkout", "main");
  f.git("merge", "--squash", "release-plz-har-main");
  f.commit("chore: release (#1)");
  const state1 = f.state();
  state1.prs[0].open = false;
  f.setState(state1);

  // Now add ONLY a brand-new standalone `files-hms` HAR at `1.0.0-beta.6` (matching
  // the version already released on `plugins/files`) without touching any existing HAR.
  f.write(
    "plugins/files-hms/oh-package.json5",
    JSON.stringify(
      {
        ...sharedMetadata,
        dependencies: { "@ohos-rs/ability-plugin-files": "workspace:*" },
        description: "HarmonyOS FileManagerServiceKit provider for @ohos-rs/ability-plugin-files",
        homepage:
          "https://github.com/harmony-contrib/openharmony-ability/tree/main/plugins/files-hms",
        name: "@ohos-rs/ability-plugin-files-hms",
        version: "1.0.0-beta.6",
      },
      null,
      2,
    ) + "\n",
  );
  f.write("plugins/files-hms/oh-package-lock.json5", "1.0.0-beta.6\n");
  f.write("plugins/files-hms/BuildProfile.ets", 'export const HAR_VERSION = "1.0.0-beta.6";\n');
  f.write(
    "plugins/files-hms/CHANGELOG.md",
    "# Changelog\n\n## [Unreleased]\n\n## [1.0.0-beta.6] - 2026-12-29\n\n- Initial HMS provider.\n",
  );
  f.write("plugins/files-hms/src/HmsFilesProvider.ets", "// standalone hms provider\n");
  f.commit("files-hms: Add standalone HMS provider");

  const dryRunOutput = f.sync(["--dry-run"]);
  assert.match(
    dryRunOutput,
    /\[release\] @ohos-rs\/ability-plugin-files-hms@1\.0\.0-beta\.6 \(initial unpublished package; keeping initial version\)/,
  );
  assert.doesNotMatch(dryRunOutput, /1\.0\.0-beta\.7/);

  // Even with zero version bumps to existing HARs, create-har-release-pr.js must
  // still open `release-plz-har-main` so merging it triggers `ohpm-rs publish --workspace`.
  f.run();
  assert.equal(f.state().prs.length, 2);
  assert.equal(f.version("plugins/files-hms"), "1.0.0-beta.6");
  assert.match(f.state().prs[1].body, /\* `@ohos-rs\/ability-plugin-files-hms`: 1\.0\.0-beta\.6\n/);

  // Merging the empty-diff release PR establishes the release baseline on main.
  f.git("checkout", "main");
  f.git("merge", "--no-ff", "-m", "chore: release (#2)", "release-plz-har-main");
  const state2 = f.state();
  state2.prs[1].open = false;
  f.setState(state2);

  assert.match(f.run(), /No HAR packages require a release PR/);
});
