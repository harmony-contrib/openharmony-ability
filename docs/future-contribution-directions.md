# 后续贡献方向：能在 Native Bridge Lab 里直接看见的模块

> 调研基线：2026-12-21，`main` 的 merged `1fc3f94`（PR #170 之后）。当前仓库有 20 对
> `crates/plugin-*` / `plugins/*` 插件，demo 有 33 个稳定 check ID、19 个 Platform 卡片和
> 13 个设备场景。本文优先选择能够本地闭环、在真机上有可见结果、并能遵守仓库成对插件契约的方向。

## 一句话建议

**先做权限状态/重申请，再做 Preferences 持久化，再做 Toast 反馈。** 这三项改动小、没有外部服务
依赖，而且都能立刻在 demo card 上看到效果。下一梯队是 Window 展示控制、播放器级音频控制、
触觉反馈；传感器和 WebView 事件面板更适合作为第二阶段实验项。

如果只做一个最小的 first contribution，选 **权限生命周期（扩展现有 permission 插件）**。
如果想评审时最有“看得到”的 demo 效果，选 **Preferences 持久化（新插件）**。

## 推荐顺序与判断

| 顺序 | 方向 | 现有基础 | demo 可见效果 | 成本/风险 | 建议 |
|---:|---|---|---|---|---|
| 1 | 权限状态与再次申请 | 扩展现有 `plugin-permission` | 状态从 Granted/Denied 更新，已授权不再反复弹窗；拒绝后可走设置页 | 低；需按 API 分级 | **首选** |
| 2 | Preferences 持久化（新插件） | 无 | 启动次数、上次 tab、记住的选项在强停并重启后保留 | 低；无权限 | **首选新插件** |
| 3 | Toast 反馈（新插件） | 无 | 保存/复制/切主题后出现系统 Toast，所有卡片通用 | 低；需要 `ui-context` | **高性价比** |
| 4 | Window 展示控制 | 扩展现有 `plugin-window` | 亮度变化、横竖屏切换、当前窗口截图预览 | 中；必须恢复原状态 | 第二批 |
| 5 | 音频播放控制与打断 | 扩展现有 `plugin-audio` | 卡片内音量滑杆/Mute；打断事件可见 | 中；避免系统级音量 API | 第二批 |
| 6 | 触觉反馈（新插件） | 无 | 按钮轻点/长按/错误有不同的触觉节奏 | 低到中；真机手感只能人工确认 | 第二批 |
| 7 | 传感器 | 无 | 加速度向量实时变化、摇一摇或步数变化 | 中高；权限、功耗和硬件差异 | 实验批次 |
| 8 | WebView 事件账本 | 扩展现有 `plugin-webview` + demo 页面 | 页面标题、导航、加载开始/结束、缩放/全屏、加载错误的实时事件流 | 中；HTML 与回调较多 | 实验批次 |
| 9 | SystemState 更多已有能力 | 扩展现有 `plugin-system-state` | 语言/地区代理读取、后台 idle lock 状态 | 中；`prevent_sleep` 需权限 | 顺手补充 |
| 10 | menu / statusbar / account / updater | 只有能力探测，尚未注册真实插件 | 受设备形态、登录服务或 AppGallery 配置限制 | 高；外部条件多 | 暂不作为首个贡献 |

### 为什么把 Preferences/Toast 放到 Window/Audio 前面

截图式清单把权限排在第一位是正确的；但本仓库已经有完整的 Window/Audio 插件骨架，真正新增
插件模板、且 demo 结果最容易验证的，是 Preferences 和 Toast。它们可以先建立新插件的最小
样板，再为后续 Window/Audio/Sensors 扩卡提供可复制的交付路径。

## SDK 事实核对（本机 API 26 声明）

实现前请以目标 SDK 的 `.d.ts` 为准；以下来自本机 API 26 SDK 的公开声明，**与截图里的部分
`@since` 不一致**，应在 PR 中按实际声明写证据，而不是照抄旧资料：

