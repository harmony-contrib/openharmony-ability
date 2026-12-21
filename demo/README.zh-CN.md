# Native Bridge Lab（demo）

[English](README.md) | 简体中文

按设备记录的结果见 [DEVICE-VERIFICATION.md](DEVICE-VERIFICATION.md)：MatePad Pro 12 寸平板与
HUAWEI nova 13 手机基线均已完成。

`demo` 是 `openharmony-ability` 的统一可运行示例。它不是产品界面：每张卡片只隔离
`demo_native` 或 `demo_sub_native` 模块中的一条调用路径，写明它验证什么，并报告最近一次
运行的真实结果。

应用分为四个标签：**桥接**、**WebView**、**平台**、**资源**。`demo_native` 的组件根节点
在切换标签时保持在组件树中，不会随标签卸载；它在其他标签上收缩到最小尺寸，在 WebView
标签上展开为实时预览。

## 快速开始

前置条件：安装 DevEco Studio 及其 HarmonyOS SDK、pnpm，通过 USB 连接一台已解锁的 arm64
设备；安装 workspace 依赖后 `ohrs` 应可用。以下命令使用 Windows 路径，其他主机请替换为
本机 DevEco Studio 和 SDK 的位置。

1. 安装 workspace 依赖，构建并复制两个原生模块：

```powershell
pnpm install --frozen-lockfile

Push-Location rust_example\demo_native
ohrs build --arch arm64
Pop-Location
Copy-Item rust_example\demo_native\dist\arm64-v8a\libdemo_native.so demo\entry\libs\arm64-v8a\

Push-Location rust_example\demo_sub_native
ohrs build --arch arm64
Pop-Location
Copy-Item rust_example\demo_sub_native\dist\arm64-v8a\libdemo_sub_native.so demo\entry\libs\arm64-v8a\
```

2. 在 DevEco Studio 中打开 `demo`，进入 **File > Project Structure > Signing Configs**，开启
   **Automatically generate signature**。这会生成本机签名数据到 `demo/build-profile.json5`，
   不要提交该文件。

3. 构建签名 HAP、安装并启动 demo：

```powershell
$env:DEVECO_SDK_HOME = 'C:\Program Files\Huawei\DevEco Studio\sdk'
Push-Location demo
& 'C:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.bat' assembleHap --mode module -p product=default -p module=entry@default -p buildMode=debug --no-daemon
Pop-Location

hdc install -r demo\entry\build\default\outputs\default\entry-default-signed.hap
hdc shell "aa start -a EntryAbility -b com.ohos.ability_demo -m entry"
```

