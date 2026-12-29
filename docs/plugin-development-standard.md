# OpenHarmony Ability 插件开发规范

> 适用于仓库内置插件和业务插件。本文中的“必须”表示合入条件，“应当”表示没有充分理由不得偏离。
> 本文是插件开发的唯一规范文档：从建包、契约定义、线程模型、生命周期、节点挂载到 WebView
> 扩展和验收均以本文为准，不依赖其他架构说明文档。

## 1. 目标与边界

插件是对某一项平台能力的成对封装：Rust 提供业务可调用、强类型的 facade；ArkTS HAR
持有 HarmonyOS 平台对象并实现真正的平台调用。框架 core 只提供通用的桥接 transport、线程
约束、生命周期和 ArkUI 节点树挂载，**不得认识任何具体业务能力**。

一个插件从创建到交付必须按以下顺序完成：

1. 划定能力边界，确定它是异步能力还是必须立即返回的主线程同步能力，并列出它依赖的 context。
2. 建立 `crates/plugin-<name>` 与 `plugins/<name>` 成对包，先固定插件 ID、action 和
   具名 request/response ABI。
3. 在 Rust 实现 `BridgePlugin` marker 与面向业务的扩展 trait/client；在 ArkTS 实现同一契约的
   `BridgePluginFactory`。
4. 将平台对象、生命周期监听、节点与 delegate 留在 ArkTS；将 worker-safe 数据、业务校验和
   Rust closure 留在 Rust。
5. 为 context 未就绪、调用取消、页面 detach、Ability 销毁和重复安装写出确定的处理路径。
6. 在 demo 中分别覆盖异步、主线程同步和（如有）原生节点/平台回调路径，再完成验收检查。

每个插件必须满足以下边界：

- Rust crate 位于 `crates/plugin-<name>`，依赖 `openharmony-ability`；需要复用其他插件类型时依赖
  对应的 `plugin-*` crate（如 `plugin-statusbar` 复用 `plugin-menu` 的类型），但不能依赖 ArkTS
  实现或应用页面；对外通过扩展 trait/client 暴露能力。
- ArkTS HAR 位于 `plugins/<name>`，依赖 `@ohos-rs/ability` 和公共 OpenHarmony Kit（禁止在基础 HAR 中直接导入 `@hms.*` 或 HMS 专属 `@kit.*`，也不在 `build-profile.json5` 中锁死 `"runtimeOS"`）；依赖 HMS 专属 Kit 的平台实现必须拆入独立伴生包 `plugins/<name>-hms`（固定 `"runtimeOS": "HarmonyOS"`），导出 `Hms*Provider` 并通过基础插件构造函数注入（默认回退到抛出确定性 `Unsupported: ...` 错误的 `Unsupported*PlatformProvider`）；Rust 侧依赖了兄弟插件 crate 时，HAR 同样依赖对应的 `@ohos-rs/ability-plugin-<name>`（rs 层与 ets 层的依赖方向保持一致）；基础插件导出对应的 `BridgePluginFactory`。
- 应用入口显式同时组合 Rust 插件 facade 与 ArkTS factory；core 不能反向 import 任意
  `plugin-*` crate/HAR。
- 一个插件只能管理自己的资源、回调和节点。布局、业务页面状态和其他插件资源仍由应用拥有。
- 一个 `DefaultXComponent` 必须对应一个独立 native module/动态库；同一 native module 同时只能归属
  一个活动 Ability session，且在该 session 中最多绑定一个组件。一个 Ability 可以通过多个 module
  放置多个 `DefaultXComponent`，这些组件既可以位于同一窗口，也可以分布在多个窗口。
- 一个 module/component 内可以创建多个 WebView；WebView 的复数能力由唯一 controller ID 和节点
  mount key 实现，不能通过给同一个 module 再挂第二个 `DefaultXComponent` 实现。

目录骨架如下：

```text
crates/plugin-login/
  src/lib.rs                    # BridgePlugin、具名 N-API 类型、LoginExt facade、测试
plugins/login/
  src/main/ets/LoginPlugin.ets  # BridgePluginFactory、HarmonyOS API、生命周期释放
demo/                            # 显式注册 factory，并覆盖真实调用路径
```

历史 `helper/` 中属于某项平台能力的接口必须迁移到对应的成对插件中，不得在 core 新增
“万能 helper”。只有不包含平台能力契约的通用运行时设施（例如模块加载、通用调度）才可留在 core。

## 2. 插件身份与双端一致性

Rust `BridgePlugin` 和 ArkTS plugin instance 是同一个契约的两面。下列字段必须完全一致：

| 字段 | Rust | ArkTS | 规则 |
| --- | --- | --- | --- |
| 插件 ID | `BridgePlugin::ID` | `plugin.id` | 使用稳定、小写、点分名称，例如 `ohos.permission` |
| 执行模式 | `type Mode` | `execution` | 只能是 async 或 sync-main-thread，不能由运行时布尔值决定 |
| context 前置条件 | `REQUIRED_CONTEXTS` | `requires` | 内容完全相同；不能只在一端声明 |

ID、action 和 type name 只能使用 `A-Za-z0-9._-`；action 使用 kebab-case 的动词短语，例如
`request`、`get-avoid-area`、`set-visible`。插件没有独立数字版本；不兼容变更必须使用新的
action/typeName（必要时使用新的插件 ID），不能在原 typeName 下悄悄改变字段或语义。

### 2.1 通用桥接边界

插件不得自行发明 Rust ↔ ArkTS 通信通道。所有出站 action 都使用 core 提供的统一参数顺序：

```text
异步：bridgeInvoke(pluginId, action, requestType, responseType, value, timeoutMs)
同步：bridgeInvokeSync(pluginId, action, requestType, responseType, value)
入站：onBridgeSyncEvent(pluginId, event, requestType, responseType, value)
```

其中 `value` 是当前 `napi_env` 中的真实 N-API value；`requestType` 与 `responseType` 是稳定 ABI 名。
异步出站由 TSFN 将 ArkTS Promise 转成 Rust future：请求只在 ArkTS callback 中编码，响应也在该处
解码为 Rust 所有权数据后才回到 worker。同步出站 `bridgeInvokeSync` 默认只在当前活跃 N-API callback
内使用（`with_main_thread_bridge(...).call_sync`）；Rust worker 也可经 `call_sync_from_worker`
TSFN 通道调用同一函数，执行仍发生在 ArkTS 主线程（见 4.1）。入站事件只能在当前活跃的 N-API
callback 内完成。

C++ N-API 实现也必须使用上述同一边界，且只能在当前 `napi_env` 内创建、读取或返回
`napi_value`。禁止把 `napi_env`、`napi_value`、`napi_ref`、ArkTS object 或 function 放入 worker、
static、跨线程队列或长期缓存。

## 3. 请求与响应：具名 N-API 类型，不使用 JSON

所有插件 action 的 request 和 response 必须通过真实 N-API value 传输，并使用稳定的
`typeName` 作为 ABI 名称。禁止将对象序列化为 JSON 字符串后穿过桥接层，包括
`JSON.stringify` / `JSON.parse`、`BridgeJson`、`call_json`、`bridgeJson`、`requireBridgeJson`
及任何等价封装。

这条规则同样适用于 WebView 的导航、下载、标题等反向回调。当前插件桥没有面向新插件的
JSON event port；ArkTS 回调 Rust 应使用 `context.invokeNativeSync` 和具名类型。

### 3.1 Rust 侧

对象契约必须使用 `#[napi(object)]` 加 `impl_bridge_napi_type!` 固定名字。Rust 字段采用
snake_case，N-API 对象在 ArkTS 中按 camelCase 使用。

```rust
use napi_derive_ohos::napi;
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeContextRequirement, BridgePlugin,
};

pub struct LoginBridgePlugin;

impl BridgePlugin for LoginBridgePlugin {
    type Mode = AsyncBridge;
    const ID: &'static str = "account.login";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::Ability];
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct LoginRequest {
    pub account_id: String,
}
impl_bridge_napi_type!(LoginRequest, "account.LoginRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct LoginResponse {
    pub token: String,
}
impl_bridge_napi_type!(LoginResponse, "account.LoginResponse");
```

`String`、`Vec<u8>` 和基础标量本身也是具名 N-API 类型：`std.string`、`std.bytes`、
`std.bool`、`std.i32`、`std.f64`。因此“string 也是一种类型”，无需为了统一接口再包一层 JSON。

每个公开对象必须有稳定、可读的类型名：内置插件以完整插件 ID 为前缀，例如
`ohos.permission.PermissionRequest`；业务插件使用 `<domain>.<TypeName>`，例如
`account.LoginRequest`。每个 request/response 至少要有单元测试断言 `BridgeNapiType::TYPE_NAME`。

### 3.2 ArkTS 侧

ArkTS 必须先校验传入 `typeName` 和对象形状，再调用平台 API；返回时必须填入对应的 response
`typeName`。不得因类型不匹配而静默降级或忽略字段。

```ts
const LOGIN_REQUEST_TYPE = "account.LoginRequest";
const LOGIN_RESPONSE_TYPE = "account.LoginResponse";

interface LoginRequest {
  accountId: string;
}

class LoginResponse {
  readonly token: string;

  constructor(token: string) {
    this.token = token;
  }
}

function parseLoginRequest(payload: BridgeTypedValue): LoginRequest {
  if (payload.typeName !== LOGIN_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`login requires bridge type ${LOGIN_REQUEST_TYPE}`);
  }
  const request = payload.value as LoginRequest;
  if (!request?.accountId?.trim()) {
    throw new Error("login.accountId must be non-empty");
  }
  return request;
}
```

