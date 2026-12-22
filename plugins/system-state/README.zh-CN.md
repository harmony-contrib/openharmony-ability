# @ohos-rs/ability-plugin-system-state

[English](README.md) | 简体中文

查询热状态、应用代码目录、显示器及可用区域，并接收系统状态变化。

这是 [`openharmony-ability-plugin-system-state`](../../crates/plugin-system-state/README.zh-CN.md) 的 ArkTS 平台实现。

## Install

```bash
ohpm install @ohos-rs/ability-plugin-system-state
```

## 装配

在应用 `oh-package.json5` 中添加同版本依赖；仓库内部依赖继续使用 `workspace:*`：

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.3",
    "@ohos-rs/ability-plugin-system-state": "1.0.0-beta.3"
  }
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { SystemStatePlugin } from "@ohos-rs/ability-plugin-system-state";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new SystemStatePlugin())];
}
```

将 factory 合入已有 Ability，保留 native module 与页面配置。每个 session 创建新实例，不跨 Host 复用。Rust 侧还需在 `#[ability]` 中注册 `SystemStateBridgePlugin`，完整示例见 [Rust facade README](../../crates/plugin-system-state/README.zh-CN.md)。

## Plugin 契约

| 字段 | 值 |
| --- | --- |
| `id` | `ohos.system-state` |
| `execution` | `async` |
| `requires` | `["ability"]` |

| Rust API | action | 行为 |
| --- | --- | --- |
| `thermal_level` | `get-thermal-level` | 查询平台热状态等级。 |
| `bundle_code_dir` | `get-bundle-code-dir` | 查询应用代码目录。 |
| `available_area` | `get-available-area` | 查询默认显示器可用区域。 |
| `network_status` | `get-network-status` | 查询网络状态。请在应用模块 `module.json5` 的 `requestPermissions` 中声明 `ohos.permission.GET_NETWORK_INFO`。 |
| `displays` | `get-displays` | 查询显示器尺寸、密度、可用区域等快照。 |
| `battery_status` | `get-battery-status` | 从 `batteryInfo` 查询电池电量、充电状态和充电器类型；无需额外权限。 |

业务通过 Rust facade 调用，Host 分发具名 N-API 请求和响应；平台对象留在 ArkTS。

## 运行限制

- 通过 `app.system_state()?`（`SystemStateExt`）或 `SystemStateClient::new(app)?` 创建 client。
- 热状态等级对应平台 `ThermalLevel`（0–7）。显示器尺寸和区域保留平台数值，密度由 `density_pixels` 单独提供。`SetNowPlayingRequest.artwork` 直接传输原始图片字节（`Option<Uint8Array>`）。
- `battery_status` 返回 0–100 的 `battery_percent`、原始 `charging_state`
  （0 未知、1 充电中、2 未充电、3 已充满）以及原始 `plugged_type`
  （0 无、1 AC、2 USB、3 无线）。设备无电池时返回错误。
- 通过 `SystemStateClient::set_event_sender` / `set_media_command_sender` 注册实例级回调 sender（归属 `SystemStateBridgePlugin` 实例并在 `AbilityDestroyed` 时清空）。事件 `kind` 为 `thermal`、`sleep`、`wake`、`lock-screen`、`unlock-screen`、`locale`、`power-source`、`network`、`available-area`、`displays` 或 `suspend-delay-expired`。
- ArkTS 在插件安装时订阅热状态、显示器和屏幕/睡眠事件，销毁时释放监听。部分订阅失败会记录日志，不能假定每类事件都可用。

当前实现见 [插件源码](src/main/ets/SystemStatePlugin.ets)，完整规范见 [插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。

## 阻止空闲系统休眠

`prevent-sleep` 使用具名 `ohos.system-state.PreventSleepRequest { reason }` / `PreventSleepResponse { id }`，`release-sleep` 使用 `ReleaseSleepRequest { id }` / `ReleaseSleepResponse { accepted }`。每个 ID 独立持有 API 23+ `BACKGROUND_USER_IDLE` 运行锁，不保持屏幕常亮。应用须声明 `ohos.permission.RUNNING_LOCK`；不支持的设备配置或权限拒绝返回真实错误。reason 为 1–256 个非控制字符。

获取锁前必须注册强制休眠订阅，强制休眠和插件销毁会释放全部锁；重复释放（包括强制休眠后）无害。异步创建结束后若调用已取消，不会继续持锁。新增契约仍需所选设备配置的运行验收。
