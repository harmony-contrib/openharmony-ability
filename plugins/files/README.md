# @ohos-rs/ability-plugin-files

English | [简体中文](README.zh-CN.md)

This file-dialog HAR pairs with `openharmony-ability-plugin-files`. It is a pure OpenHarmony
package (zero `@hms.*` imports) that implements `file-dialog`, `open-file`, and `reveal-in-dir`
out of the box, plus UTD/PNG decoding and LRU caching. `trash-item` and `get-file-icon` delegate
to a `FilesPlatformProvider` injected through the `FilesPlugin` constructor (defaulting to
`UnsupportedFilesPlatformProvider`). On HarmonyOS, install `@ohos-rs/ability-plugin-files-hms`
and inject `HmsFilesProvider`.

## Install

```bash
ohpm install @ohos-rs/ability-plugin-files
```

## Assembly

Add the HAR to the application's `oh-package.json5`:

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.3",
    "@ohos-rs/ability-plugin-files": "1.0.0-beta.3"
  }
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { FilesPlugin } from "@ohos-rs/ability-plugin-files";

// Pure OpenHarmony (file-dialog / open-file / reveal-in-dir work; trash-item & get-file-icon throw Unsupported):
export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new FilesPlugin())];
}
```

On HarmonyOS targets that need system trash (`trash-item`) or HMS file icons (`get-file-icon`),
also install `@ohos-rs/ability-plugin-files-hms` and inject `HmsFilesProvider` (or pass any custom
`FilesPlatformProvider` implementation):

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { FilesPlugin } from "@ohos-rs/ability-plugin-files";
import { HmsFilesProvider } from "@ohos-rs/ability-plugin-files-hms";

export default class EntryAbility extends NativeAbility {
  public bridgePlugins = [new LazyPlugin(() => new FilesPlugin(new HmsFilesProvider()))];
}
```

Register `FilesBridgePlugin` in Rust and call `FilesExt::show_file_dialog`. See the [Rust facade README](../../crates/plugin-files/README.md).

For applications that write through a temporary file and atomically replace the chosen
path, construct `new FilesPlugin(false)`, `new FilesPlugin(false, provider)`, or
`new FilesPlugin({ autoCreateEmptyFile: false, provider })`. On API 23+ devices with
`SystemCapability.FileManagement.UserFileService.FolderSelection`, the save picker
then leaves creation to the caller. The default constructor retains the system's
empty-file creation behavior. Older or unsupported devices retain the platform default.
This is host configuration; the named N-API request/response contract is unchanged.

## Plugin contract

| Field | Value |
| --- | --- |
| `id` | `ohos.files` |
| `execution` | `async` |
| `requires` | `["ability"]` |
| Actions | `file-dialog`, `trash-item`, `get-file-icon`, `open-file`, `reveal-in-dir` |
| request → response | `DialogOptions` → `DialogResponse`; `TrashItemRequest` → `TrashItemResponse`; `FileIconRequest` → `FileIconBytesResponse { png: Uint8Array }`; `OpenFileRequest` / `RevealInDirRequest` → `ohos.files.Acknowledgement` |

`DialogOptions` includes `dialogType` (open/save/folder/mixed), `allowMany`, `defaultLocation` and `filters` (name/pattern pairs). `DialogResponse` returns `{ files: string[] }`, empty on cancellation. `trash-item` and `get-file-icon` delegate to the configured `FilesPlatformProvider` (`UnsupportedFilesPlatformProvider` by default; inject `HmsFilesProvider` from `@ohos-rs/ability-plugin-files-hms` on HarmonyOS or a custom provider returning `Resource | string | Uint8Array` icons). `get-file-icon` returns a raw binary `Uint8Array` PNG (zero Base64, with a bounded 64-entry LRU cache; querying HMS system file icons on some devices may require `ohos.permission.GET_FILE_ICON`). `open-file` opens a local file with the system viewer, and `reveal-in-dir` opens the enclosing folder in the system file manager through an implicit `ohos.want.action.viewData` Want targeting `uri: "filemanager://openDirectory"` with `parameters.fileUri` and `external_storage_uuid: "LOCAL"` (no vendor package pinned; systems without a matching handler report an unsupported error).

## Behavior

- `dialogType` must identify a supported open/save/folder mode. Invalid type names or fields throw.
- The system `DocumentViewPicker.select(FOLDER)` determines folder support, without filtering device names. Capable tablets/2-in-1 devices can select folders. Errors retain device type, API version and platform error code.
- After the picker closes, ArkTS checks `context.isActive()`; a destroyed Ability rejects the Promise.
- Requests/responses are named N-API objects, without JSON transport.

See the [plugin development standard](../../docs/plugin-development-standard.md) for threading,
lifecycle and contract acceptance rules.

## License

Choose either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