完整的 ArkTS 实现还必须把 execution、requires 和 factory 固定下来。下面是异步登录插件的最小
骨架；真实平台调用完成后要再次检查 `context.isActive()`，防止 Ability 已销毁仍返回过期结果：

```ts
class LoginPlugin implements AsyncBridgePlugin {
  readonly id = "account.login";
  readonly execution: "async" = "async";
  readonly requires: ["ability"] = ["ability"];

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (action !== "login") {
      throw new Error(`Unsupported account.login action '${action}'`);
    }
    const request = parseLoginRequest(payload);
    const token = await loginWithPlatformApi(context.abilityContext, request.accountId);
    if (!context.isActive()) {
      throw new Error("Ability was destroyed while login was pending");
    }
    return { typeName: LOGIN_RESPONSE_TYPE, value: new LoginResponse(token) };
  }
}

// HAR exports LoginPlugin. The Ability creates a fresh instance through LazyPlugin.
export { LoginPlugin };
```

### 3.3 既有内置插件的契约基线

迁移 helper 或新增 action 时，应以现有插件的类型名、模式和 context 作为兼容语义基线；不兼容
契约必须引入新的 action/typeName，不能修改已有具名 N-API 类型的含义。

| 插件 / action | request → response | 模式 / context |
| --- | --- | --- |
| `ohos.app-control` / `terminate` | `ohos.app_control.TerminateRequest { code }` → `ohos.app_control.TerminateResponse { accepted }` | sync / `ability`；先返回 `accepted`，随后异步 `terminateSelf()`；`code` 仅记录日志，不再传给系统（同步 `ProcessManager.exit` 会被 appspawn 判为 SIGABRT/cppcrash） |
| `ohos.accessibility` / `send-event` | `SendEventRequest { announcement?, elementId? }` → `EventAcknowledgement` | async / ability; exactly one field, API 12 |
| `ohos.accessibility` / `announce-live` | `LiveAnnouncement { text, assertive }` → `EventAcknowledgement` | async / ability; API 18 |
| `ohos.accessibility` / `observe-reduce-motion`, `stop-observing-reduce-motion` | `MotionRequest { id }` → `EventAcknowledgement` | async / ability; observation requires API 23 |
| `ohos.accessibility` / `reduce-motion-changed` | `MotionState { id, enabled }` → `EventAcknowledgement` | scoped main-thread; initial and changed values share one callback |
| `ohos.accessibility` / `subscriptions-ready` | `ohos.accessibility.SubscriptionsRequest {}` → `ohos.accessibility.Subscriptions { screenReader, motionIds }` | scoped main-thread; ArkTS `onInstall` hook reconciles the Rust owner's current routes without threads, blocking futures, or queued replay |
| `ohos.account` / `login`、`silent-login`、`logout` | `ohos.account.LoginRequest {}` / `SilentLoginRequest {}` / `LogoutRequest {}` → `ohos.account.CredentialResponse { openId, unionId, authorizationCode, idToken? }` / `ohos.account.LogoutResponse { accepted }` | async / `ability`；纯 OpenHarmony 基础包默认使用 `UnsupportedAccountPlatformProvider`，HarmonyOS 上通过 `new AccountPlugin(new HmsAccountProvider())`（`@ohos-rs/ability-plugin-account-hms`）或自定义 `AccountPlatformProvider` 注入；`login` 使用 `BridgeCallOptions::for_user_interaction()`；`logout` 撤销当前 Ability 授权 |
| `ohos.permission` / `request` | `ohos.permission.PermissionRequest { permissions }` → `ohos.permission.PermissionResponse { codes }` | async / `ability`；优先取当前组件窗口 hostContext，失败回退 `abilityContext`；IPC 异常向调用方传播 |
| `ohos.permission` / `get-status` | `ohos.permission.PermissionRequest { permissions }` → `ohos.permission.PermissionStatusResponse { statuses }` | async / `ability`；用自身 `appInfo.accessTokenId` 调用 `checkAccessTokenSync`，不触发 UI，状态码顺序与输入一致 |
| `ohos.permission` / `request-in-settings` | `ohos.permission.PermissionRequest { permissions }` → `ohos.permission.PermissionResponse { codes }` | async / `ability`；仅 API 12+ 调用 `requestPermissionOnSetting`，优先当前组件窗口 hostContext，失败回退 `abilityContext`；平台错误向调用方传播 |
| `ohos.url` / `open-url`、`check-scheme` | `ohos.url.OpenRequest { url }` / `ohos.url.SchemeRequest { scheme }` → `ohos.url.OpenResponse { accepted }` / `ohos.url.SchemeResponse { declared }` | async / `ability`；校验当前 Ability 安装清单中的 `viewData` scheme（`open-file` / `reveal-in-dir` 属于 `ohos.files`） |
| `ohos.files` / `file-dialog`、`trash-item`、`get-file-icon`、`open-file`、`reveal-in-dir` | `ohos.files.DialogOptions` / `TrashItemRequest` / `FileIconRequest` / `OpenFileRequest { uri }` / `RevealInDirRequest { path }` → `DialogResponse` / `TrashItemResponse` / `FileIconBytesResponse { png: Uint8Array }` / `ohos.files.Acknowledgement { accepted }` | async / `ability`；`file-dialog` / `open-file` / `reveal-in-dir` 与 PNG/UTD/64 条 LRU 缓存为纯 OpenHarmony；`trash-item` 与 `get-file-icon` 默认由 `UnsupportedFilesPlatformProvider` 返回确定性 `Unsupported` 错误，HarmonyOS 上通过 `new FilesPlugin(new HmsFilesProvider())`（`@ohos-rs/ability-plugin-files-hms`）或自定义 `FilesPlatformProvider` 注入；`get-file-icon` 返回原始 `Uint8Array` PNG（零 Base64，支持 `Resource` / base64 `string` / `Uint8Array` 图标源）；`reveal-in-dir` 启动隐式 `ohos.want.action.viewData` + `uri: "filemanager://openDirectory"` Want（`parameters.fileUri` 虚拟 URI + `external_storage_uuid: "LOCAL"`，不绑定 bundle/ability/module），无匹配处理方或设备不支持时返回显式 unsupported 错误 |
| `ohos.audio` / `update` | `ohos.audio.UpdateRequest` → `ohos.audio.UpdateResponse { accepted }` | async / `ability`；ArkTS 持有 `fs.dup` 独立文件句柄直至播放器释放；`play` 与 `volume` 状态独立收敛 |
| `ohos.autostart` / `enable`、`disable`、`is-enabled` | `ohos.autostart.EnableRequest {}` / `DisableRequest {}` / `IsEnabledRequest {}` → `ohos.autostart.Acknowledgement { accepted }` / `ohos.autostart.IsEnabledResponse { enabled }` | async / `ability`；API 21+ PC/2in1，非 `801` 错误向调用方传播；支持通过 `new AutostartPlugin({ settingsWant })` 自定义跳转设置页 `Want` |
| `ohos.clipboard` / 原生 facade | 纯原生 `OH_Pasteboard` + UDMF（`ClipboardClient::revision` / `read_mime_snapshot` / `read_content`） | async / `ability` 注册身份保留；无桥接 wire 编解码 |
| `ohos.deep-link` / `get-initial-uri`、`get-latest-uri` | `ohos.deep-link.EmptyRequest {}` → `ohos.deep-link.GetUriResponse { uri? }` | async / `ability`；读取当前 session `BridgeHost` 捕获的初始/最新 `want.uri`（零 `AppStorage`） |
| `ohos.fault-injection` / `set-rule`、`clear`、`disable` | `ohos.fault-injection.SetRuleRequest` / `NoopRequest {}` → `ohos.fault-injection.Ack { accepted }` | async / 无 context；每插件实例独立规则表，`"set-rule"` 自动启用、跳过自拦截、`onDispose` 清理定时器和规则 |
| `ohos.updater` / `check`、`download-and-install` | `ohos.updater.CheckRequest {}` / `DownloadAndInstallRequest {}` → `ohos.updater.UpdateStatusResponse { available, version?, versionCode? }` / `ohos.updater.DownloadAndInstallResponse { accepted }` | async / `ability`；纯 OpenHarmony 基础包默认使用 `UnsupportedUpdaterPlatformProvider`，HarmonyOS 上通过 `new UpdaterPlugin(new HmsUpdaterProvider())`（`@ohos-rs/ability-plugin-updater-hms`）或自定义 `UpdaterPlatformProvider` 注入；`download-and-install` 使用 `BridgeCallOptions::for_user_interaction()` |
| `ohos.window` / `show-prompt` | `ohos.window.PromptRequest { windowId, message, detail?, buttons, cancelIndex?, cancelOnTouchOutside }` → `ohos.window.PromptResponse { index }` | async / `ui-context`；目标窗口 UIContext 的系统 AlertDialog（最多 3 个按钮）或 ActionSheet；系统决定样式与位置，退出动画结束后返回原始按钮索引；取消调用立即使回调失效，系统弹窗无主动关闭接口，可能保留至用户关闭或窗口销毁 |
| `ohos.window` / `get-window-stack` | `ohos.window.StackRequest { displayId, windowIds }` → `ohos.window.StackResponse { windowIds }` | async / `ui-context`；从 SDK 可见窗口顺序中筛选请求的本应用窗口，顶部在前 |
| `ohos.window` / `set-custom-cursor` | `ohos.window.CustomCursorRequest { windowId, rgba, width, height, hotspotX, hotspotY }` → `ohos.window.Acknowledgement { accepted }` | async / `ui-context`；RGBA8888，尺寸 1–256 px，热点必须位于图像内；PixelMap 在成功、失败和取消后释放 |
| `ohos.window` / `set-window-icon` | `ohos.window.WindowIconRequest { windowId, rgba, size }` → `ohos.window.Acknowledgement { accepted }` | async / `ui-context`；API 22+ PC/2in1 主窗口，正方形 RGBA8888，最大 1024 px；size=0 且 rgba 为空时恢复应用资源图标 |
| `ohos.notification` / `show` | `ohos.notification.PublishRequest { tag, title, body, actions, silent?, group?, senderName?, image?: Uint8Array, avatar?: Uint8Array, slot? }` → `ohos.notification.Acknowledgement { accepted }` | async / `ability`；统一通知契约：最多 3 个 action；响应 URI scheme 由 ArkTS 工厂可选参数 `NotificationPlugin({ scheme })` 配置（默认 `"ohos-notification"`）；可选图片/头像为原始 `Uint8Array`（零 Base64；图片等比限边 512px，头像最大 16 MiB）、分组、发件人显示名、API 23+ 静默标记、`slot: "default" \| "social"`（社交通信槽位） |
| `ohos.notification` / `set-badge` | `ohos.notification.SetBadgeRequest { count }` → `Acknowledgement` | async / `ability`；0 清除角标，最大 2147483647，不将任意文字当成计数 |
| `ohos.system-state` / `request-suspend-delay`、`cancel-suspend-delay` | `SuspendDelayRequest { reason }` / `CancelSuspendDelayRequest { id }` → `SuspendDelayResponse { id }` / `CancelSuspendDelayResponse { accepted }` | async / `ability`；短时任务超时回调自动调用 `cancelSuspendDelay` 并触发 `suspend-delay-expired` |
| `ohos.system-state` / `resolve-proxy` | `ohos.system-state.ResolveProxyRequest { url }` → `ResolveProxyResponse { directives }` | async / `ability`；HTTP(S)，查询系统已配置 PAC；空结果报错，不降级为 DIRECT；API 20，手机／平板 API 23+ |
| `ohos.system-state` / `preferred-languages` | `ohos.system-state.PreferredLanguagesRequest {}` → `PreferredLanguagesResponse { languages }` | async / `ability`；返回系统首选语言列表，保留顺序 |
| `ohos.system-state` / `get-battery-status` | `ohos.system-state.GetBatteryStatusRequest {}` → `GetBatteryStatusResponse { batteryPercent, chargingState, pluggedType }` | async / `ability`；读取 `batteryInfo.batterySOC` / `chargingStatus` / `pluggedType`，电量 0–100，枚举以 number 传递，无额外权限 |
| `ohos.certificate-manager` / `list-user-trusted-certificates` | `ohos.certificate-manager.ListUserTrustedCertificatesRequest {}` → `ListUserTrustedCertificatesResponse { certificates }` | async / 无 context；API 12 `certificateManager.getAllUserTrustedCertificates`；需 `ACCESS_CERT_MANAGER`；只返回 `uri` / `certAlias` / `state` / `subjectName`；平台零证书时 resolve `undefined`，插件映射为空数组；仅用户 trusted CA，不含详情、管理 UI、UKey 或系统根 CA |
| `ohos.system-state` / `set-now-playing` 与事件流 | `ohos.system-state.NowPlayingRequest { ..., artwork?: Uint8Array }` → `Acknowledgement`；事件经 `SystemStateClient::set_event_sender` / `set_media_command_sender` 按实例路由 | async / `ability`；ID 与 typeName 前缀统一为 `ohos.system-state.*`；事件 sender 挂在 `SystemStateBridgePlugin` 实例并在 `AbilityDestroyed` 清空 |
| `ohos.menu` / 入站 `menu-event`、`menu-open` | `ohos.menu.MenuClickEvent { menuId, windowId }` / `ohos.menu.MenuOpenEvent { windowId }` → `std.bool` | 实例级 `MenuClient::set_click_sender` / `set_open_sender` 传递完整事件和来源窗口 ID（主窗为 `main`），`AbilityDestroyed` 时清空 |
| `ohos.menu` / `set-menubar-items` | `ohos.menu.SetMenubarBytesRequest { items: MenuItemData[], windowId }` → `ohos.menu.Acknowledgement` | async / `ui-context`；纯具名 N-API 结构化菜单（图标为原始 `Uint8Array`，零 Base64/JSON） |
| `ohos.menu` / `popup-items` | `ohos.menu.PopupBytesRequest { items: MenuItemData[], x?, y?, windowId }` → `ohos.menu.Acknowledgement` | async / `ui-context`；纯具名 N-API 结构化弹出菜单（图标为原始 `Uint8Array`），坐标默认为 0 且必须有限 |
| `ohos.navigation` / `set-tabs`、`select-tab`、`set-tab-badge`、`set-tab-title`、`close-tabs`、`set-bar-items`、`set-stack`、`push-window`、`pop-window` | `ohos.navigation.*Request` → `ohos.navigation.Acknowledgement { accepted }` | async / `ui-context`；通过 core `NavigationSlot` 挂载移动端顶部导航栏与底部标签栏，支持避让区自适应与返回栈优先弹出压栈窗口 |
| `ohos.navigation` / 入站 `tab-selected`、`window-popped`、`stack-popped`、`bar-item-clicked` | `ohos.navigation.TabSelectedEvent` / `WindowPoppedEvent` / `StackPoppedEvent` / `BarItemClickedEvent` → `ohos.navigation.EventAcknowledgement { accepted }` | scoped main-thread；同步解码并写入当前 `NavigationBridgePlugin` 实例的事件通道（`NavigationClient::set_event_sender` / `subscribe_events`，`AbilityDestroyed` 时清空） |
| `ohos.statusbar` / `add-items`、`update-icon`、`update-menu-items`、`update-tips`、`remove`、`execute-predefined` | `ohos.statusbar.AddMenuItemsRequest { whiteIcon?: Uint8Array, blackIcon?: Uint8Array, iconSize, abilityName, title, height, moduleName?, loadingStatus?, menuGroups?, hoverTips? }` / `UpdateIconBytesRequest { whiteIcon?: Uint8Array, blackIcon?: Uint8Array, iconSize }` / `UpdateMenuGroupsRequest { menuGroups }` / `UpdateTipsRequest { tips }` / `RemoveRequest {}` / `PredefinedRequest { action, aboutMetadata? }` → `ohos.statusbar.Acknowledgement` | async / `ability`；纯 OpenHarmony 基础包保留 `execute-predefined`、纯 OpenHarmony 托盘类型定义与 RGBA→`PixelMap` 缩放，默认使用 `UnsupportedStatusbarPlatformProvider`，HarmonyOS 上通过 `new StatusbarPlugin(new HmsStatusbarProvider())`（`@ohos-rs/ability-plugin-statusbar-hms`）或自定义 `StatusbarPlatformProvider` 注入；复用 `plugin-menu` 的 `AboutMetadataData`；入站点击通过实例级 `StatusBarClient::set_event_sender` / `subscribe_events` 投递 |
| `ohos.window` / `set-status-bar` | `ohos.window.StatusBarRequest { windowId, enabled, lightContent, background?, animated }` → `ohos.window.Acknowledgement { accepted }` | async / `ui-context`；API 12，windowId=0 路由实际组件窗口；仅修改状态栏，保留导航栏状态；遵循平台主窗口全屏/最大化生效规则 |
| `ohos.window` / `get-avoid-area` | `ohos.window.AvoidAreaRequest { areaType }` → `ohos.window.AvoidAreaResponse { area }` | async / `ui-context`；查询当前 component 所在窗口 |
| `ohos.window` / `set-decorations`、`set-background-color`、`set-blur`、`focus`、`set-focusable`、`move-to`、`resize`、`minimize`、`maximize`、`restore`、`recover`、`show`、`destroy-window` | `ohos.window.*Request { windowId, ... }` → `ohos.window.Acknowledgement { accepted }` | async / `ui-context`；单一窗口 ID 空间：`windowId=0` 为当前组件窗口，`windowId>0` 为 `WindowManager` 托管窗口（窗口创建统一走 `openharmony_ability::window::create_os_window`） |
| `ohos.window` / `get-geometry-on-display` | `ohos.window.WindowIdRequest { windowId }` → `ohos.window.DisplayGeometry { displayId, bounds, contentBounds, componentBounds? }` | async / `ui-context`；显示器内物理像素，区分含装饰外框与原始 OS 可绘制内容（`drawableRect`）；缩放窗口采用实际屏幕矩形，未创建的隐藏窗口明确报错 |
| `ohos.window` / `set-bounds-on-display` | `ohos.window.DisplayBoundsRequest { windowId, displayId, x, y, width, height }` → `ohos.window.Acknowledgement { accepted }` | async / `ui-context`；API 15+ 浮动窗口，位置相对于指定显示器；验证显示器存在，隐藏独立窗口只修改创建参数；保留旧 move-to 语义 |
| `ohos.window` / `is-maximized`、`is-minimized` | `ohos.window.WindowIdRequest { windowId }` → `ohos.window.StateResponse { value }` | async / `ui-context` |
| `ohos.window` / `get-window-rects`、`set-resize-by-drag` | `ohos.window.WindowIdRequest` / `DraggableRequest` → `ohos.window.RectsResponse { windowRect, drawableRect }` / `ohos.window.Acknowledgement { accepted }` | async / `ui-context`；单次 `getWindowProperties()` 原子读取外框与原始 OS `drawableRect`（仅系统装饰，不扣自绘标题栏）、按窗口类型分发边缘拖拽缩放 |
| `ohos.window` / `get-client-rects`、`resize-inner`、`set-client-limits` | `ohos.window.WindowIdRequest` / `ResizeRequest` / `LimitsRequest` → `ohos.window.ClientRectsResponse { windowRect, clientRect }` / `ohos.window.Acknowledgement { accepted }` | async / `ui-context`；在目标窗口对象上按需读取一次 `getWindowProperties()` 并从该窗口 `UIContext` 实测可见 `FloatPage` CSD 标题栏高度，统一扣除 OS SSD 与框架 CSD（菜单/导航槽位仍在客户区内）；`set-client-limits` 全零清除时零属性读取；旧 `set-limits` 保持 `1.0.0-beta.8` 外框语义 |
| `ohos.webview` / `default-clear-resource-cache`、`default-clear-web-storage`、`default-clear-http-auth` | `ohos.webview.DefaultStoreRequest { incognito? }` → `Acknowledgement` | async / `ui-context`；不依赖控制器；分别删除应用共享资源缓存（RAM+磁盘，API 18+，不支持 incognito）、JavaScript 存储、HTTP 认证缓存（不支持 incognito）；调用完成仅表示 SDK 接受同步请求 |
| `ohos.webview` / `create` | `ohos.webview.CreateRequest { id, parentHandle?, incognito?, nativeKeyboard?, ... }` → `ohos.webview.CreateResponse { id }` | async / `ui-context`；`nativeKeyboard: true` 跳过 MainPage 合成键 shim 与合成控制器注册；`WebviewClient::create_with_native_keyboard` 复用同一 `create` action |
| `ohos.webview` / `set-pointer-events` | `ohos.webview.PointerEventsRequest { id, enabled }` → `ohos.webview.Acknowledgement` | async / `ui-context`; opt-in passive input, no create ABI change |
| `ohos.webview` / `pointer-down` | `ohos.webview.PointerEvent { id, nativeTag, x, y, button, modifiers }` → `ohos.webview.EventAcknowledgement` | scoped reverse event; component-local vp; buttons 0–4; Shift=1/Ctrl=2/Alt=4; rejects retired controller generations |
| `ohos.webview` / `default-cookies` | `ohos.webview.DefaultStoreRequest {}` → `CookiesResponse` | async / `ui-context`；结构化 Cookie 列表使用 ArkTS API 23+ `fetchAllCookies`；不要求存在 WebView 控制器；不提供命名隔离数据仓库 |
| `ohos.webview` / `ensure-web-engine` | `ohos.webview.DefaultStoreRequest { incognito? }` → `Acknowledgement` | async / `ui-context`；Rust 默认存储 Cookie 操作前触发宿主 `before-engine-init` 流程，避免原生调用提前初始化引擎、封死自定义协议注册 |
| Rust `WebviewHandle` / `WebviewDefaultStoreClient` Cookie 方法（无桥接 action） | 原生 `ohos_web_binding::CookieManager`（API 12 基线：`fetch_cookie_sync` / `config_cookie_sync` / `clear_all_cookies_sync`） | 调度到 UI 线程执行；`incognito` 与 native tag 一起记录在 controller 登记表中（controller attach 时）；ArkTS 仅保留 `cookies-details`（API 23+）与 `get-url` |
| `ohos.webview-sync` / `get-url` | `ohos.webview-sync.UrlGetRequest { id }` → `ohos.webview-sync.UrlGetResponse { url }` | sync-main-thread / `ui-context`；`WebviewController.getUrl()` 同步读取；控制器由 `ohos.webview` 按宿主 `rootFrameNode` 隔离索引按 WebView ID 解析 |
| `ohos.node`（内置） / `create-container` | `ohos.node.CreateContainerRequest` → `ohos.node.HandleResponse { handle }` | async / `ui-context` |
| `ohos.node`（内置） / `get-root`、`create-container-for` | `ohos.node.WindowRequest { windowId }` → `ohos.node.HandleResponse { handle }` | async / `ui-context`；`windowId=0` 为当前组件窗口，`windowId>0` 为当前模块拥有或正在渲染的托管子窗口；借用根节点不可移动或销毁，目标根节点卸载时自动失效关联句柄 |
| `ohos.node`（内置） / `append-child` | `ohos.node.AppendChildRequest { parentHandle, childHandle }` → `ohos.node.Acknowledgement` | async / `ui-context`；拒绝跨窗口移动、移动根节点或成环 |
| `ohos.node`（内置） / `mount-into-root` | `ohos.node.MountIntoRootRequest { handle }` → `ohos.node.Acknowledgement` | async / `ui-context`；挂入该句柄所属窗口的组件根节点 |
| `ohos.node`（内置） / `dispose` | `ohos.node.DisposeRequest { handle }` → `ohos.node.Acknowledgement` | async / `ui-context`；自底向上级联释放嵌套子句柄，拒绝销毁借用的根节点 |
| `ohos.webview` / 控制器 action | `ohos.webview.ControllerRequest` → `ohos.webview.Acknowledgement` / `StringResponse` / `ScriptResponse` | async / `ui-context` |
| ohos.webview / create-native | NativeCreateRequest { targetId, webview: CreateRequest, settings: NativeSettings } → CreateResponse | async / ui-context; target ID is the non-reused Ability attachment lifetime |
| ohos.webview / configure-native | NativeSettings { id, scrollEnabled, injectedJavascript?, htmlBaseUrl? } → Acknowledgement | async / ui-context |
| ohos.webview / update-document-options | DocumentOptionsRequest { id, javascriptEnabled?, initializationScripts? } → Acknowledgement | async / ui-context; updates the existing controller without navigation; await before the next load; omitted fields retain values and an empty script list clears application scripts |
| ohos.webview / go-back, go-forward, stop-loading | ControllerRequest → Acknowledgement | async / ui-context |
| ohos.webview / can-go-back, can-go-forward | ohos.webview.ControllerRequest → ohos.webview.BooleanResponse { value } | async / ui-context; waits for controller attachment before querying history |
| ohos.webview / native-event | NativeEvent { id, targetId, phase, url, title, loading, canGoBack, canGoForward, message?, code? } → EventAcknowledgement | scoped main-thread; target-indexed callback under Ability dispatch guard; notification failure only logged |
| ohos.webview / native-controller-attached, native-controller-removed | NativeControllerEvent { id, targetId, nativeTag } → EventAcknowledgement | Ability target dispatch guard; attach before navigation; remove before synchronous target retirement |
| ohos.webview / native-node-ready, native-node-retiring | existing ohos.node native receipt types → NodeAcknowledgement | UI-thread callback; decoding is pure, ready explicitly attaches before acknowledgement; retiring requires no context and uses closing hook permit |
| `ohos.resource` / `resource-manager-ready`（入站） | `ohos.resource.ResourceManagerRef`（ArkTS 直接传 `resourceManager` 对象）→ `ohos.resource.ResourceManagerReadyResponse { accepted }` | 入站事件 / `ability`；Rust 侧以 `Arc<Mutex<NativeResourceManager>>` 串行同步访问（`with` / `lock` / `read_raw_file_into`），并在 `module.init` 预置初始句柄使 `Event::Create` 即可读取 |