4. 可选验证：`pnpm run test:demo` 运行宿主机契约测试，
   `pnpm run demo:smoke -- --skip-install` 驱动默认设备场景；需要先重新构建时用
   `pnpm run demo:smoke -- --build`。详细环境、签名和故障排查见
   [在设备上运行](#在设备上运行)。

## 如何阅读一张检查卡片

每张 `DemoCard` 都使用同一结构：

- **路径标签（Eyebrow）**——正在验证的桥接路径或平台 API，例如 `ASYNC PLUGIN` 或
  `NODE CONTENT SLOT · API 20`。
- **标题和说明**——用户可见的操作及其背后的机制。
- **验证内容（What this verifies）**——这张卡片明确的通过条件。
- **验证参考（Reference）**——这张卡片实际调用的插件、方法与 API/能力，便于把结果追溯到库接口。
- **操作按钮**——触发检查的一个或多个按钮。依赖已挂载 WebView 的控件会在挂载成功前保持
  禁用，并显示简短提示。
- **状态和结果**——状态徽标为 `未运行 / 运行中 / 通过 / 失败`；非空闲状态还会显示页面
收到的原始结果或错误文本。结果只保存在当前页面实例的内存中，应用重启后不会保留。

简洁的标题区与标签栏一起固定在顶部，内容在它们下方滚动。用标题区上的 **收起说明 / 显示说明**
按钮可隐藏“验证内容”和“验证参考”区块，获得更紧凑的视图；该设置由所有卡片共享，并在当前
应用会话的标签切换间保留。

## 搜索与筛选

每个标签的内容区顶部都有搜索框。输入内容会立即按 Check ID、eyebrow、本地化标题、说明、
验证条件和 Reference 过滤当前标签的卡片；多个词按 AND 匹配。查询由所有标签共享，切 tab
后筛选保留；点“清除”恢复完整列表。筛选只影响可见性，不会重置检查结果或运行状态。

`通过` 表示 Rust 调用及其 ArkTS 验收检查均正常返回、没有抛错。系统弹窗、通知权限和跳转到
其他应用仍需在设备上人工观察；卡片不能替代设备日志。

## 测试地图

### 桥接（Bridge）

| ID | 卡片 | 被测路径 | 通过信号 |
| --- | --- | --- | --- |
| BRIDGE-01 | Worker 登录往返 | Rust worker → TSFN → `DemoLoginPlugin` Promise → Rust future | 具名 `demo.login` 的 provider 结果返回 Rust。 |
| BRIDGE-02 | 主线程同步检查 | `with_main_thread_bridge(...).call_sync` → `DemoMainThreadPlugin` | 响应报告当前 UI 上下文有效，且执行方式为 `sync-main-thread`。 |
| BRIDGE-03 | Worker 发起的同步调用 | Rust worker → TSFN → 主线程同步插件 → worker | worker 收到结果，实际执行仍在主线程。 |
| BRIDGE-04 | 字符串与字节数组往返 | 经 `DemoTypedPlugin` 传递 `std.string` 与 `std.bytes` | 字符串被回显，反转后的字节数组顺序符合预期。 |
| BRIDGE-05 | 自定义 `demo.Profile` 往返 | 应用定义的 `#[napi(object)]` 请求与响应 | `visitCount` 递增，具名对象完整返回。 |
| BRIDGE-06 | 分发钩子自检 | `ohos.fault-injection` 的异步与同步分发钩子 | 观察到注入的失败，规则已清除，重试成功。 |
| BRIDGE-07 | 原生命中返回拦截状态 | `toggleBackPressIntercept` 与 ArkUI `onBackPress()` | 开关翻转 Rust 侧标志，下一次返回操作遵循该状态。 |
| BRIDGE-08 | 按顺序运行桥接检查 | `Run safe bridge suite` 依次执行 BRIDGE-01 至 BRIDGE-06 | 摘要显示 6/6 通过；`Clear results` 将所有卡片恢复为未运行，但不会切换返回拦截开关。 |

### WebView

| ID | 卡片 | 被测路径 | 通过信号 |
| --- | --- | --- | --- |
| WEBVIEW-01 | 挂载原生 WebView | `createDemoWebview`、组合节点树和底部固定三种方式 | 预览标题显示已挂载，并渲染 `demoweb://index` 页面。 |
| WEBVIEW-02 | 样式、脚本与同步查询 | 背景修改、JavaScript 执行、同步 Cookie/URL 读取、显隐切换 | 每个操作都更新实时 WebView，或返回同步查询结果。 |
| WEBVIEW-03 | 承载原生 NodeContent | API 20 `demoNativeWebview()` 与 ArkUI `ContentSlot` 挂载/释放 | 卡片下方出现 ContentSlot 画面，释放后消失。 |
| WEBVIEW-04 | 打开第二个原生会话 | `demo_sub_window` → `pages/SubWindowPage` → `demo_sub_native` | 第二个窗口出现，拥有独立的 DefaultXComponent 与运行时。 |

WebView 运行时卡片在生命周期卡片成功挂载前保持禁用。`demo_sub_window` 在子窗口内拥有
自己的控件，可挂载 WebView、查询键盘避让值并关闭窗口。

### 平台（Platform）

| ID | 卡片 | 被测路径 | 通过信号 |
| --- | --- | --- | --- |
| PLATFORM-01 | 状态栏外观 | 通过 `WindowBridgePlugin` 发起 `ohos.window` 状态栏请求 | 状态栏颜色与请求一致，导航栏属性保持不变。 |
| PLATFORM-02 | 麦克风权限请求 | 从 Rust 异步申请 `ohos.permission.MICROPHONE` | 本次运行只触发一次系统弹窗，返回的结果码显示在卡片中。 |
| PLATFORM-03 | 无障碍播报与减弱动态效果 | `ohos.accessibility` 播报及 API 23 动态效果监听 | 播报调用返回成功、监听已订阅，停止后释放该监听；只有启用屏幕朗读/无障碍服务后才会真正朗读，未启用时卡片会显示提示。 |
| PLATFORM-04 | 打开外部链接 | `ohos.url` / `context.openLink` | 系统浏览器交接完成，URL 插件没有报错。 |
| PLATFORM-05 | 播放内置演示音频 | 使用 1.2 秒内置 WAV、以 90% 音量更新 `ohos.audio` AVPlayer | 更新被接受后异步调度播放；暂停、重播（无需新音源、将已暂停或播放完毕的会话从 0ms 重新播放）和释放会更新同一个具名会话。插件使用 `STREAM_USAGE_NOTIFICATION`，静音/振动模式下卡片会给出可能听不到声音的提示。 |
| PLATFORM-06 | 结构化打开与保存对话框 | `ohos.files` 选择器参数 | 返回选中的路径、保存路径或取消状态。 |
| PLATFORM-07 | 读取会话 Want URI | 不消费地调用 `DeepLinkClient::get_initial_uri` / `get_latest_uri` | 两个调用都返回成功；未收到 URI 时，空结果也是有效结果。 |
| PLATFORM-08 | 查询自启动状态 | `AutostartClient::is_enabled` | 调用返回成功；设备或 API 不支持时，`false` 也可接受。 |
| PLATFORM-09 | 安全颜色模式 | 通过 `AppControlClient` 调用 AppControl 的 `set_color_mode` | 请求的深色/浅色/跟随系统模式生效；恢复原模式会回到第一次切换前记录的值。不使用 terminate/restart/hide。 |
| PLATFORM-10 | 无障碍状态 | `AccessibilityClient::get_font_scale`、`is_open_accessibility`、`is_touch_explore_enabled` | 每次只读查询返回当前值；被系统权限拒绝时会显示为错误。 |
| PLATFORM-11 | 避让区域查询 | 针对 system、keyboard、navigation indicator 调用 `WindowClient::query_avoid_area` | 每次查询返回可见性和各边尺寸；值为平台像素，区域隐藏时可能为零。 |
| PLATFORM-12 | 系统状态快照 | `SystemStateClient::thermal_level`、`displays`、`available_area`、`bundle_code_dir`、`network_status`、`power_status` | 每次只读查询返回对应快照；`network_status` 需要已声明的 `GET_NETWORK_INFO` 权限。 |
| PLATFORM-13 | 剪贴板往返 | 通过剪贴板 facade 调用 `ClipboardClient::write_text`、`read_text`、`clear` | 写入和清空更新系统剪贴板；读取返回文本或显示平台授权错误。写入会覆盖剪贴板。 |
| PLATFORM-14 | 通知展示与清除 | `NotificationClient::show`、`dismiss` | 平台返回 accepted 布尔值；实际展示和点击路由取决于通知权限与运行状态。 |
| PLATFORM-15 | 窗口几何信息 | `WindowClient::get_window_rects` | 主窗口矩形与 drawable 矩形返回宽、高、left、top，不改变窗口状态。 |
| PLATFORM-16 | 条件能力探测 | 通过 `canIUse`、`deviceInfo.sdkApiVersion`、`deviceInfo.deviceType` 探测 menu/navigation/statusbar/account/updater | 每个探测返回 `supported=true/false` 及依据，不调用未注册插件，也不打开登录或更新界面。 |
| PLATFORM-17 | 导航标签栏 | `NavigationClient::set_tabs`、`select_tab`、`close_tabs` | 显示双标签底部导航栏、选中第二个标签、再移除导航栏；用“关闭标签栏”恢复正常页面。 |
| PLATFORM-18 | 窗口提示框 | 使用 OK/Cancel 调用 `WindowClient::show_prompt`（API 19+） | API 19+ 上结果是按钮索引 0 或 1，点 Cancel 或外部区域关闭提示框；旧版系统返回 API 19+ 提示。 |
| PLATFORM-19 | URL scheme 声明 | `UrlClient::check_url_scheme("ohos-ability-demo")` | EntryAbility 声明的 viewData scheme 解析成功；未声明 scheme 返回错误。 |

### 资源（Resource）

| ID | 卡片 | 被测路径 | 通过信号 |
| --- | --- | --- | --- |
| RESOURCE-01 | 原生资源管理器注入 | Ability 级 `ohos.resource` 把 `resourceManager` 推入 Rust | 注入检查返回已安装，raw 目录统计返回非负条数。 |

### 子窗口（Sub-window）

| ID | 卡片 | 被测路径 | 通过信号 |
| --- | --- | --- | --- |
| SUBWINDOW-01 | 子窗口控制 | `demo_sub_window` 拥有自己的 `demo_sub_native` DefaultXComponent | WebView 挂载、键盘避让查询和关闭窗口都在这个窗口内正常响应。 |

## 自动化与人工验证

`demo:smoke` 明确区分“自动点击能证明什么”和“仍需观察设备输出什么”。所有已提交场景位于
`demo/scenarios/`；人工项仍需要观察系统界面或真实设备输出。

| 领域 | 自动覆盖 | 仍需人工/设备观察 |
| --- | --- | --- |
| 默认流程 | `bridge-lab-smoke`：BRIDGE-01、WEBVIEW-01、WEBVIEW-02 的 JavaScript 与隐藏/显示文案、切页保持 | — |
| Bridge 安全套件 | `bridge-safe-suite`：BRIDGE-01 至 BRIDGE-06、BRIDGE-08 结果重置 | BRIDGE-07 仍需系统返回手势确认拦截器的下一次生效。 |
| 平台安全读取 | `platform-safe`：PLATFORM-03 播报调用、PLATFORM-07 两种 URI 读取、PLATFORM-08 自启动查询 | PLATFORM-03 只有在屏幕朗读/无障碍服务启用时才会真正朗读。 |
| 音频 | `platform-audio`：PLATFORM-05 播放、暂停、重播、释放更新被接受 | 是否能听到取决于铃声/通知音量。 |
| 平台诊断 | `platform-diagnostics`：PLATFORM-10 字体缩放/屏幕朗读/触摸探索，PLATFORM-11 三种避让区域 | 依赖权限的无障碍状态会明确显示出来。 |
| 系统状态 | `platform-system-state`：PLATFORM-12 温控、显示、可用区域、代码目录、网络、电源读取 | 网络可用性和结果取决于设备与已声明权限。 |
| 剪贴板 / 通知 | PLATFORM-13/14 的人工按钮，因为它们会改变系统状态或可能弹出授权提示 | 剪贴板读取需要粘贴授权；写入会覆盖剪贴板；通知展示需要权限。 |
| 窗口几何 | `platform-window`：PLATFORM-15 主窗口/客户区矩形 | 本机 `file_icon` 与沙箱 `trash_item` 返回平台错误；Files 的 open/reveal 和 Window 的 prompt/cursor/fullscreen 仍需人工或条件验证。 |
| 条件能力探测 | `platform-capabilities`：PLATFORM-16 输出 menu、navigation、statusbar、account、updater 的系统能力/设备前置条件 | `supported=true` 只是前置条件；真正插件接入与服务配置仍需人工。 |
| 导航标签栏 | `platform-navigation`：显示、选择、关闭双标签底部导航栏 | 在支持的移动端界面上目视确认原生导航栏，并始终以关闭标签栏收尾。 |
| 窗口提示框 / URL scheme | `platform-interactions`（API 19+）：用 Cancel 关闭系统提示框并检查已声明 URL scheme | 提示框依赖 API 19+（`AlertDialog.onDidDisappear`）与可见系统对话框；URL 检查只验证 manifest 声明，不验证打开链接。 |
| 颜色模式 | `platform-color-mode`：PLATFORM-09 深色 → 浅色 → 恢复原模式 | 深色模式截图仍建议人工做最终视觉判断。 |
| 布局偏好 | `layout-options`：隐藏验证内容/验证参考、验证精简 Header 在滚动时保持固定、再恢复说明 | 在目标屏幕上确认偏好的信息密度。 |
| 搜索与筛选 | `search-filter`：`clipboard` 筛出 PLATFORM-13；清除后用 `thermal` 筛出 PLATFORM-12 | 在目标屏幕上确认筛出卡片的位置、中文输入法和键盘行为。 |
| 其他系统界面 | — | PLATFORM-01 状态栏、PLATFORM-02 权限弹窗、PLATFORM-04 外部浏览器、PLATFORM-06 文件选择器、WEBVIEW-03 ContentSlot、WEBVIEW-04/SUBWINDOW-01 子窗口、RESOURCE-01 资源注入。 |

## 插件覆盖矩阵

demo 在 `EntryAbility.ets` 中注册了以下插件：

| 领域 | 插件 | 界面 |
| --- | --- | --- |
| 桥接 | `DemoLoginPlugin`、`DemoMainThreadPlugin`、`DemoTypedPlugin` | 桥接标签 |
| Web | `WebviewPlugin`、`WebviewSyncPlugin` | WebView 标签 |
| 平台 | `WindowPlugin`、`PermissionPlugin`、`AccessibilityPlugin`、`UrlPlugin`、`AudioPlugin`、`FilesPlugin`、`DeepLinkPlugin`、`AutostartPlugin` | 平台标签 |
| 系统状态 | `SystemStatePlugin` | 平台标签，`PLATFORM-12` |
| 剪贴板 | `ClipboardPlugin` | 平台标签，`PLATFORM-13`；读取受授权限制，写入会覆盖系统剪贴板 |
| 通知 | `NotificationPlugin` | 平台标签，`PLATFORM-14`；展示可能请求通知权限 |
| 导航 | `NavigationPlugin` | 平台标签，`PLATFORM-17`；移动端导航面，用“关闭标签栏”恢复 |
| 条件能力 | 仅能力探测（`canIUse` / `deviceInfo`）；尚未注册插件 | 平台标签，`PLATFORM-16` |
| 诊断 | `FaultInjectionPlugin` | 桥接标签 |
| 资源 | `ResourcePlugin` | 资源标签 |
| 应用生命周期 | `AppControlPlugin` | 已注册；PLATFORM-09 只自动化安全的 `set-color-mode`。terminate/restart/hide 仍有副作用，保持人工验证。 |

尚未在这个统一 demo 中注册的插件包括 account、menu、statusbar 和 updater。
PLATFORM-16 会先检查它们的设备/服务前置条件；它们仍需要额外的平台、设备或账号配置，应按功能拆成单独的
PR，而不是不断扩大手机 smoke 套件。

## 在设备上运行

`pnpm install --frozen-lockfile` 会安装 workspace 依赖和 `ohpm-rs`。为已连接的 arm64
设备构建两个 native 模块，并把 `.so` 复制到 `demo/entry/libs/arm64-v8a/`：

```powershell
Push-Location rust_example\demo_native
ohrs build --arch arm64
Pop-Location
Copy-Item rust_example\demo_native\dist\arm64-v8a\libdemo_native.so demo\entry\libs\arm64-v8a\

Push-Location rust_example\demo_sub_native
ohrs build --arch arm64
Pop-Location
Copy-Item rust_example\demo_sub_native\dist\arm64-v8a\libdemo_sub_native.so demo\entry\libs\arm64-v8a\
```

使用本机 HarmonyOS 调试签名：在 DevEco Studio 中打开 `demo`，进入 **File > Project
Structure > Signing Configs**，启用 **Automatically generate signature**。DevEco 会把本机
证书路径和加密后的签名材料写入 `demo/build-profile.json5`，不要提交这份本机签名配置。

在仓库根目录构建、安装并启动：

```powershell
$env:DEVECO_SDK_HOME = 'C:\Program Files\Huawei\DevEco Studio\sdk'
Push-Location demo
& 'C:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.bat' assembleHap --mode module -p product=default -p module=entry@default -p buildMode=debug --no-daemon
Pop-Location

hdc install -r demo\entry\build\default\outputs\default\entry-default-signed.hap
hdc shell "aa start -a EntryAbility -b com.ohos.ability_demo -m entry"
```

用 `hdc shell "aa dump -l"` 验证 Ability 在前台，再用
`snapshot_display -f /data/local/tmp/openharmony-demo.jpeg` 和 `hdc file recv` 抓取设备截图。

## 可配置的设备点击场景

契约测试只依赖宿主机，并在 CI 中运行：

```powershell
pnpm run test:demo
```

测试会校验 demo 检查 ID 与本测试地图同步、浅色/深色对比度和颜色键一致、布局解析器，以及
`demo/scenarios/` 下的 JSON 场景格式。可点击控件都有稳定 ID：标签使用 `tab-bridge`、
`tab-webview`、`tab-platform`、`tab-resource`；卡片动作使用 `<CHECK-ID>-action-<index>`，
例如 `BRIDGE-01-action-0` 或 `WEBVIEW-02-action-4`。

已提交场景：

- `bridge-lab-smoke.json`（默认）：启动、登录、WebView 挂载、JavaScript、隐藏/显示动态文案和切页保持。
- `bridge-safe-suite.json`：Bridge 安全套件与结果重置。
- `platform-safe.json`：播报调用、两种 Deep Link 读取、Autostart 查询。
- `platform-audio.json`：音频更新被接受并调度播放。
- `platform-color-mode.json`：通过 AppControl 切换深色/浅色，并恢复第一次切换前记录的模式。
- `platform-diagnostics.json`：读取无障碍状态以及 system/keyboard/navigation 避让区域。
- `platform-system-state.json`：温控、显示、可用区域、代码目录、网络和电源快照。
- `platform-window.json`：主窗口/client 矩形快照。
- `platform-capabilities.json`：menu、navigation、statusbar、account、updater 的系统能力/设备类型探测。
- `platform-navigation.json`：显示、选择、关闭导航插件的底部标签栏。
- `platform-interactions.json`（API 19+）：关闭 Window 提示框并检查声明的 URL scheme。
- `layout-options.json`：精简说明开关、精简 Header 滚动固定以及恢复卡片说明。
- `search-filter.json`：英文技术词过滤、清除后再次查询。

连接一台已解锁的设备后，运行默认或具名场景：

```powershell
pnpm run demo:smoke
pnpm run demo:smoke -- --skip-install --scenario demo/scenarios/bridge-safe-suite.json
```

没有设备时也可以检查场景格式、列出步骤或查看参数：

```powershell
pnpm run demo:smoke -- --validate --scenario demo/scenarios/platform-safe.json
pnpm run demo:smoke -- --list --scenario demo/scenarios/platform-safe.json
pnpm run demo:smoke -- --help
```

其他参数：`--build` 先运行 Hvigor，`--skip-install` 使用设备上已安装的应用，`--device <id>`
在多设备连接时选择目标，`--capture <directory>` 保存 `screenshot` 步骤的 JPEG 截图。未知参数
会直接报错。场景只是有序 JSON 列表，重新排序或组合步骤不需要修改 runner：

```json
{
  "name": "bridge-safe-suite",
  "steps": [
    { "action": "launch" },
    { "action": "click", "id": "BRIDGE-08-action-0" },
    { "action": "waitForText", "text": "6/6 safe checks passed", "timeoutMs": 30000 },
    { "action": "click", "id": "BRIDGE-08-action-1" },
    { "action": "waitForText", "text": "6/6 safe checks passed", "absent": true }
  ]
}
```

| 动作 | 字段 | 行为 |
| --- | --- | --- |
| `launch` | 可选 `waitMs` | 强制停止并启动 `com.ohos.ability_demo`。 |
| `click` | `id` 或 `text`；可选 `scroll: "none"`、`maxScrolls`、`waitMs` | 按稳定 ID 或精确文案查找可见按钮；找不到时先在当前列表向下、再向上滑动，点击按钮中心后等待。 |
| `waitForText` | `text`（单个字符串或候选列表）；可选 `scroll: "up" \| "down"`、`maxScrolls`、`absent`、`timeoutMs` | 轮询 UI 树直到任一候选文本出现；`absent` 为 `true` 时等待全部消失；指定 `scroll` 时自动滚动当前列表继续查找。 |
| `waitForButton` | `id` 或 `text`；可选 `text` 别名、`scroll: "up" \| "down"`、`maxScrolls`、`timeoutMs` | 等待可见按钮出现且渲染文案匹配；控件在当前手机视口下方或上方时可用 `scroll` 定位。 |
| `inputText` | `id`、`text`；可选 `waitMs` | 按稳定 ID 聚焦可见输入框并输入文本。 |
| `screenshot` | `name` | 指定 `--capture` 时，把设备屏幕保存为 `<name>.jpeg`。 |
| `wait` | 正数 `ms` | 在步骤之间暂停。 |
| `scroll` | `direction` 为 `"up"` 或 `"down"`；可选 `waitMs`、`retries` | 在活动列表中滑动一次；可见内容未变化时自动重试；卡片展开后可用来滚到结果区域。 |

每一步都必须成功；失败会停止场景、返回非零退出码，并把失败截图写到 `demo/build/`。设备
必须已解锁，runner 不会输入密码或绕过锁屏。如果首次运行出现系统权限弹窗，runner 会选择
**不允许 / Don't allow** 后继续，不会授予任何权限。

## 故障排查

| 症状 | 原因与处理 |
| --- | --- |
| Hvigor 对 `DEVECO_SDK_HOME` 报 `00303217` | 把 `DEVECO_SDK_HOME` 指向 DevEco Studio 安装目录下的 SDK 根目录，例如 `C:\Program Files\Huawei\DevEco Studio\sdk`。 |
| `SignHap` 报 `storeFile` 无效 | 签名路径属于另一台机器。为当前 checkout 在 DevEco Studio 中开启 **Automatically generate signature**，且不要提交生成结果。 |
| `aa start` 返回 `10106102` / “device screen is locked” | 解锁手机或平板并保持亮屏；开发者模式不会替用户自动解锁。 |
| `snapshot_display` 提示后缀必须是 `.jpeg` | 设备截图使用 `.jpeg` 后缀，再用 `hdc file recv` 拉回本机。 |
| `hdc install` 返回 `9568320` / “no signature file” | HAP 未签名。请通过已配置的签名生成签名产物 `entry-default-signed.hap`。 |
| `hdc install` 返回 `9568257` / “fail to verify pkcs7 file” | 设备拒绝了该证书链。请使用 DevEco Studio 为当前设备生成的调试 Profile，不要使用通用的 OpenHarmony 证书链。 |
| `hdc install` 返回 `9568423` / UDID 不在 Profile 中 | 调试 Profile 是为另一台设备签发的。连接当前设备后在 DevEco Studio 中重新启用自动签名并重新构建。 |
| 音频卡片显示通过但没有声音 | `ohos.audio` 使用 `STREAM_USAGE_NOTIFICATION` 渲染。设备处于静音/振动模式或通知音量被静音时，AVPlayer 仍会完整播放但听不到声音。把铃声模式切回正常或提高通知音量后再次点“播放演示音频”；卡片能读取铃声模式时会显示静音/振动提示。 |
| 无障碍播报卡片通过但没有朗读 | `announceForAccessibility` 只把事件交给已启用的无障碍服务，不会自己合成语音。请开启屏幕朗读（如 TalkBack）后再次点“播报”；卡片能读取状态时会显示无障碍服务未启用的提示。 |

## 新增或修改检查

1. 每张卡片只保留一条桥接路径或一项插件能力；当操作需要不同前置条件时，拆成多张卡片。
2. 填好 `eyebrow`、`title`、`description`、`verify` 和 `reference`；在 reference 中写出
   实际的插件、方法与 API/能力，不要让操作按钮独自承担机制说明。
3. 每个 handler 必须设置独立的 busy key，在 `finally` 中清除，并只向自己的结果状态写入
   `✓ ...` 或 `✗ ...`；不要把一张卡片的状态复用于无关操作。
4. 用户可见的操作按钮用祈使句并保持具体，例如 `Run login`、`Mount WebView`、
   `Count raw entries`；API 级别或变体放在路径标签或说明中。
5. 如果控件依赖前置状态，应先禁用并提示需要完成什么，而不是让它直接失败；重置状态只影响
   这张检查卡片。
6. 修改卡片时，在同一个变更里同步更新本文件和 [README.md](README.md) 中的测试地图与
   自动化/人工矩阵；如果流程可以安全自动化，再在至少一个场景中配置稳定的 action ID。
