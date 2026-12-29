# @ohos-rs/ability-plugin-statusbar-hms

English | [简体中文](README.zh-CN.md)

HarmonyOS HMS companion provider for [`@ohos-rs/ability-plugin-statusbar`](../statusbar/README.md).
It exports `HmsStatusbarProvider`, which implements `StatusbarPlatformProvider` using
`@kit.DeskTopExtensionKit` (`statusBarManager`).

Pure OpenHarmony applications do not need this package and can compile against
`@ohos-rs/ability-plugin-statusbar` with zero `@hms.*` imports (including `execute-predefined`
support or custom `StatusbarPlatformProvider` implementations). Install this HAR on
`"runtimeOS": "HarmonyOS"` builds that use the desktop status-bar tray.

## Install

```bash
ohpm install @ohos-rs/ability-plugin-statusbar-hms
```

## Usage

Inject `HmsStatusbarProvider` into `StatusbarPlugin` in your `NativeAbility`:

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { StatusbarPlugin } from "@ohos-rs/ability-plugin-statusbar";
import { HmsStatusbarProvider } from "@ohos-rs/ability-plugin-statusbar-hms";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new StatusbarPlugin(new HmsStatusbarProvider()))];
}
```

## Requirements

- Target `runtimeOS: "HarmonyOS"` with HMS SDK (`@kit.DeskTopExtensionKit`).
- Runtime device with `SystemCapability.PCService.StatusBarManager` and API 14+ for `add-items`
  and `remove` (API 26+ queries `isStatusBarCapabilitySupported` before allocating icons).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