`clipboard` 仅保留成对 HAR 的注册身份，数据读写直接由 Rust 调用原生 `OH_Pasteboard` 与 UDMF 完成；文本 metadata 由 `ClipboardClient::with_metadata_mime_type` 配置。

Accessibility motion routes are Rust-owned RAII registrations. Drop removes local
delivery only; `close().await` explicitly unsubscribes through the current session.
The ArkTS instance shares one system listener across its subscribed routes, prunes
retired IDs when a named motion acknowledgement returns `accepted = false`, and
unsubscribes its exact callback when no routes remain or the session disposes.
Ship the matching Rust/HAR pair for the new ready handshake; old motion request
fields remain unchanged. Animation behavior and announcement policy belong to consumers.

`resource` 是纯入站插件：ArkTS wrapper 在 `ability-create` 时经 `invokeNativeSync` 推送平台
对象，Rust 在 `on_main_thread_event` 解码的同一 N-API callback 内把它转成 native 指针；对象
引用不得跨线程保留。该插件没有出站 action。

入站事件 sink 在 `NativeAbility.onCreate` 中 `module.init` 之后立即 attach（`attachBridgeEventSink`），
不依赖 UI 渲染；因此只依赖 `ability` 的插件可以在 `ability-create` 就推送事件，无需等到
`ui-context-ready`。`DefaultXComponent.aboutToAppear` 中的 attach 保留为同一 module 对象的幂等
兜底。

