# @ohos-rs/ability-plugin-webview

[English](README.md) | 简体中文

这是 `openharmony-ability-plugin-webview` 的 ArkTS HAR。它创建 ArkWeb `Web` / `WebviewController`、
把 WebView 的 `FrameNode` 挂进当前 native module 对应组件的根树（或 `ohos.node` 容器），并把所有
controller 操作和 ArkWeb callback 转换为具名 N-API bridge 调用。

业务不直接保存 controller，也不应把 WebView 接口重新写回 `DefaultXComponent`。Rust facade 使用
controller ID 操作 WebView；布局由业务页面 `Stack` 声明顺序决定。

## Install

```bash
ohpm install @ohos-rs/ability-plugin-webview
```

## 装配

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.3",
    "@ohos-rs/ability-plugin-webview": "1.0.0-beta.3",
  },
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { WebviewPlugin, WebviewSyncPlugin } from "@ohos-rs/ability-plugin-webview";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [
    new LazyPlugin(() => new WebviewPlugin()),
    new LazyPlugin(() => new WebviewSyncPlugin()),
  ];
}
```

Rust 侧必须在 `#[ability]` 初始化器注册 `WebviewBridgePlugin`；自定义 scheme 也必须在该阶段通过
`WebviewProtocol::register` 声明。完整 Rust 用法见
[Rust facade README](../../crates/plugin-webview/README.zh-CN.md)。

只要 Rust 侧注册了主线程同步 facade（`WebviewSyncBridgePlugin`），就必须在 `WebviewPlugin`
旁边列出 `WebviewSyncPlugin`：
`BridgeHost` 会拒绝没有对应 ArkTS factory 的 Rust 插件（Ability 构建失败）。Cookie 读取不需要桥接
插件：Cookie 的读取、写入与清理都由 Rust facade 直接使用 `ohos-web-binding` 封装的原生 ArkWeb
`CookieManager` 完成；进程默认存储没有自己的 WebView 可触达引擎初始化，因此其 Cookie 调用会先
要求宿主执行 `ensure-web-engine`，由宿主跑完 `before-engine-init` 流程（自定义 scheme 必须在任何
Cookie 调用前声明）。只有 API 23+ 的 `default-cookies` 列表，以及 `cookiesDetails` 与 `get-url`
保留在 ArkTS。

## Plugin 与 action

| 项目             | 值                                                                                                                                                                                   |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `id`             | `ohos.webview`                                                                                                                                                                       |
| `execution`      | `async`                                                                                                                                                                              |
| `requires`       | `["ui-context"]`                                                                                                                                                                     |
| 挂载             | 当前 module/component 根树（默认全屏）；可选 `parentHandle`（`ohos.node` 容器）                                                                                                    |
| 创建             | `create`：`CreateRequest { id, parentHandle? }` → `CreateResponse { id }`                                                                                                            |
| 控制器操作       | `set-visible`、`set-background-color`、`remove`、`load-url`、`load-html`、`set-zoom`、`reload`、`focus`、`get-url`、`cookies-details`、`clear-all-browsing-data`、`evaluate-script` |

所有 action 都校验 `BridgeTypedValue.typeName`，并只返回对应的具名 response。创建会等待
controller attach、delegate/protocol/proxy 安装和首次 load 启动；它不是“提交一个未来渲染任务”后
立刻成功。

## 主线程同步配套插件

本 HAR 还导出一个 `sync-main-thread` 插件，供运行在 N-API 主线程上的调用方使用——此时异步往返
需要同一线程泵消息，会死锁。它也是 WebView 域的通用同步入口：目前只承载 `get-url` 一个 action，
后续同步读取也应加在这里，而不是新建插件：

| 插件 ID             | action    | 契约                                                                               |
| ------------------- | --------- | ---------------------------------------------------------------------------------- |
| `ohos.webview-sync`  | `get-url` | `ohos.webview-sync.UrlGetRequest { id }` → `ohos.webview-sync.UrlGetResponse { url }` |

`WebviewSyncPlugin` 从 `WebviewPlugin` 按宿主模块根 `FrameNode`（`context.getRootFrameNode()`）维护的
`WeakMap` 存活 controller 索引解析 controller：表内直接以 WebView `id` 为键，attach 成功后登记，
attach 失败、remove、所属 surface 的 `onClosing` 及销毁时移除。由于每个 native module 各自持有独立的
组件根 `FrameNode`，同一 Ability session 内的兄弟 module 不会在 WebView ID 上发生冲突，WebView ID
只需在同一 module/component 内唯一。同一根下以相同 ID 登记第二个存活 controller 时会覆盖前一个，
`get-url` 此后解析到较新的 controller。