| 能力 | API 26 本地声明 | 结论 |
|---|---|---|
| `checkAccessTokenSync(tokenID, permissionName)` | `@since 11`，未见 `@systemapi` | 普通应用可做权限状态查询；`tokenID` 从自身 bundle 信息取得 |
| `requestPermissionOnSetting(context, permissionList)` | `@since 21`，`@stagemodelonly`，未见 `@systemapi` | 不能假设 API 12 就有；旧系统必须 gate，并保留现有请求/手动提示路径 |
| `Window.setWindowBrightness` / `setPreferredOrientation` | 本机声明 `@since 11`（不是 9） | 先做 API 检查，记住并恢复原状态 |
| `Window.snapshot()` | callback `@since 9`，Promise `@since 12`；无额外权限标注 | 用实例窗口快照即可，不要先用 `getMainWindowSnapshot` |
| `getMainWindowSnapshot` | `@since 21`，需 `ohos.permission.CUSTOM_SCREEN_CAPTURE`（user_grant） | 依赖额外授权，不是首选入口 |
| `UIContext.getPromptAction().showToast`，`PromptAction.showToast` | 本机声明 `@since 11`；全局 `promptAction.showToast` `@since 11` 但 `@deprecated since 18` | 用 `UIContext.getPromptAction()`，不要用已废弃的全局函数 |
| `preferences.getPreferences/get/put/flush/delete` | 本机声明 `@since 11` 左右；无权限标注 | 先支持 string/bool/number，写入后必须 `flush` |
| `vibrator.startVibration` | API 26 声明存在；`ohos.permission.VIBRATE` 是 `system_grant / normal`、since 7 | 不是运行时弹窗权限，但仍需声明并处理不支持设备 |
| `sensor.on(ACCELEROMETER, ...)` | 需 `ohos.permission.ACCELEROMETER`，`system_grant / normal`、since 7 | 首版做显式开始/停止，别默认常驻 |
| pedometer / `ACTIVITY_MOTION` | `ohos.permission.ACTIVITY_MOTION` 是 `user_grant / normal`、since 7 | 需要权限流程，且运动数据有隐私/功耗影响 |
| `AudioManager.setVolume` | 已 `@deprecated since 9`，需 `ACCESS_NOTIFICATION_POLICY` | 不要为了 demo 改系统音量；做播放器自身音量/打断 |

## 优先方向 1：权限状态与再次申请

### 现状与缺口

`plugin-permission` 现在只有 `request_permission`，demo `PLATFORM-02` 只验证麦克风请求。
用户无法在卡片里看到当前是“已授权 / 已拒绝 / 未决定”，拒绝后也没有明确的恢复路径。

### 建议方案

- 扩展 `PermissionClient`：增加状态读取（用 `checkAccessTokenSync`）和按 API 能力门控的
  `requestPermissionOnSetting`；保持现有 `request_permission` 不变。
- 如果目标 API 低于 21，不要调用设置页重申请；卡片显示平台前置条件，并允许走普通请求或提示
  用户到系统设置中修改。
- 状态查询为 Granted 时，不要再触发 popup；Denied 状态可以再次申请，但要在文案中明确
  “需要用户操作”，不要把 `request_permission_on_setting` 包装成“自动授权”。

### Demo 卡片

建议新卡 `PLATFORM-20 · Permission lifecycle`，只复用当前麦克风权限：

- 状态徽标：`Granted / Denied / Not determined`（以真实返回码映射）
- 按钮：`Refresh status`、`Request microphone`、`Request in settings`（仅在支持的 API 上显示/启用）
- 结果区显示 tokenID 来源、`@since`、原始错误文本和是否走了设置页路径
- 状态变为 Granted 后按钮不重复弹窗；拒绝后保留明确的手动设置提示