`permission` 的结果顺序和失败码 `-1`、`window` 的四个避让区、`app-control` 的同步
`terminate` 契约（先返回 `accepted`，再异步 `terminateSelf()`；不得改回同步退出进程）、
WebView 的 controller ID 都是既有语义，迁移为插件后不得丢失；WebView 的命名 slot 语义已被
"一棵树 + `parentHandle` 组合"归一化取代。


### 3.4 桌面窗口适配扩展

| 插件 / action | request → response | 生命周期与行为 |
| --- | --- | --- |
| `ohos.app-control` / `restart` | `ohos.app_control.RestartRequest` → `ohos.app_control.RestartResponse` | sync / `ability`；重启当前调用 Ability，平台失败向调用者传播 |
| `ohos.menu` / `popup-menubar` | `ohos.menu.PopupMenubarRequest` → `ohos.menu.Acknowledgement` | async / `ui-context`；保留来源 windowId、内容局部 vp 坐标和可选 restoreFocusId |
| `ohos.menu` / `popup-commands` | `ohos.menu.PopupCommandsRequest` → `ohos.menu.Acknowledgement` | async / `ui-context`；命令 ID 唯一，点击仍经既有菜单事件分发 |
| `ohos.window` / 入站 `move-requested` | `ohos.window.MoveRequested` → `ohos.window.MoveResponse` | 在原生 touch 回调栈同步决定是否开始拖窗，不可 await |
| `ohos.window` / 入站 `close-requested` | `ohos.window.CloseRequested` → `ohos.window.CloseResponse` | 同步返回 preventClose，让应用完成未保存内容确认 |

