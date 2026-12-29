# OpenHarmony Ability

[English](README.md) | 简体中文

> 本项目仍在快速演进中，Beta 版本间 API 可能会继续调整。

`openharmony-ability` 是面向 OpenHarmony（HarmonyOS）应用的 Rust + ArkTS 原生集成框架。ArkTS 侧（`@ohos-rs/ability` + `plugins/*`）唯一持有平台对象并执行系统调用；Rust 侧（`crates/ability` + `crates/plugin-*`）负责生命周期、渲染/输入抽象以及线程安全的插件门面。两侧通过具名 N-API 二进制桥接（`napi-ohos`）通信——**严禁 JSON 或 Base64**。

发布说明见 [changelog](CHANGELOG.md)，内置插件契约规范见 [docs/plugin-development-standard.md](docs/plugin-development-standard.md)。

## 架构

![架构图](fixtures/openharmony-ability.png)

- **ArkTS 宿主层（`native_ability` / `@ohos-rs/ability`）** —— 持有 `UIAbilityContext`、`WindowStage`、`UIContext`、`FrameNode` 与多窗口管理（`WindowManager`）；`BridgeHost` 串行化生命周期并分发插件调用，核心层对插件包零反向依赖。
- **具名 N-API 桥接层（`napi-ohos`）** —— 所有请求、响应与平台回调均采用 `#[napi(object)]` 具名结构（`impl_bridge_napi_type!`）与 `Uint8Array` 二进制直传，跨边界双向校验 `typeName`。
- **Rust 核心层（`crates/ability` + `crates/derive`）** —— `#[ability]` 导出模块会话入口；`OpenHarmonyApp` 保证 UI 线程亲和性、归一化 XComponent/ArkUI 原生输入，并由单一 FIFO 队列驱动 `run_loop`。
- **1:1 成对纯 OpenHarmony 插件层（`crates/plugin-*` ↔ `plugins/*`）** —— 21 组 Rust 门面与纯 OpenHarmony ArkTS HAR（零 `@hms.*` 导入）严格配对，共享一致的 `{ id, Mode, requires }` 声明与会话级隔离状态。
- **可选 HMS 伴生 Provider 包（`plugins/*-hms`）** —— 4 个仅限 HarmonyOS 的伴生 HAR（`files-hms`、`statusbar-hms`、`account-hms`、`updater-hms`），导出 `Hms*Provider` 并通过构造函数注入插件（例如 `new FilesPlugin(new HmsFilesProvider())`），使纯 OpenHarmony 构建零 HMS 依赖。

## 事件循环执行模型

![事件循环执行模型](fixtures/openharmony-ability-execution.png)

OpenHarmony 应用以中央 `app.run_loop(|event| ...)` 事件循环为核心驱动：

1. **平台事件统一汇入单一 FIFO 队列** —— Ability 生命周期（`onCreate` .. `onDestroy`）、渲染表面与多窗口事件（`SurfaceCreate`、`WindowRedraw`、尺寸变化）以及原生输入（真实触屏、过滤后鼠标与原始位移增量、键盘/IME）统一入队并唤醒循环。
2. **绝不阻塞 UI 主线程** —— 渲染帧与主线程同步桥接（`call_sync`，无 `await`）在 `run_loop` 单轮 tick 内直接完成；耗时 I/O 与异步插件调用（`BridgeRuntime::call_async`）卸载至 Rust Worker 线程，经 TSFN ↔ ArkTS `Promise` 执行，结果或平台回调返回时重新唤醒事件循环。
3. **显式持有跨阶段资源** —— `run_loop` 仅负责消费事件，不会替业务托管初始化时的临时对象；跨 `Event::Create` 存活的状态需由业务闭包或会话结构显式持有。

## 仓库结构

- `crates/ability` — Rust 生命周期、输入、多窗口与具名 N-API 桥接运行时
- `crates/derive` — `#[ability]` 入口宏
- `crates/plugin-*` — 21 个强类型 Rust 插件门面 crate
- `native_ability` — `@ohos-rs/ability` 核心 ArkTS 宿主包
- `plugins/*` — 与 `crates/plugin-*` 1:1 成对的 21 个纯 OpenHarmony `@ohos-rs/ability-plugin-*` HAR，外加 4 个可选 HarmonyOS HMS Provider 伴生 HAR（`plugins/{files,statusbar,account,updater}-hms`）
- [`demo`](demo/README.zh-CN.md) — 统一 HarmonyOS 示例与真机回归工程，附中文真机测试地图与运行说明
- `rust_example/demo_native` 与 `rust_example/demo_sub_native` — 主窗口与子窗口 native 示例模块

### 内置成对插件