可以扩展已有 `platform-safe`，或新增一个只在用户点击时请求权限的场景；默认 smoke 不应偷偷
弹权限框。手动验收要记录设备/API、是否弹出、拒绝后的 UI 和设置页返回结果。

## 优先方向 2：Preferences 持久化插件

### 建议的插件边界

新增 `crates/plugin-preferences` 与 `plugins/preferences`，插件 ID 建议 `ohos.preferences`，
异步模式、需要 `ability` context。首版只暴露：

- `get(key, default)` / `put(key, value)` / `flush()` / `delete(key)`
- 值类型仅 `string | bool | number`，不把任意对象 JSON 化（否则违反本仓库具名 N-API 契约）
- 文件名使用明确实例选项（如 `bridge-lab-demo`），调用 `flush` 后返回成功；ArkTS 侧不能
  在 bridge 外持久缓存某个 `Preferences` 对象。

### Demo 卡片

建议 `PLATFORM-21 · Persistent demo settings`：

- 显示 `Launch count`（每次真正冷启动 +1）和 `Last selected tab`
- 提供一个开关或文本输入，写入后重启 App 仍保留
- 按钮 `Save snapshot`、`Reset demo prefs`
- 可在该卡里显示“本次读取到的值”和“写入/Flush 是否成功”

这是最容易验证的新插件：安装 HAP → 点保存 → 强制停止并重新启动 → 卡片仍显示旧值。场景
可以拆成 `platform-preferences-write` 和重启后的 `platform-preferences-read`；至少要明确
写的是 demo 自己的 preferences 文件，不触碰其他模块数据。

## 优先方向 3：Toast 反馈插件

### 为什么值得做

demo 当前的成功反馈都停留在卡片结果区，用户点了按钮后如果不看底部结果，会以为没有反应。
一个统一的 Toast 反馈能立刻改善所有卡片的 UX；同时它也是“新插件必须使用 `ui-context`”的
好范例。

### 建议方案

- 新增 `crates/plugin-toast` + `plugins/toast`，ID 建议 `ohos.toast`，`requires` 包含
  `ui-context`。ArkTS 侧必须用 `UIContext.getPromptAction().showToast`，不要用已废弃的全局
  `promptAction.showToast`。
- 方法最小：`show(message, duration)`；Rust `Result<()>` 只表示已发出，不代表系统保证显示时长。
- 如果不想新建插件，也可以先把 toast 做成 demo 内的纯 ArkTS UI helper；但那样不能贡献新的
  Rust/HAR 能力，建议做独立插件，再在 demo 中接入 1–2 个动作作为示范。

### Demo 卡片

建议 `PLATFORM-22 · Toast feedback`：

- 两个按钮：`Show success toast`、`Show long toast`
- 动作区块在成功后同时调用 toast（例如剪贴板写入/清空、颜色恢复、偏好保存）
- 记录“toast 请求已发出”的时间/消息，作为自动化可断言的桥接结果；实际视觉 Toast 用截图
  和人工确认（系统 Toast 在无障碍树里不保证可见）

权限：无额外权限；只要正确处理 `ui-context` 销毁和 repeated show。

## 第二批：Window 展示控制

### 现有基础

现有 `WindowClient` 已有 avoid-area、window/client rect、prompt、cursor 等，但本仓库
`plugin-window` 中没有 `set_window_brightness` / `set_preferred_orientation` / `snapshot` 的
Rust facade。窗口插件是继续扩展现有 API 的自然落点。

### Demo 卡片

建议 `PLATFORM-23 · Window presentation`：

- 亮度：`Dim 25%` / `Bright 80%` / `Restore`（只改本 demo 窗口，先记录原值；不要修改系统全局设置）
- 方向：`Portrait` / `Landscape` / `Restore`；在手机上真实观察页面方向，恢复后确认布局仍正常
- 截图：`Snapshot current window` → 在卡片里显示缩略图或尺寸/像素摘要；使用实例 `snapshot()`，
  不要使用需要 `CUSTOM_SCREEN_CAPTURE` 的 `getMainWindowSnapshot`