交互调用可使用 `BridgeCallOptions::for_user_interaction()` 等待用户决定，不设墙钟期限；
session 销毁仍取消调用。普通平台操作保留默认期限。文件选择支持 `open-mixed` 和可选
`parentWindowId`；窗口销毁和取消后不得在其他窗口弹出迟到的选择器。


## 4. 执行模式由 trait 限制

`BridgePlugin::Mode` 是封闭 trait 的关联类型，不是可随意切换的配置。它把不正确的线程调用变成
编译期不可表达或运行时立即报错的情况。

| 模式 | Rust 标记与入口 | ArkTS 实现 | 适用场景 | 禁止事项 |
| --- | --- | --- | --- | --- |
| 异步 | `type Mode = AsyncBridge`；`BridgeRuntime::call_async` | `AsyncBridgePlugin.invokeAsync` | 登录、权限、网络、WebView 控制器、等待生命周期或节点 | 保存 `Env`、`napi_value`、ArkTS object、`UIContext` 或 `FrameNode` 到 worker |
| 主线程同步 | `type Mode = MainThreadSyncBridge`；主线程在导出的 N-API callback 持有 `Env` 时经 `with_main_thread_bridge(...).call_sync`；Rust worker 经 `BridgeRuntime::call_sync_from_worker`（TSFN，执行仍在主线程） | `MainThreadSyncBridgePlugin.invokeSync` | 需要立即返回的平台决定，例如退出、同步窗口查询、同步拦截决策 | `await`、返回 Promise、阻塞等待、投递后再取结果；worker 不能直接用 `call_sync`（无 `Env`），必须走 `call_sync_from_worker` TSFN 通道，且该通道不能从 N-API 主线程调用（会死锁） |

异步 facade 可被 Rust worker 调用，但它传入和拿回的必须都是 `Send + 'static` 的 Rust 所有权数据：

```rust
let response = app.bridge()?
    .call_async::<LoginBridgePlugin, LoginRequest, LoginResponse>(
        "login",
        LoginRequest { account_id },
        BridgeCallOptions::default(),
    )
    .await?;
```

同步 plugin 的 `BridgeMainThread<'env>` 是 `!Send + !Sync`、不可 clone，生命周期仅限当前活跃
N-API callback。业务 facade 必须把 `Env` 作为显式参数接收，而不是缓存它：

```rust
pub trait AppControlExt {
    fn terminate(&self, env: &napi_ohos::Env, code: i32) -> napi_ohos::Result<()>;
}

// 在 #[napi] 导出的回调内调用：
app.with_main_thread_bridge(env, |bridge| {
    bridge.call_sync::<AppControlBridgePlugin, TerminateRequest, TerminateResponse>(
        "terminate",
        TerminateRequest { code: 0 },
    )
})?;
```

#### 4.1 子线程同步调用（TSFN）

同一 `MainThreadSyncBridge` 插件还可在 **Rust worker** 中调用，执行仍发生在 ArkTS 主线程。子线程
没有 `Env`，无法直接触碰 `bridgeInvokeSync` 的函数引用，唯一正确路径是 TSFN：worker 把具名
request 投递到主线程，主线程调用同步插件并解码具名 response，再经 oneshot 把 Rust 所有权数据
送回 worker：

```rust
// 必须从 Rust worker 线程调用；N-API 主线程会死锁，框架会立即报错拒绝。
let response = bridge
    .call_sync_from_worker::<AppControlBridgePlugin, TerminateRequest, TerminateResponse>(
        "terminate",
        TerminateRequest { code: 0 },
    )
    .await?;
```

约束：

- 只能从 worker 调用；从 N-API 主线程调用 `call_sync_from_worker` 会立即返回错误（await 自己的
  TSFN 队列会死锁）。
- 同步插件仍在 ArkTS 主线程同步执行，必须立即返回，不能反过来等待调用方 worker。
- request/response 必须是 `Send + 'static` 的 Rust 所有权数据；编码与解码都在主线程 callback 内
  完成，worker 只收到解码后的具名 response，不接触任何 N-API/ArkTS 对象。
- 该通道复用 `bridgeInvokeSync` 线格式，ArkTS 侧无感知；与主线程 `call_sync` 使用同一份
  ID/action/typeName 契约。

ArkTS 平台回调进入 Rust 的 `on_main_thread_event` 是**入站 scoped callback**，不是第三种
执行模式。它也必须在当前 N-API callback 内完成；如果需要做耗时工作，只能先复制已解码的 Rust
所有权数据给 worker，并立即返回本次回调的响应。

## 5. 生命周期与 context

平台对象只保留在 ArkTS。Rust 只能收到受控 lifecycle event 和当前 callback 内的具名 N-API value，
绝不能长期保存 `UIAbilityContext`、`WindowStage`、`UIContext`、`WebviewController` 或 ArkUI node。

插件必须在 Rust 和 ArkTS 两端声明相同的 `REQUIRED_CONTEXTS` / `requires`：

| requirement | 就绪时点 | 适合的能力 |
| --- | --- | --- |
| `ability` | `NativeAbility.onCreate` 已建立 Ability context | 权限、应用控制、登录会话 |
| `window-stage` | `NativeAbility.onWindowStageCreate` | 只依赖 Ability `WindowStage` 的 stage 级能力 |
| `ui-context` | 该 native module 唯一的 `DefaultXComponent` 已建立 UI context、实际 Window 并注入根 `FrameNode` | 组件窗口/避让区、WebView、任意 ArkUI/FrameNode 插件 |

`BridgeHost` 只会在 requirements 都就绪后调用 `onInstall`，并向延迟激活的插件重放有限的生命周期
历史。插件如需监听销毁、配置或内存事件，应在 ArkTS `onLifecycle` 或 Rust
`BridgePlugin::on_lifecycle` 中处理，而不是替代或绕开 `NativeAbility` 原有生命周期链。

生命周期的调用顺序必须保留为下列链路；插件只能订阅它，不能把原 native module 的 lifecycle
callback 替换掉：

OpenHarmony SDK 中 `UIAbility.onCreate`、`onWindowStageCreate` 和 `onWindowStageDestroy` 是同步
`void` 回调，平台不会等待它们返回的 Promise；只有 `onDestroy` 允许返回 Promise。因此这些系统入口
必须同步捕获参数并把异步工作放入同一个 Ability 级 FIFO，不能把 `async onCreate` 等方法本身当作
生命周期屏障。BridgeHost 内部也必须按 module/session 串行生命周期任务，使配置、内存、WindowStage、
UIContext 和销毁事件不能相互穿插。单个插件的 lifecycle/onDispose 失败只能记录，不能中断后续插件；
session 开始关闭后必须拒绝新调用并取消未完成调用。

1. `NativeAbility.onCreate` 先预创建 module/session 对应的 `BridgeHost`，但暂不实例化或安装业务
   plugin；随后把通用 `BridgeRuntime`/主线程 endpoint 作为 module/session transport 注入 native
   module。`init` 完成后，Rust 返回该 module 实际注册的 `{ id, execution, requires }` 声明，Host
   自动从 Ability 的 factory 列表选择同 ID 实现并硬校验模式/context；插件本身和业务装配均不接触
   module 路由。该 transport 与组件 render 生命周期解耦，使用独立 `bridgeOwner` 防止旧 session
   清理新 endpoint；Rust lifecycle/event sink 均已 attach、Rust 已收到
   `AbilityCreated` 后，Host 才把 `ability` 标记为 ready，执行 `onInstall` 并发出
   `ability-create`。因此 ability-only plugin 的 `onInstall` 可以安全调用 `invokeNativeSync`，Rust
   ability-only 出站调用也不需要等待 `DefaultXComponent` appearance。
2. `NativeAbility.onWindowStageCreate` 先提供 Ability 级 `WindowStage`，再发出
   `window-stage-create`；`windowStageEvent` 仍分发给每个 module。size/rect/avoid-area/keyboard
   不是 Stage 广播：每个 Host 必须从自己组件的 `UIContext.getWindowName()` 解析实际 Window，独立
   注册监听，并只转发给该 module 的原 Rust lifecycle。Stage create/destroy 使用 generation token：
   已入队的 create 在 destroy 后不得重新把 context 标记为 ready。自定义页面通过
   `loadWindowStageContent` 加入这个受控事务，不得从平台回调启动脱离队列的 Promise。
3. generic bridge transport 与 native event/lifecycle sink 均由 `NativeAbility` 按 module/session 管理，
   不依赖组件 appearance；组件 detach 也不得清空 transport。
   `DefaultXComponent.aboutToAppear` 只以本次 appearance 唯一的 `renderOwner` 保存 Rust `RootNode`，
   再向该 module 的 `BridgeHost` 注入 UIContext + 根 `FrameNode` 并通知 `ui-context-ready`。Host 必须
   拒绝第二个组件并提示改用不同 native module。一个 Ability 的多个 module/Host 各自拥有独立 ready
   状态和根树。
4. UI 消失时，`detachComponent` 发出该 module 的 `ui-context-destroy`，并卸载 keyed 节点与句柄
   节点。WindowStage 销毁时每个 module 都 detach 自己的组件并发出
   `window-stage-destroy`；Ability 销毁时发出 `ability-destroy` 并 dispose 整个 session（session
   销毁时由各 `BridgeHost` 级联卸载本 module 的节点，根 `FrameNode` 本身由 `DefaultXComponent`
   在等待 Host 清理屏障后销毁）。Event sink 和 bridge transport 都属于 module/session，只在 session
   dispose 时分别解除；transport 的 `bridgeOwner` 与组件的 `renderOwner` 不得混用。
5. `configuration-updated`、`memory-level`、window-stage event 等保持由 `NativeAbility` 原有链路
   分发，同时作为受控 lifecycle event 交给已安装插件。

