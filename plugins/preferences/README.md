# @ohos-rs/ability-plugin-preferences

English | [简体中文](README.zh-CN.md)

Persist string, bool, and number values in HarmonyOS application preferences.

This is the ArkTS implementation paired with
[`openharmony-ability-plugin-preferences`](../../crates/plugin-preferences/README.md).

## Install

```bash
ohpm install @ohos-rs/ability-plugin-preferences
```

## Assembly

Add matching versions to the application's `oh-package.json5`. Internal repository dependencies
continue to use `workspace:*`:

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.12",
    "@ohos-rs/ability-plugin-preferences": "1.0.0-beta.12"
  }
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { PreferencesPlugin } from "@ohos-rs/ability-plugin-preferences";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new PreferencesPlugin())];
}
```

Merge the factory into the existing Ability and retain native-module/page configuration. Create a
fresh instance for each session; do not reuse it across hosts. Register `PreferencesBridgePlugin`
in the Rust `#[ability]` initializer; see the
[Rust facade README](../../crates/plugin-preferences/README.md).

## Plugin contract

| Field | Value |
| --- | --- |
| `id` | `ohos.preferences` |
| `execution` | `async` |
| `requires` | `["ability"]` |
| `actions` | `get`, `put`, `flush`, `delete` |

| Rust API | action | Behavior |
| --- | --- | --- |
| `get`, `get_string`, `get_bool`, `get_number` | `get` | Read a value; return the supplied default when missing or of another type. |
| `put`, `put_string`, `put_bool`, `put_number` | `put` | Stage a string, bool, or finite number. |
| `flush` | `flush` | Persist staged changes for the named preferences file. |
| `delete` | `delete` | Stage a key deletion. |

Call through the Rust facade. The host dispatches named N-API requests/responses; platform
objects remain in ArkTS.

## Runtime constraints

- Only `string`, `bool`, and `number` values are supported. A value is represented by a `kind` plus
  matching optional field; invalid combinations are rejected.
- File names must be 1–255 UTF-8 bytes and must not contain `/`; keys must be 1–1024 UTF-8
  bytes; string values are limited to 16 MB. The platform `get`, `put`, and `delete` operations
  work on an in-memory Preferences object; call `flush` to save it to the preferences file.
- The baseline is the ArkTS Preferences API on API 12+ with its default XML storage mode. It
  does not select GSKV (API 18+) or use the native C API, and it does not support concurrent
  writers.
- No extra permission is required. The plugin uses
  `preferences.getPreferences(context.abilityContext, name)` for each call and retains no
  Preferences, context, or Env object after the call.
- Platform errors are surfaced with their numeric code and message. `get` returns the provided
  default when the key is missing or its stored value has another type.

See the [plugin source](src/main/ets/PreferencesPlugin.ets) and the
[plugin development standard](../../docs/plugin-development-standard.md).

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