- 结果要带前后状态，失败保留原始错误；旋转和亮度必须在 `onDisappear`/异常路径恢复

自动化建议：亮度/截图可自动；方向改变会影响布局与滚动，场景必须最后 `Restore`，并在失败
时也提供手动恢复按钮。API 11 gate 与低版本 skip 应在卡片文案里体现。

## 第二批：播放器级音频控制与打断

### 现有基础与限制

`plugin-audio` 目前是 AVPlayer 的 play/pause/replay/release；demo 音频卡已经显示播放状态和
ringer hint。建议扩展**播放器自身**的 `set_volume` / `set_muted` 和 `audioInterrupt` 事件，
而不是调用系统 `AudioManager.setVolume`（本地 SDK 已废弃且需要策略权限）。

### Demo 卡片

在现有 `PLATFORM-05` 增补：

- `Volume 0% / 40% / 100%` 或滑杆、`Mute` / `Unmute`，只影响 demo 自己的播放器
- 卡片显示 `interruptedBy` 事件（如电话/其他音频）和暂停/恢复状态
- 自动化只断言“音量/静音 update accepted”；打断由人工播放其他音频或来电触发，记录事件文本

必须验证切 tab、退后台、release 后不残留播放器/监听器；不把系统铃声音量当作成功条件。

## 第二批：触觉反馈（Vibrator）新插件

- 新插件建议 `ohos.vibrator`，`requires` 可先用 `ability`（按实际平台对象调整）。
- API 26 SDK 的 `vibrator.startVibration`；声明 `ohos.permission.VIBRATE`（system_grant /
  normal），但设备仍可能没有马达或用户关闭触感，必须显示明确 unsupported 结果。
- Demo 卡片 `PLATFORM-24 · Haptic feedback`：`Tick`（短）、`Success`（两下）、`Long`、
  `Stop`。按钮点击后显示“haptic update accepted”；真实触感由人工确认，不要自动断言物理反馈。
- 做好 `stopVibration` 和 Ability 销毁清理，避免长振动无人停止。`VIBRATE` 不是用户弹窗权限，
  不要误用 permission request 流程。

## 实验批次：传感器与 WebView 事件账本

### 传感器（加速度计 / 步数）

- `sensor.on(ACCELEROMETER, callback, options)` 需要 `ohos.permission.ACCELEROMETER`
  （system_grant / normal）；步数需要 `ACTIVITY_MOTION`（user_grant / normal）和隐私说明。
- Demo：新卡显示三轴加速度实时向量、手动 `Start/Stop` 与采样频率；可另做 shake 计数，但
  不要把摇晃作为自动化断言。步数需权限流程和重置按钮。
- 风险：设备/模拟器可能没有传感器；高频采样耗电；退后台/销毁必须 `off` 并清理监听。先做
  Accelerometer，再评估 pedometer；不适合作为第一个贡献。

### WebView 事件账本

- `plugin-webview` 已有 `on_title_change`、`on_page_begin/end`、`on_scale_change`、
  `on_fullscreen_change`、`on_load_error` 等回调，demo 目前只覆盖基本脚本/显隐/样式。
- 在 demo WebView 页面下方加一个只读事件流（最近 N 条：时间、事件、载荷）；页面里放
  “改变标题 / 放大 / 进入全屏 / 触发错误” 的测试按钮，Rust 卡片显示 bridge 收到的事件。
- 现有 open issue 可先核验再选：#32（HTML data 转本地文件/URL）、#83（ArkWeb 拖拽图片白边）。
  #161（`domStorageAccess` 默认值）在当前 builder 中已有默认 true 的实现，先确认并更新 issue
  状态，不要重复写代码。
- 不要在本方向引入 JSON 通信；事件字段用具名 N-API object/array，图片用原始 `Uint8Array`。

## 顺手补充：SystemState 的已有能力

`plugin-system-state` 已实现但 demo 只用 6 个 snapshot 查询：