Rust 侧插件在一个 Ability session 中首次满足 requirements 后视为已激活：即使 UIContext 或
WindowStage 已先销毁，它仍必须收到该 session 后续的 `ui-context-destroy`、
`window-stage-destroy` 和 `ability-destroy`。下一次 `ability-create` 必须清空上一 session 的 readiness
和 lifecycle history，再从新会话开始重放，禁止把旧 Ability 事件带入新实例。

ArkTS plugin context 是一个 Host/session 范围的能力视图，但不暴露 native module 名称。框架可能在
同一进程创建多个同类 plugin instance；实现方必须正确处理重复构造、并发调用和独立 dispose，不能用
module 名分支业务逻辑。实例局部资源直接保存在实例上；平台本身只有一个进程级对象时，应使用显式的
进程级 coordinator 和不可复用 owner token，并用 `sessionId` 隔离仍属于 session 的外部状态。

规则如下：

- 异步调用可以等待 context 就绪；等待必须受 `BridgeCallContext.onCancel` 约束。调用超时或
  Ability/session 销毁时，Host 会取消调用；插件在 `ui-context-destroy` / `window-stage-destroy`
  时必须通过 lifecycle 释放关联资源，并让后续结果或 mount 失败可见。
- 同步调用不能等待。context 未就绪、插件尚未安装或节点未挂载时必须立即报错，由调用方在后续主线程
  callback 重试。
- `onDispose` 必须幂等，负责移除平台 delegate、取消订阅、卸载节点、清空 controller/tag 映射。
  单个插件释放失败不能阻断其余插件释放。
- 普通反向事件必须使用当前 plugin instance 的 `invokeNativeSync`。只有 ArkWeb engine 这类平台明确
  为进程级的状态转换，才可使用 `invokeNativeSyncProcessWide` 同步通知所有已激活且装配同一插件的
  Rust facade；广播仍必须使用具名 request/response，且任一参与者拒绝都应中止初始化。
- `onInstall` / `onLifecycle` / `onDispose` 在独立的 bounded hook scope 中执行；scope 通过
  `BridgePluginHookContext.onCancel` 通知取消，默认 watchdog 为 5 秒。插件不得忽略取消后继续挂载
  节点或回写平台状态；单个 hook 超时只会把该插件标记失败并继续 session teardown。
- 禁止用 `setTimeout`、轮询或固定延迟猜测页面、controller 或 context 是否已经就绪。等待条件必须由
  生命周期或真正的平台完成事件驱动。
- 节点挂载无需等待：session 根在 `ui-context-ready` 之前已注入，`onInstall` 内即可挂载。创建到
  挂载之间的取消（调用超时 / session dispose）仍必须让 mount 的失败可见，不能在已销毁的根上重建节点。

ArkTS 插件挂载节点的标准形态：

```ts
context.appendChild(
  "account.login.surface",
  node,
  () => node.dispose(),
);
```

## 6. ArkUI 节点树与挂载（每 module/component 一棵树）

需要渲染内容的插件（WebView、地图、相机、视频等）都是 **FrameNode 提供者**：它们把节点挂进
目标 native module 唯一组件的根树，不写进 `DefaultXComponent`，也没有 WebView 专用插槽。

- 每个 module/session 只有一棵根树和至多一个已 attach 的 `DefaultXComponent`。组件先创建根
  `FrameNode` 并注入 `BridgeHost`，再发出 `ui-context-ready`；因此插件在 `onInstall` 里可以直接
  `context.appendChild(...)`，**不存在命名插槽、注册表、waitFor/require 或就绪计时器**。
- `context.appendChild(key, node, cleanup)` / `context.removeChild(key)`：key 必须以插件 ID 为前缀
  且在插件内唯一，是插件的清理凭证。session dispose 时 `BridgeHost` 级联卸载并执行 cleanup。
- 根 `FrameNode` 归 `DefaultXComponent` 所有（`NodeController` 内部状态），UI 消失时由它整树销毁。
- 覆盖层的全窗口布局容器使用 `HitTestMode.None`，让未被插件内容覆盖的区域继续交给下层
  XComponent。插件中实际接收触摸的 ArkUI 组件应在自身范围设置
  `.hitTestBehavior(HitTestMode.Block)`，避免同一次触摸同时触发插件和下层 GPUI；不要把
  `Block` 放在全窗口容器上，否则会吞掉内容外的触摸。WebView 插件在 `Web` 节点上设置该规则。
- Rust 通过内置 `ohos.node` 插件以**不透明 u32 句柄**组树（`create-container` / `append-child` /
  `mount-into-root` / `dispose`）；`FrameNode` 值本身不跨 N-API 边界。Rust 可用
  `app.node()?.create_container()` 建容器，把 WebView 等插件节点作为子节点挂进去，再
  `mount_into_root` 整体挂载——旧的"webview 模式 vs 自定义节点模式"二分法被归一化为同一操作。
- WebView 插件：`CreateRequest` 不带 `parentHandle` 时全屏挂根（默认行为）；带
  `parentHandle`（`ohos.node` 容器句柄）时挂到调用方树上。
- 业务层级 = 页面 `Stack` 声明顺序。业务内容放在 `DefaultXComponent` 前/后即得到下/上层级：

```ts
Stack() {
  this.BusinessUnderlay()                    // 插件树之下
  DefaultXComponent({ moduleName: "demo_native" })
  this.BusinessOverlay()                     // 插件树之上
}
```

这套规则同时保留 WebView 与 XComponent 的混合接入，并允许任意插件（以及 Rust 组树）接入 node
节点；没有命名插槽、注册表或对业务布局的隐式所有权。

### 6.1 多 XComponent 与多窗口

多组件由多 native module 实现，不在一个 Host 内再建立 window/surface 子注册表。例如 Ability 声明
`moduleName = ["main_native", "sub_native"]`，主窗口组件使用 `main_native`，子窗口组件使用
`sub_native`。两个 module 各自拥有独立 Rust `OpenHarmonyApp`、BridgeHost、插件实例、UIContext、
根节点、挂载表和 `ohos.node` 句柄表。

- `DefaultXComponent` 不提供 `windowKey`/`surfaceKey`；`moduleName` 就是组件的唯一所有权边界。
- 同一个 module 的第二次并发 attach 必须失败；组件正常 disappear 完成 detach 后可以由同 module
  后续 appearance 重新 attach。
- 每个 module 独立发出 `ui-context-ready` / `ui-context-destroy`。一个窗口/组件销毁不得清空其他
  module 仍存活的 WebView、controller 或节点。
- 每次 `DefaultXComponent` appearance 都有独立 `renderOwner`；Rust derive 层只保存当前 module
  唯一的 `RootNode`，并在 native 导出边界拒绝第二次并发 render。owner 只用于防止旧组件的清理误删
  后续 appearance，同时必须贯穿 XComponent surface/input/frame callback，防止旧 surface 的延迟
  回调覆盖新组件的 raw window、IME 或尺寸。组件快速消失会使 generation 失效并取消 pending
  attach，旧异步 continuation 不得重新挂载已经消失的组件。
- `BridgePluginContext` 的 `getUIContext` / `getRootFrameNode` / `appendChild` / `removeChild` 均只操作
  当前 Host 的组件，不接受窗口 key；`getWindow()` 通过该 UIContext 定位组件实际所在窗口，不能用
  Ability 的主窗口替代 sub window。`getFrameNode(handle, expectedWindowId?)` 与
  `getFrameNodeWindowId(handle)` 解析当前 Host 发放的 `ohos.node` 句柄并校验所属窗口，避免跨
  `UIContext` 挂载。
- Window size/rect/avoid-area/keyboard/focus/status listener 与组件 attach/detach 同寿命，回调必须校验当前
  组件状态；主窗口事件不得广播给 sub-window module，旧窗口的延迟回调也不得命中新 appearance。
  - `NativeAbility` 的主窗口 listener 通过 `collectMainWindowRecipients` 只转发给**尚未绑定组件**的 module，
    或已绑定到该同一主窗口但自身组件通道监听注册失败（`!info.hasChannel(channel)` 恢复回退）的 module
    （首次快照仅补发给尚未绑定的 module）；无匹配接收者时不额外读取窗口属性；所有已注册主窗口监听在
    `detachWindowListeners()` 成对解绑。已成功建立组件监听的 module 一律由自己 `BridgeHost` 在组件
    实际 Window 上的 listener 投递，不重复投递已活跃的组件监听，也绝不向 sub-window module 广播主窗口事件。
  - `ohos.window` 的 `get-window-rects` 与 `get-geometry-on-display` 继续直接返回原始 OS `drawableRect`；
    而 `windowRectChange` 通道（驱动 `OpenHarmonyApp::inner_rect_for`）保持同步直达、不做节流也不推迟到下一帧，
    同时与 `get-client-rects` / `resize-inner` / `set-client-limits` 对称，对存在可见 `FloatPage` CSD
    `WindowTitleBar` 的子窗口扣除标题栏高度（布局前不可读时省略 `drawable`）。
  - 仅在 `WindowTitleBar` 面积变更/卸载以及 `setDecorations` / `setFullscreen` 切换时，以纯事件驱动、
    按观察者去重的方式同步刷新 `FloatPage` 的 client `drawable`（零定时器、零延迟队列）；菜单与导航插槽仍位于
    客户区内部，`DefaultXComponent`、`FloatPage` 内容区、菜单与导航的布局回调不得触发窗口属性读取或几何推送。
