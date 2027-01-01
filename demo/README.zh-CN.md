# Native Bridge Lab（demo）

[English](README.md) | 简体中文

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

详细环境、签名和故障排查见 [在设备上运行](#在设备上运行)。

## 如何阅读一张检查卡片

每张 `DemoCard` 都使用同一结构：

- **路径标签（Eyebrow）**——正在验证的桥接路径或平台 API，例如 `ASYNC PLUGIN` 或
  `NODE CONTENT SLOT · API 20`。
- **标题和说明**——用户可见的操作及其背后的机制。
- **验证内容（What this verifies）**——这张卡片明确的通过条件。
- **验证参考（Reference）**——这张卡片实际调用的插件、方法与 API/能力，便于把结果追溯到库接口。
- **操作按钮**——触发检查的一个或多个按钮。依赖已挂载 WebView 的控件会在挂载成功前保持
  禁用，并显示简短提示。
- **状态和结果**——一般卡片显示 `未运行 / 运行中 / 通过 / 失败`。PLATFORM-20 单独显示
  `已授权` 或 `未授权`，系统调用出错或状态码未知时显示 `失败`。卡片结果只在当前页面实例中保留。

简洁的标题区与标签栏一起固定在顶部，内容在它们下方滚动。用标题区上的 **收起说明 / 显示说明**
按钮可隐藏“验证内容”和“验证参考”区块，获得更紧凑的视图；该设置由所有卡片共享，并在当前
应用会话的标签切换间保留。

## 搜索与排序

每个标签的内容区顶部都有搜索框。输入内容会立即按 Check ID、eyebrow、本地化标题、说明、
验证条件和 Reference 过滤当前标签的卡片；多个词按 AND 匹配。查询由所有标签共享，切 tab
后筛选保留；点“清除”恢复完整列表。筛选只影响可见性，不会重置检查结果或运行状态。

点击搜索框旁的 **↑ 升序** 或 **↓ 降序**，按卡片 ID 末尾的数字排列搜索结果。所有标签共享
排序方向，应用重启后恢复升序。BRIDGE-08 匹配搜索条件时固定在网格上方。WEBVIEW-03 的
预览会随卡片一起移动或隐藏。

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
| PLATFORM-20 | 权限生命周期 | `PermissionClient::check_status`、`request_permission`、`request_permission_in_settings` | 先请求麦克风，拒绝或撤销后通过设置重新申请（API 12+）。申请后自动刷新当前授权状态，已授权时两个入口均跳过弹窗。 |
| PLATFORM-21 | 电池电量与充电状态 | 来自 `batteryInfo` 的 `SystemStateClient::battery_status` | 电量在 0–100 之间；充电状态和插电类型报告平台枚举值，插拔充电器后刷新会更新。 |
| PLATFORM-23 | Toast 反馈 | demo 内的 `show_toast`，使用 `app.with_ui_context_for(0, ...)` 和 `UIContext.getPromptAction().showToast` | 两个按钮分别用平台默认时长和 2000 ms 调用。消息不能为空；显式时长必须在 1500–10000 ms。卡片只说明平台调用已返回，需人工确认 toast 可见。 |
| PLATFORM-24 | 用户受信任 CA 证书 | 通过 `certificateManager.getAllUserTrustedCertificates` 调用 `CertificateManagerClient::list_user_trusted_certificates` | 用户没有受信任 CA 证书时 `count=0` 是有效结果（平台 `undefined` 映射为空列表）；非空时显示数量以及每个 alias/subject。需要 `ACCESS_CERT_MANAGER`；不返回证书内容，不含管理或系统根 CA 列表。 |
| PLATFORM-25 | HUKS 密钥生命周期 | `demo_native` 直接使用 `ohos-huks-binding 0.1.4`：`HuksAlias::generate`、`exists`、`export_public_key`、`delete` | 用 typed `ParamSet::builder()` 生成 RSA-2048 签名/验签密钥，检查存在性，导出公钥并删除 alias。不注册插件，不需要权限；不返回私钥材料。 |
| PLATFORM-26 | 定位开关 | `demo_native` 直接使用 `ohos-location-binding 0.1.0`：`is_locating_enabled()` | 只读查询系统定位开关；true 和 false 都是有效结果。需要 API 13+；不申请权限、不读取坐标、不启动订阅、不修改设置。 |
| PLATFORM-27 | 模糊位置订阅 | `ohos-location-binding 0.1.0`：`LocationRequestConfig`、`UseScene::Navigation`、`LocationSubscription` | 只申请 `APPROXIMATELY_LOCATION`（normal、user_grant），检查开关后以 2 秒间隔订阅，并将订阅保存在 `DemoSession`。只显示来源、精度和年龄（坐标脱敏），提供请求权限/开始/读取快照/停止。不注册 plugin/HAR，不申请精确 `LOCATION`。 |
| PLATFORM-28 | 定位生命周期探测 | demo 内的 `demo_location_lifecycle_probe`，使用 `LocationSubscription::try_stop` 和带 generation 的快照槽 | 需要已授予近似定位权限并打开定位开关。检查空闲快照、空闲 stop、start、重复 start、快照、stop、清空后的快照，以及等待 2.6 秒后的静默检查。`try_stop` 在原生失败时保留订阅；generation 阻止 Stop 后的 in-flight callback 回填。不新增权限/plugin/坐标，也不自动修改系统设置。 |

### 资源（Resource）

| ID | 卡片 | 被测路径 | 通过信号 |
| --- | --- | --- | --- |
| RESOURCE-01 | 原生资源管理器注入 | Ability 级 `ohos.resource` 把 `resourceManager` 推入 Rust | 注入检查返回已安装，raw 目录统计返回非负条数。 |

### 子窗口（Sub-window）

| ID | 卡片 | 被测路径 | 通过信号 |
| --- | --- | --- | --- |
| SUBWINDOW-01 | 子窗口控制 | `demo_sub_window` 拥有自己的 `demo_sub_native` DefaultXComponent | WebView 挂载、键盘避让查询和关闭窗口都在这个窗口内正常响应。 |

## 插件覆盖矩阵

demo 在 `EntryAbility.ets` 中注册了以下插件：

| 领域 | 插件 | 界面 |
| --- | --- | --- |
| 桥接 | `DemoLoginPlugin`、`DemoMainThreadPlugin`、`DemoTypedPlugin` | 桥接标签 |
| Web | `WebviewPlugin`、`WebviewSyncPlugin` | WebView 标签 |
| 平台 | `WindowPlugin`、`PermissionPlugin`、`AccessibilityPlugin`、`UrlPlugin`、`AudioPlugin`、`FilesPlugin`、`DeepLinkPlugin`、`AutostartPlugin` | 平台标签 |
| 系统状态 | `SystemStatePlugin` | 平台标签，`PLATFORM-12`、`PLATFORM-21` |
| 证书管理 | `CertificateManagerPlugin` | 平台标签，`PLATFORM-24`；只读用户受信任 CA 列表，需要 `ACCESS_CERT_MANAGER` |
| 剪贴板 | `ClipboardPlugin` | 平台标签，`PLATFORM-13`；读取受授权限制，写入会覆盖系统剪贴板 |
| 通知 | `NotificationPlugin` | 平台标签，`PLATFORM-14`；展示可能请求通知权限 |
| 导航 | `NavigationPlugin` | 平台标签，`PLATFORM-17`；移动端导航面，用“关闭标签栏”恢复 |
| 条件能力 | 仅能力探测（`canIUse` / `deviceInfo`）；尚未注册插件 | 平台标签，`PLATFORM-16` |
| 诊断 | `FaultInjectionPlugin` | 桥接标签 |
| 资源 | `ResourcePlugin` | 资源标签 |
| 应用生命周期 | `AppControlPlugin` | 已注册；PLATFORM-09 仅验证安全的 `set-color-mode`。terminate/restart/hide 有副作用，不在界面中直接触发。 |

尚未在这个统一 demo 中注册的插件包括 account、menu、statusbar 和 updater。
PLATFORM-16 会先检查它们的设备/服务前置条件；它们仍需要额外的平台、设备或账号配置，应按功能拆成单独的
PR 引入。

PLATFORM-23 使用 demo 内的 `show_toast` helper，不注册 bridge 插件或 HAR。请在组件挂载后调用，
并确保 Rust 与 HAR 版本都包含 #191。`Ok(())` 表示 `showToast` 调用已成功返回，不代表 toast
一定可见。

PLATFORM-25 是特意保留的直接绑定示例：`demo_native` 直接调用
`ohos-huks-binding`，不注册 bridge 插件或 HAR。

### Location demo 覆盖范围

PLATFORM-26（只读开关）、PLATFORM-27（模糊位置订阅）和 PLATFORM-28（生命周期探测）都是
demo 内的直接调用，不是插件或 HAR。PLATFORM-27 只声明并请求
`ohos.permission.APPROXIMATELY_LOCATION`（normal、user_grant），
在 `LocationRequestConfig::start` 前检查开关，使用 `UseScene::Navigation` 和 2 秒间隔，并把
`LocationSubscription` 保存在 `DemoSession`。快照只显示来源、精度和年龄，隐藏坐标；Stop 会
释放订阅。

PLATFORM-28 对共享的 demo 订阅运行确定性探测。Stop 改为使用 `try_stop`，只在成功后清空槽，
原生失败时保留订阅以便重试。快照槽包含 generation；旧 generation 的回调无法在 Stop 或新的
start 后写入。探测检查空闲快照、空闲 stop、start、重复 start、快照、stop、清空后的快照、
等待 2.6 秒后的静默检查，以及第二次 stop。

权限拒绝/撤销、开关关闭和定位服务不可用需要改变设备状态，不会自动切换。PLATFORM-27 会报告
权限/开关错误；暂无结果仍显示为 `waiting for fix`。原生停止失败无法确定性注入；`try_stop`
会保留订阅，供后续 Stop 重试。

本路线不计划精确 `ohos.permission.LOCATION`、后台定位、地理围栏、逆地理编码或历史记录。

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
6. 修改卡片时，在同一个变更里同步更新本文件和 [README.md](README.md) 中的测试地图。