- `preferred_languages` / `locale_region` / `resolve_proxy` / `package_info` 可以做成
  `PLATFORM-25` 的只读诊断行；
- `prevent_sleep(reason)` / `release_sleep(id)` 是 API 23+ 的 `BACKGROUND_USER_IDLE` running
  lock，需要 `ohos.permission.RUNNING_LOCK`，而且**不是保持屏幕常亮**；卡片要明确写清这一点，
  并始终释放；
- `subscribe_state_events` / `subscribe_media_commands` 可做事件流，但要先做好生命周期清理。

这类改动复用现有插件，风险低于新传感器；适合作为 Window/Audio 之后的“顺手贡献”。

## 暂不作为首个贡献的项

- **menu / statusbar**：当前两台测试设备 `PLATFORM-16` 探测为 false（PC/2in1 形态才可靠）。
- **account / updater**：syscap 存在，但需要 Account Kit / AppGallery 服务配置、真实账号和
  分发条件；demo 只能做人工条件项，无法在普通 CI 中闭环。
- **Files 的 `file_icon` / sandbox `trash_item`**：本机已返回图标解码错误 / `Parameter error`；
  先定位系统限制或错误映射，不要用用户真实文件来“强行成功”。
- **AppControl terminate/restart/hide/show**：有破坏性副作用，继续只做文档/人工项。
- **系统级音量、系统级截图（`getMainWindowSnapshot`）**：前者的 API 已废弃且带策略权限，
  后者需要 `CUSTOM_SCREEN_CAPTURE`；优先做播放器自身控制和实例 `snapshot()`。

## 每个方向共用的交付清单

1. **先写证据**：记录目标 SDK `.d.ts` 的 `@since` / `@permission` / `@syscap` / 是否有
   `@systemapi`；不确定就 gate 或放弃，不绕过未声明权限。
2. **插件成对**：`crates/plugin-<name>` 与 `plugins/<name>` 同时提交，ID / Mode / requires
   一致；Rust snake_case、ArkTS camelCase、action kebab-case；request/response 用具名
   `#[napi(object)]` 并 `impl_bridge_napi_type!`。禁止 JSON、Base64、serde 作为桥接格式。
3. **ArkTS 防御**：边界校验、错误原文保留、会话销毁检查；状态只挂插件实例，AbilityDestroyed
   清理，不缓存 Env / napi_value / ArkTS 对象。
4. **Demo 可见**：使用 `PLATFORM-20` 起的稳定 check ID、稳定 action ID、Reference 元数据、
   `base`/`en_US`/`zh_CN` 文案；在 README 测试地图、覆盖矩阵和自动化/人工矩阵中登记。
5. **验证**：host 单测 / `cargo test -p <plugin> --lib`、`rustfmt`、`ohrs build --arch arm64`、
   ArkTS 构建/`pnpm run test:demo`、真机卡片或场景；失败时记录原始错误（权限、API 版本、
   设备形态）而不是只写“失败”。
6. **证据留存**：设备型号/API、HAP 路径与大小、`hilog` 片段、成功与失败路径原始文本；按本地
   约定可写到 `for-study/04-testing`（不提交）。

## 建议的 first PR 拆分

- **PR A（最小闭环）**：`feat(permission): expose grant status and settings re-request` — 扩展
  permission facade + `PLATFORM-20` + 手动流程/场景。
- **PR B（新插件样板）**：`feat(preferences): add persistent demo preferences` — 新 crates/HAR +
  `PLATFORM-21` + 跨重启场景。
- **PR C（体验层）**：`feat(toast): add UI-context toast feedback` — 新 crates/HAR + demo 示例 +
  截图/人工验收。

每个 PR 尽量只含一个方向；先合并一个，再把它的 ArkTS 注册、包装函数、具名类型和 demo 卡片
模式复制到下一个，避免把多个未验证的平台依赖混在同一个大 PR 中。