- `ohos.node` action 与 `WebviewCreateRequest` 不使用任意 `window_key` 字符串，而是在需要操作托管子窗口时
  通过整数 `windowId`（`0` 为当前组件窗口，`>0` 为当前模块拥有或正在渲染的托管子窗口）限定目标窗口
  与 `UIContext`（如 `ohos.node` 的 `get-root` / `create-container-for` 与 `WebviewCreateRequest.window_id`），
  并禁止跨窗口移动节点或混用不同窗口的 `parentHandle`；若另一窗口由其他独立 native module 托管组件，
  仍应调用该 module 导出的 Rust API。
- 一个 module/component 内的 `WebviewSurface.entries` 按 WebView ID 保存多个 controller；不同 ID
  必须并存并使用独立 mount key，同 ID 的重新 create 才替换旧实例。所有 controller 平台回调都要
  携带内部 native tag，并在 Rust 分发前校验当前 generation，禁止旧实例的延迟回调命中替代实例。
- ArkTS factory 不声明适用 module。每个 Rust native module 在 `init` 后导出自己的 plugin 声明，
  `BridgeHost` 自动选择匹配 factory；未注册该 Rust facade 的 Host 不 attach、安装或接收该插件事件。
  factory 可能为结构校验创建候选实例，因此 constructor 必须无平台副作用；资源创建只能放在
  `onInstall` 或 action 中，并在 `onDispose` 对称释放。

## 7. 平台回调与 WebView 特例

平台回调若需要 Rust 立即决策，ArkTS 必须调用：

```ts
context.invokeNativeSync(event, requestTypeName, responseTypeName, value)
```

Rust 在 `BridgePlugin::on_main_thread_event` 中按事件名和具名 request/response 类型处理。回调不能
持有 ArkTS Function/ObjectRef，也不能异步地再返回本次平台决定。每个可拦截事件必须记录失败语义：
例如导航拦截通常 fail-open，下载准入通常 fail-closed；通知型事件失败只记录并继续平台流程。

所有 synchronous platform callback 均应按以下方式实现：ArkTS 立即解码平台参数为具名 request，调用
`invokeNativeSync`，验证具名 response 后在同一回调栈中返回给平台；Rust 则在
`on_main_thread_event` 中立即给出响应。事件 handler 可把已解码的 Rust owned data 投递给 worker
做记录或后处理，但不得把本次响应留给 worker 决定。

WebView 插件还必须遵守：

- 自定义 scheme 通过 `WebviewProtocol::register` 在 Web engine 初始化前声明；初始化后不允许
  再新增 scheme。
- ArkWeb engine 是进程级资源，而每个 native module 有独立 Rust static 状态。首次 WebView create
  负责初始化 engine；之后每个创建 WebView 的 module 仍必须收到 `engine-initialized`。晚于 engine
  启动才加载的 module 只能复用进程已注册且 options 完全相同的 scheme；新增或冲突声明必须确定性
  失败，普通 WebView/controller 不受影响。
- tag 对应的自定义 protocol、JavaScript proxy 和回调订阅应在 `create` 前声明。controller attach 后，
  必须先安装 delegate/protocol/proxy，再启动首次导航。
- 自定义 protocol 处理 URL 请求；页面 JS proxy 处理 `window.<object>.<method>()` 调用，两者不能
  混为同一种桥。
- 创建时的样式语义（包括 transparent）必须在 `create` action 里完整表达，不能要求业务在创建后
  补一次调用才能得到旧 helper 的效果。
- WebView 的导航、下载开始/结束、标题、controller attach/remove 都是具名 N-API 的同步入站事件；
  出站的 create、evaluate script、load URL 等仍为异步 action。

### 7.1 WebView 回调契约与失败策略

WebView 的 callback builder 必须在 `WebviewClient::create` 前按 facade-local WebView ID 声明。Rust 保存的是
`Send + Sync + 'static` closure，而不是 ArkTS 函数；ArkTS 在创建时只拿到订阅快照，以决定是否安装
对应 ArkWeb delegate。

| ArkWeb 时点 | Rust 事件/契约 | 默认或错误语义 |
| --- | --- | --- |
| engine 初始化前/后 | `EngineLifecycleEvent` → `EngineLifecycleResponse` | 初始化前 flush scheme，进程内校验同名 scheme options，初始化后封存声明 |
| controller attach/remove | `ControllerEvent` → `EventAcknowledgement` | attach 时安装 proxy/protocol，remove 时清理状态 |
| `onLoadIntercept` | `NavigationRequest` → `NavigationResponse` | 未订阅或 handler 失败时 `intercept = false`，fail-open |
| `WebDownloadDelegate.onBeforeDownload` | `DownloadStartRequest` → `DownloadStartResponse` | 失败时取消下载，fail-closed；允许改写临时保存路径 |
| `onDownloadFinish` / `onDownloadFailed` | `DownloadEndEvent` → `EventAcknowledgement` | 含 success 与可选 temp path；通知失败只记录 |
| `onTitleReceive` | `TitleChangeEvent` → `EventAcknowledgement` | 通知失败只记录 |
| `onScaleChange` | `ScaleChangeEvent { id, nativeTag, oldScale, newScale }` → `EventAcknowledgement` | 通知型（无 getter，唯一可观察实际缩放值的方式）；未声明 `scale_change` 回调时不转发，ArkTS 分发失败只记录 |
| `onFullScreenEnter` / `onFullScreenExit` | `FullScreenChangeEvent { id, nativeTag, entering }` → `EventAcknowledgement` | 通知型；`entering=true` 进入元素全屏（含系统返回手势退出），运行时据此联动窗口全屏；未声明 `full_screen_change` 回调时不转发 |

`onFullScreenEnter` 携带的 `FullScreenExitHandler` 保存在对应 WebView entry 上，在 entry 卸载或 session 清理时自动调用 `exitFullScreen()` 释放全屏状态；正常退出仍由页面自身或系统返回手势触发（`onFullScreenExit` 照常上报 `entering=false`）。

`transparent` 是 create 时的行为：当 `.transparent(true)` 且未显式指定 background color 时，ArkTS
必须在创建根节点时使用透明色 `#00000000`；显式 background color 优先。不能把这一语义退化为
“创建后业务再调用一次 set-background-color”。

### 7.2 自定义 protocol 与页面 JavaScript

自定义 scheme 与页面 JavaScript bridge 是两项不同能力：前者处理 URL 请求，后者处理
`window.<object>.<method>()` 调用，不能混用同一个 handler 或生命周期。

1. 应用在 `#[ability]` 初始化期间通过 `WebviewProtocol::register` 声明 scheme 及 option；该步骤
   必须早于 `WebviewController.initializeWebEngine()`。
2. 第一个 WebView create 在初始化 ArkWeb engine 前，通过 `invokeNativeSyncProcessWide` 向所有已
   激活、装配 `ohos.webview` 的 Rust facade 广播 `seal-engine-schemes`，先冻结并聚合校验所有
   scheme/options；校验通过后才广播 `before-engine-init`，由各 facade flush 自己的 scheme 声明。
   ArkTS 随后初始化 engine，再广播 `engine-initialized` 封存声明集。
   `EngineLifecycleEvent` 必须携带已封存的进程级 scheme/options 集合。该 engine 事件只依赖
   `ability`，controller 等其余事件仍依赖 `ui-context`。封存后新增 scheme 必须确定性失败；Ability
   重建或后加载 facade 重复声明完全相同的 scheme + options 是幂等操作。每个 facade
   必须在具名 `EngineLifecycleResponse` 返回自己的 scheme/options；同名 scheme 的 options 不一致时
   ArkTS 必须在调用 `initializeWebEngine()` 前确定性中止。
3. 业务在 `WebviewClient::create` 前按 tag 调用 `custom_protocol`、注册 JS proxy 和 callback；Rust
   只保存业务 ID/scheme/closure 声明，不能保存 ArkTS controller。业务 ID 只需在当前 facade
   内唯一（使用 `ohos.webview-sync` 的存活索引时，同一 Ability session 内的 ID 还需跨 module
   唯一，见该插件 README）；ArkTS host 必须为每次 controller 创建生成包含 session 与进程
   计数器的唯一 native tag，并通过具名 `ControllerEvent { id, nativeTag }` 让 Rust 用 native
   tag 安装 ArkWeb protocol/proxy。平台回调继续向业务暴露原 ID，禁止把 native tag 泄漏成公共
   controller ID。
4. controller attach 后先通过 scoped direct event 安装 protocol、proxy 与 delegate，再开始首次
   `loadUrl`。若 handler 在 controller 存在后增量注册，应立即绑定；JS proxy 如需重新生效则刷新页面。

主动执行页面脚本使用异步具名 action `ohos.webview.ScriptRequest` →
`ohos.webview.ScriptResponse`，对应 `handle.evaluate_script(...)`。它必须等待 controller attach，
不能用定时器假设 create 返回后 controller 已可执行脚本。

## 8. Helper 迁移、对外 API 与应用装配

旧 helper 不是兼容层，也不是 framework 的长期扩展点。每项有平台语义的 helper 必须迁移为独立插件，
并把原有行为作为插件 facade 的验收基线：

| 原能力 | 目标插件 | 调用限制与保留语义 |
| --- | --- | --- |
| `requestPermission` | `plugin-permission` / `ohos.permission` | async + `ability`；结果顺序与失败码保持不变 |
| `exit` | `plugin-app-control` / `ohos.app-control` | sync + 当前主线程 `Env` |
| `getWindowAvoidArea` | `plugin-window` / `ohos.window` | async + `ui-context`；查询当前 component 所在窗口并返回完整避让区 |
| 多窗口控制与显式销毁 | `plugin-window` / `ohos.window` | async + `ui-context`；单一窗口 ID 模型：`0` 路由当前组件窗口，`>0` 路由 `WindowManager` 托管窗口（窗口创建统一经 `openharmony_ability::window::create_os_window`） |
| `createWebview`、嵌入式 WebView、custom protocol、导航/下载/标题回调 | `plugin-webview` / `ohos.webview` | 出站 async + `ui-context`；入站为 scoped 主线程具名 N-API；scheme 在 engine 初始化前声明 |
| `Loadable` | `runtime/NativeModuleLoader` | framework 内部 runtime，不是能力 bridge |
| `openURL` | `plugin-url` / `ohos.url` | async + `ability`；`context.openLink` |
| `showFileDialog`（open/save/folder） | `plugin-files` / `ohos.files` | async + `ability`；结构化 `DialogOptions` 传参，filter 字符串语法仅在 ArkTS 插件内部转换 |
| `random`、`objectAssign` 等纯工具函数 | 使用点或插件内部 | 不再作为 framework helper 暴露 |