| Rust Crate | ArkTS HAR | 插件 ID | 能力简介 |
| :--- | :--- | :--- | :--- |
| `crates/plugin-accessibility` | `plugins/accessibility` | `ohos.accessibility` | 无障碍播报、Live Region、字体缩放与读屏状态 |
| `crates/plugin-account` | `plugins/account`（可选 `plugins/account-hms`） | `ohos.account` | 账号登录、静默登录与登出（注入 `HmsAccountProvider` 或自定义 Provider） |
| `crates/plugin-app-control` | `plugins/app-control` | `ohos.app-control` | 主线程同步 `terminate`、`restart`、`set-color-mode`、`hide/show-ability` |
| `crates/plugin-audio` | `plugins/audio` | `ohos.audio` | 可复用 `AVPlayer` 播放与借用 FD 复制 |
| `crates/plugin-autostart` | `plugins/autostart` | `ohos.autostart` | PC/2in1 开机自启动查询与可配置设置页跳转（API 21+） |
| `crates/plugin-clipboard` | `plugins/clipboard` | `ohos.clipboard` | 原生 `OH_Pasteboard` + UDMF 剪贴板读写 |
| `crates/plugin-certificate-manager` | `plugins/certificate-manager` | `ohos.certificate-manager` | 只读查询用户受信任 CA 证书列表（API 12；`ACCESS_CERT_MANAGER`） |
| `crates/plugin-deep-link` | `plugins/deep-link` | `ohos.deep-link` | 会话级初始与最新 `want.uri` 查询 |
| `crates/plugin-fault-injection` | `plugins/fault-injection` | `ohos.fault-injection` | 基于 `registerDispatchHook` 的故障注入测试 |
| `crates/plugin-files` | `plugins/files`（可选 `plugins/files-hms`） | `ohos.files` | 文件对话框、打开与定位（纯 OpenHarmony）；回收站与 PNG `Uint8Array` 图标经 `HmsFilesProvider` 或自定义 Provider 提供 |
| `crates/plugin-menu` | `plugins/menu` | `ohos.menu` | 桌面顶部菜单栏、上下文弹窗菜单与 PNG 图标 |
| `crates/plugin-navigation` | `plugins/navigation` | `ohos.navigation` | 移动端顶部导航栈与底部 Tab 栏 |
| `crates/plugin-notification` | `plugins/notification` | `ohos.notification` | 系统通知、`Uint8Array` 图像、角标与点击响应 |
| `crates/plugin-permission` | `plugins/permission` | `ohos.permission` | 运行时权限申请、状态查询与设置页重申请 |
| `crates/plugin-resource` | `plugins/resource` | `ohos.resource` | 由 `initContext` 预注入的 `NativeResourceManager` |
| `crates/plugin-statusbar` | `plugins/statusbar`（可选 `plugins/statusbar-hms`） | `ohos.statusbar` | 桌面状态栏托盘图标、菜单与预定义动作（注入 `HmsStatusbarProvider` 或自定义 Provider；依赖 `plugin-menu`） |
| `crates/plugin-system-state` | `plugins/system-state` | `ohos.system-state` | 温控、休眠、网络、电源/电池、显示器、语言与媒体状态 |
| `crates/plugin-updater` | `plugins/updater`（可选 `plugins/updater-hms`） | `ohos.updater` | 应用更新检查与安装（注入 `HmsUpdaterProvider` 或自定义 Provider） |
| `crates/plugin-url` | `plugins/url` | `ohos.url` | 外部链接 `open-url` 与 `check-scheme` |
| `crates/plugin-webview` | `plugins/webview` | `ohos.webview` / `ohos.webview-sync` | ArkWeb 管理、自定义协议、JS Proxy、Cookie 与同步 URL 查询 |
| `crates/plugin-window` | `plugins/window` | `ohos.window` | 统一 `windowId` 多窗口管理、客户区几何采样、弹窗与光标 |

## 开发环境

```bash
pnpm install
```

安装 `ohpm-rs`（`ohpm-cli` 0.5.0）并链接 `ohpm-workspace.yaml` 中的所有 `workspace:*` 源码包。修改 `oh-package.json5` 后可运行 `pnpm run install:ohpm` 重新同步依赖。

```bash
cargo check --workspace     # 检查所有 Rust crate
pnpm run lint               # ArkTS oxlint + OHOS 多架构 Rust clippy
npm run format              # 格式化 Rust 与 ArkTS/JSON5
pnpm run prek --all-files   # 运行全量 pre-commit 检查（与 CI 一致）
npm run pack                # 构建所有 HAR 包至 dist/
```

## 使用

1. 添加 Rust 依赖：

```bash
cargo add openharmony-ability openharmony-ability-derive
cargo add napi-ohos napi-derive-ohos napi-build-ohos
```

2. 在 Rust 中注册插件并启动 `run_loop`：

```rust
use ohos_hilog_binding::hilog_info;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_clipboard::ClipboardBridgePlugin;
use openharmony_ability_plugin_window::WindowBridgePlugin;

#[ability]
fn openharmony_app(app: OpenHarmonyApp) {
    let _ = app.register_plugin(ClipboardBridgePlugin);
    let _ = app.register_plugin(WindowBridgePlugin);

    app.run_loop(|event| {
        hilog_info!(format!("event: {}", event.as_str()).as_str());
    });
}
```

3. 在 ArkTS 中继承 `NativeAbility` 并配置成对的 `LazyPlugin`（在 HarmonyOS 目标下可按需注入 `@ohos-rs/ability-plugin-*-hms` 中的 HMS Provider）：

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { ClipboardPlugin } from "@ohos-rs/ability-plugin-clipboard";
import { FilesPlugin } from "@ohos-rs/ability-plugin-files";
import { HmsFilesProvider } from "@ohos-rs/ability-plugin-files-hms";
import { NotificationPlugin } from "@ohos-rs/ability-plugin-notification";
import { WindowPlugin } from "@ohos-rs/ability-plugin-window";

export default class EntryAbility extends NativeAbility {
  public moduleName: string | string[] = "demo_native";

  public bridgePlugins = [
    new LazyPlugin(() => new ClipboardPlugin()),
    new LazyPlugin(() => new FilesPlugin(new HmsFilesProvider())),
    new LazyPlugin(() => new WindowPlugin()),
    new LazyPlugin(() => new NotificationPlugin({ scheme: "my-app-notification" })),
  ];
}
```

4. 构建 native 模块：

```bash
cd rust_example/demo_native
ohrs build --arch arm64
```

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