## 挂载与混合布局

WebView 的 `FrameNode` 默认以 host 内部唯一 key 挂进当前 module 的组件根树，
全屏显示。Rust 需要组合时，先用内置 `ohos.node` 插件创建容器，把容器句柄作为 `parentHandle` 传入
create request，WebView 节点就会挂到该容器下；容器最终由 Rust `mount-into-root` 整体挂载。

业务层级 = 页面 `Stack` 声明顺序，业务内容放在 `DefaultXComponent` 前后即可得到下/上层级：

```ts
Stack() {
  this.BusinessUnderlay()                        // Below the plugin tree
  DefaultXComponent({ moduleName: "demo_native" })
  this.BusinessForeground()                      // Above the plugin tree
}
```

一个 `DefaultXComponent` 必须使用一个独立 native module；跨窗口组件不能共享 module，也不使用
`windowKey`/`surfaceKey`。同一 module/component 可按不同 ID 同时持有多个 WebView。WebView ID 是
不透明、facade-local 的业务标识，不会直接拼接成节点 key 或进程级 ArkWeb tag；HAR 会用
session + 进程计数器生成内部唯一 native tag，因此旧 controller 移除后可以复用同一业务 ID；
但同一 module/component 内仍须遵守上述唯一性要求。

节点挂载没有计时等待：module 根在 `ui-context-ready` 前已存在，`onInstall` 后即可挂载。
Ability/session dispose 时，HAR 必须卸载自己创建的节点与 controller 状态（`remove` 走
`context.removeChild` 或从父容器摘除），不能影响业务节点或其他插件。

## ArkWeb callback、custom protocol 与 JS

- Rust 在 `create` 前声明 callback 订阅；HAR 依据订阅快照安装 ArkWeb delegate。导航请求、下载开始、
  下载结束、标题变化、engine/controller lifecycle 全部通过
  `context.invokeNativeSync` 回到 Rust `on_main_thread_event`。
- 导航未订阅或 callback 出错时 fail-open（不拦截）；下载开始未订阅或出错时 fail-closed（取消下载）。
  下载结束、标题等通知型 callback 只记录失败。所有 controller 平台事件同时携带内部 native tag；
  Rust 会先校验当前 ID 对应的 controller generation，旧实例的延迟导航回调 fail-open、下载开始
  fail-closed，通知型回调直接丢弃。
- custom scheme 必须在进程级 engine 初始化前注册；第一个 WebView create 会在初始化前后向所有已
  激活、装配本插件的 Rust facade 广播具名 engine 事件，先 seal、聚合校验并 flush 各自的 Rust
  scheme 状态。Ability 重建时可幂等重复相同 scheme + options；engine 启动后新增 scheme 会确定性
  失败；后加载 facade 只能复用已注册且 options 完全相同的 scheme；不同 facade 对同名 scheme
  声明不同 options 时也会在 engine 初始化前失败。
  controller attach 后先安装 tag 对应的 protocol、JS proxy 与 delegate，再进行首次导航。
- URL custom protocol 与 `window.<object>.<method>()` JavaScript proxy 是不同机制；前者处理资源请求，
  后者处理页面到 Rust 的方法调用。
- `.transparent(true)` 的创建语义由 `CreateRequest` 保留：没有显式 background color 时使用透明背景。
- 内置处理 JavaScript 模态对话框（`window.alert`、`window.confirm`、`window.prompt` 与 `beforeunload`），
  在常规 WebView 与 `NewWindowDialog` 弹窗中均以系统本地化弹窗呈现（`autoCancel: false`）、提取简洁的
  origin 标题，并由 `WebviewPendingHandlers` 在导航或销毁时自动取消，避免渲染进程死锁。
- 内置处理 `<input type="file">`（`onShowFileSelector`），基于宿主窗口自己的 `UIAbilityContext` 与窗口实例拉起
  `DocumentViewPicker`，支持单选、多选与目录选择（`webkitdirectory`，校验 `FolderSelection` SysCap），并将
  `accept` 扩展名映射为 `fileSuffixFilters`；带 `capture` 的实时采集输入仍交回 ArkWeb 默认处理。

完整的反向 typeName、线程、生命周期、节点清理与验收条件见
[插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。

## Toolkit contract additions

嵌入式视图通过 `set-viewport` 指定窗口坐标中的 frame、局部 clip 和最多 256 个局部输入区域；空区域禁用命中。旧 `set-bounds` 的容器布局语义保持兼容。`cookies-details`（API 23+）保留 Cookie 属性；Cookie 读写与清理走原生 ArkWeb `CookieManager`。全量清理针对普通存储并包含 Cookie。