迁移时应删除 core 中针对该能力的 helper、类型、factory import、宏参数和页面专用字段；禁止保留
“旧 helper 调新插件”的双入口，也禁止以 JSON/弱类型 wrapper 伪造兼容。

Rust crate 应提供业务语义清晰的扩展 trait 或 client，而非要求业务拼接 plugin ID、action 或
`BridgeTypedValue`。例如 `PermissionExt::request_permission`、`WebviewExt::webview`。

Rust facade 必须在 `#[ability]` 初始化器中、UI render 前注册。该注册用于接收 lifecycle 与 ArkTS
直达事件；它与 ArkTS factory 的应用装配缺一不可：

```rust
#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(LoginBridgePlugin)
        .expect("login Rust facade must be registered exactly once");
}
```

native module 可能跨越同一 UIAbility 的多次重建继续存活，因此 `#[ability]` 初始化器对同一 module
的 `OpenHarmonyApp` 只执行一次；每次 Ability 重建仍会刷新 `AbilityInitContext` 并创建新的
lifecycle handle。初始化器应只做插件、protocol 和 run loop 等进程级配置，session 资源必须通过
lifecycle 创建与释放，不能依赖重复执行初始化器。

同一个 module 不得同时服务多个 Ability，也不得同时绑定两个 `DefaultXComponent`。多个 Ability 或
同一 Ability 内的多个组件都要使用不同 module 名称/动态库；`NativeAbility.moduleName` 数组负责预加载
本 Ability 的所有 module，每个组件再通过自己的 `moduleName` 选择对应 Host。

ArkTS HAR 导出 plugin class，应用只提供可用 factory；不按 module 配置插件：

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { AppControlPlugin } from "@ohos-rs/ability-plugin-app-control";
import { LoginPlugin } from "@ohos-rs/ability-plugin-login";
import { PermissionPlugin } from "@ohos-rs/ability-plugin-permission";
import { WebviewPlugin } from "@ohos-rs/ability-plugin-webview";
import { WindowPlugin } from "@ohos-rs/ability-plugin-window";

export default class EntryAbility extends NativeAbility {
  bridgePlugins = [
    new LazyPlugin(() => new PermissionPlugin()),
    new LazyPlugin(() => new AppControlPlugin()),
    new LazyPlugin(() => new WindowPlugin()),
    new LazyPlugin(() => new WebviewPlugin()),
    new LazyPlugin(() => new LoginPlugin()),
  ];
}
```

`LazyPlugin` 只接收创建函数。Rust module 在初始化后导出实际注册的结构声明，`BridgeHost` 按 ID
自动匹配 factory，并在任何 hook 执行前校验 execution/requires。缺少 factory、重复 ID、模式不匹配、
context 不匹配和 typeName 不匹配都必须在边界确定性报错，不得悄悄回退到 helper 或 JSON 兼容路径。

框架可能为同一进程中的多个 Host/session 创建多个 ArkTS plugin instance。禁止返回同一个实例：
`attachContext`、hook cancellation 和 controller 映射都是实例状态，`PluginBase.attachContext` 会拒绝
复用。插件不读取 module 名，也不要求业务按 module 配置；它必须自行保证多实例、重复调用和独立
dispose 正确。Rust 状态由注册到具体 `OpenHarmonyApp` 的 plugin instance 持有；例如
ResourceManager 通过 `registered_plugin::<ResourceBridgePlugin>()` 读取，而不是使用跨 Host 全局变量。
只有平台本身明确进程级的资源才使用进程级 coordinator。即使 `requires = []`，插件仍在 Ability ready
后安装并属于当前 Host/session；空 requirements 只表示不访问额外平台 context。

## 9. 实现、Demo 与验收

每个新插件必须提供一个可运行 demo。demo 不是只验证 HAR 能安装，而是要走完 Rust → bridge → ArkTS
→ platform → Rust 的真实路径。至少覆盖下列与插件相关的分支：

| 场景 | 必须验证的结果 |
| --- | --- |
| 异步 action | Rust worker 可以发起调用；ArkTS Promise 完成后 Rust 收到具名 response，不存在 JSON encode/decode |
| 主线程同步 action（如有） | 在 `#[napi]` callback 的 `Env` 内成功；`call_sync` 不能从 worker 直接调用（无 `Env`）；没有 Promise 或阻塞等待 |
| 子线程同步 action（TSFN，如有） | 从 Rust worker 调用 `call_sync_from_worker` 成功拿到具名 response；从 N-API 主线程调用被立即拒绝（防死锁） |
| context 延迟 | async 调用会等待当前 Host 组件的 context/根节点就绪；sync 调用在未就绪时立即失败 |
| 生命周期销毁 | timeout、Ability/session destroy 会取消调用；UI/WindowStage detach 会触发生命周期 cleanup，临时节点、delegate、waiter 和映射被释放或失效 |
| 原生节点（如有） | 插件能 `appendChild` 到 session 根或经 `ohos.node` 句柄组合子树；业务 underlay/foreground 由页面 `Stack` 声明顺序决定，行为不变 |
| 平台回调（如有） | 在当前回调栈完成 Rust 决策，并覆盖明确的 fail-open/fail-closed 语义 |
| WebView（如有） | custom scheme、首次导航前安装、透明背景、导航、下载、标题和 JS script/proxy 均覆盖 |
| 多组件/多窗口 | 一个 Ability 以两个不同 native module 挂两个 `DefaultXComponent`；同 module 第二次并发 attach 被拒绝，两个 module 的销毁互不影响 |
| 多 WebView | 同一 module/component 内不同 WebView ID 可同时存在、独立控制和清理；同 ID recreate 语义明确 |

建议在 demo 中同时保留三个最小参考能力：异步登录、主线程同步调用、以及 `String`、`Vec<u8>`、
`#[napi(object)]` 三种具名 N-API 值的 raw transport。这样新插件可以直接验证类型边界而非依赖 JSON。

新增或迁移插件必须完成以下项目后才可合入：

- [ ] 建立 `crates/plugin-<name>` 与 `plugins/<name>` 成对包，并完成 workspace/HAR/应用装配登记。
- [ ] Rust `BridgePlugin` 与 ArkTS plugin 的 ID、Mode、requires 完全一致；不兼容契约使用新的
  action/typeName。
- [ ] 每个 request/response 都是具名 N-API 类型；ArkTS 输入校验 `typeName` 和字段，输出填写
  正确的 `typeName`；不存在 JSON 桥接代码。
- [ ] 同步 facade 支持主线程 `Env` 调用与（如提供）worker `call_sync_from_worker` 两条路径，两条
  路径都不保存任何 N-API/ArkTS 对象；异步 facade 和 callback 不保存任何 N-API/ArkTS 对象。
- [ ] 需要生命周期或 context 的插件声明 requirements，覆盖 delayed activation、destroy、dispose
  和调用取消；没有 timer 轮询。
- [ ] 需要 UI 的插件通过 `context.appendChild(key, node, cleanup)` / `removeChild(key)` 挂载
  session 根节点，或经 `ohos.node` 句柄组合子树；覆盖 session 销毁级联卸载和中途取消 cleanup；
  未改坏默认 XComponent 的既有行为。
- [ ] 平台回调通过 `invokeNativeSync` + `on_main_thread_event`，明确同步时限和失败策略。
- [ ] WebView（如涉及）覆盖 engine 初始化、custom protocol、首次导航、delegate 安装、透明背景和
  所有已支持回调。
- [ ] Rust 单测至少覆盖 typeName、参数校验、业务结果校验和 mode/context 声明；ArkTS/demo 覆盖 async、
  sync-main-thread、生命周期延迟和销毁取消路径。
- [ ] 运行仓库规定的 Rust、ArkTS 格式化、编译与测试检查；评审中检索 JSON 桥接关键词，确认没有新增。

至少执行以下检查（以仓库实际脚本和目标包名替换尖括号内容）：

```bash
cargo check --workspace
cargo clippy --workspace --all-targets -- -D warnings
pnpm run prek --all-files
rg -n "BridgeJson|call_json|bridgeJson|requireBridgeJson|JSON\\.stringify|JSON\\.parse" \
  crates/plugin-<name> plugins/<name> native_ability
```

ArkTS/HAP 编译和真机验证也属于合入条件；仅 Rust 检查通过不能证明 N-API typeName、主线程 scope
或 ArkUI 生命周期正确。

## 10. 推荐评审问题

1. core 是否仍然不知道该插件的具体能力、平台类型和业务语义？
2. Rust 与 ArkTS 是否对 ID、模式、context、action 和 typeName 使用同一份契约？
3. 是否能证明同步路径不会 `await`，异步路径不会保存 Env/ArkTS 对象？
4. 插件依赖的生命周期、根节点就绪、取消和 dispose 是否都有明确的事件驱动路径？
5. 若插件为 WebView 或其他原生节点，业务是否仍拥有布局层级（页面 `Stack` 声明顺序）？
6. request/response 与反向平台回调是否完全没有 JSON transport？
