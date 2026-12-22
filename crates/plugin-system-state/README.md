# openharmony-ability-plugin-system-state

English | [简体中文](README.zh-CN.md)

Query thermal state, the bundle code directory, displays and available areas, and receive system changes.

## Contract

| Field | Value |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-system-state` |
| ArkTS HAR | `@ohos-rs/ability-plugin-system-state` |
| Plugin ID | `ohos.system-state` |
| Execution | `AsyncBridge` / `invokeAsync` |
| Required contexts | `["ability"]` |

## Integration

Add the dependency to an existing `openharmony-ability` application and register the Rust facade in its `#[ability]` initializer:

```toml
[dependencies]
openharmony-ability-plugin-system-state = "1.0.0-beta.3"
```

```rust
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_system_state::SystemStateBridgePlugin;

#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(SystemStateBridgePlugin::new())
        .expect("register the plugin once");
}
```

Install the matching HAR and merge the factory into the existing `NativeAbility.bridgePlugins`, retaining the application's native-module and page configuration:

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { SystemStatePlugin } from "@ohos-rs/ability-plugin-system-state";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new SystemStatePlugin())];
}
```

See the HAR dependencies and platform implementation in [ArkTS README](../../plugins/system-state/README.md).

## Rust usage

Call asynchronous functions from the application's Rust executor/worker. Do not `block_on` a bridge future on the N-API main thread.

```rust
use napi_ohos::Result;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_system_state::{DisplaySnapshot, SystemStateClient};

async fn displays(app: &OpenHarmonyApp) -> Result<Vec<DisplaySnapshot>> {
    SystemStateClient::new(app)?.displays().await
}
```

| Rust API | action | Behavior |
| --- | --- | --- |
| `thermal_level` | `get-thermal-level` | Query the platform thermal level. |
| `bundle_code_dir` | `get-bundle-code-dir` | Query the bundle code directory. |
| `available_area` | `get-available-area` | Query the default display's available area. |
| `network_status` | `get-network-status` | Query network status. Declare `ohos.permission.GET_NETWORK_INFO` in the application module’s `module.json5` under `requestPermissions`. |
| `displays` | `get-displays` | Query display size, density and available-area snapshots. |
| `battery_status` | `get-battery-status` | Query battery percent, charging state and charger type from `batteryInfo`; no extra permission is required. |

## Behavior and lifecycle

- Construct the client with `app.system_state()?` (`SystemStateExt`) or `SystemStateClient::new(app)?`.
- Thermal values follow platform `ThermalLevel` (0–7). Display sizes/areas retain platform numeric values; density is provided separately as `density_pixels`. `SetNowPlayingRequest.artwork` carries raw image bytes (`Option<Uint8Array>`).
- `battery_status` returns `battery_percent` in 0–100, raw `charging_state`
  (0 unknown, 1 charging, 2 not charging, 3 full), and raw `plugged_type`
  (0 none, 1 AC, 2 USB, 3 wireless). Devices without a battery return an error.
- Subscribe to system state and media command events via `SystemStateClient::set_event_sender` / `set_media_command_sender` (instance-scoped to `SystemStateBridgePlugin`, cleared on `AbilityDestroyed`). Event `kind` is one of `thermal`, `sleep`, `wake`, `lock-screen`, `unlock-screen`, `locale`, `power-source`, `network`, `available-area`, `displays`, or `suspend-delay-expired`.
- ArkTS subscribes to thermal, display and screen/sleep events during installation and releases listeners on disposal. Some subscription failures are logged; not every event source is guaranteed.

Clients bind to the bridge session active at construction; obtain a new client after that session closes. See the [Rust source](src/lib.rs) and [plugin development standard](../../docs/plugin-development-standard.md) for complete contracts.

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).

## Idle sleep prevention

`prevent-sleep` accepts `ohos.system-state.PreventSleepRequest { reason }` and returns `PreventSleepResponse { id }`; `release-sleep` accepts `ReleaseSleepRequest { id }` and returns `ReleaseSleepResponse { accepted }`. Each ID owns a separate API 23+ `BACKGROUND_USER_IDLE` running lock. It does not keep the display on. Applications must declare `ohos.permission.RUNNING_LOCK`; unsupported device profiles and denied permissions return errors. Reasons must contain 1–256 non-control characters.

The plugin requires its forced-sleep subscription before acquiring a lock and releases all locks on forced sleep or disposal. Release is idempotent, including after forced sleep. A cancelled acquisition never holds a lock after its asynchronous creation finishes. These source contracts require runtime verification on the selected device profile.
