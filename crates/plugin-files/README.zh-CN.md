# openharmony-ability-plugin-files

[English](README.md) | 简体中文

`openharmony-ability-plugin-files` 提供文件选择对话框（open / save / folder）的 Rust facade。它与
ArkTS HAR `@ohos-rs/ability-plugin-files` 成对使用，是异步插件，可从 Rust worker 调用。

## 契约

| 项目 | 值 |
| --- | --- |
| Rust crate | `openharmony-ability-plugin-files` |
| ArkTS HAR | `@ohos-rs/ability-plugin-files`（HarmonyOS 上 `trash-item` / `get-file-icon` 可选配 `@ohos-rs/ability-plugin-files-hms`） |
| 插件 ID | `ohos.files` |
| 执行模式 | 异步：`AsyncBridge` / `invokeAsync` |
| 前置 context | `ability` |
| actions | `file-dialog`、`trash-item`、`get-file-icon`、`open-file`、`reveal-in-dir` |
| request → response | `DialogOptions` → `DialogResponse`；`TrashItemRequest` → `TrashItemResponse`；`FileIconRequest` → `FileIconBytesResponse { png: Uint8Array }`；`OpenFileRequest` / `RevealInDirRequest` → `ohos.files.Acknowledgement { accepted }` |

## 接入

Rust facade 和 ArkTS factory 都必须在应用启动期装配：

```rust
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;
use openharmony_ability_plugin_files::FilesBridgePlugin;

#[ability]
fn configure_ability(app: OpenHarmonyApp) {
    app.register_plugin(FilesBridgePlugin)
        .expect("files facade must be registered once");
}
```

```ts
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { FilesPlugin } from "@ohos-rs/ability-plugin-files";
// 需要回收站或 HMS 文件图标的 HarmonyOS 目标可额外安装 @ohos-rs/ability-plugin-files-hms：
import { HmsFilesProvider } from "@ohos-rs/ability-plugin-files-hms";

export default class EntryAbility extends NativeAbility {
  // 纯 OpenHarmony（file-dialog / open-file / reveal-in-dir）：new FilesPlugin()
  // HarmonyOS（启用 trash-item / get-file-icon）：new FilesPlugin(new HmsFilesProvider())
  public bridgePlugins = [new LazyPlugin(() => new FilesPlugin(new HmsFilesProvider()))];
}
```

同时在应用 `oh-package.json5` 添加 `@ohos-rs/ability-plugin-files`（HarmonyOS 上按需添加
`@ohos-rs/ability-plugin-files-hms`）。未注入 Provider 时，`file-dialog`、`open-file` 与
`reveal-in-dir` 在纯 OpenHarmony 上可直接工作，`trash-item` 与 `get-file-icon` 通过
`UnsupportedFilesPlatformProvider` 返回确定性 `Unsupported` 错误。详见
[ArkTS README](../../plugins/files/README.zh-CN.md)。

## Rust 使用方式

`FilesExt::show_file_dialog` 是异步 facade，可在 Rust worker 中调用。参数用 `FileDialogOptions`
builder 组装，filter 的 name/pattern 在 ArkTS 插件内部转换成系统语法：

```rust
use openharmony_ability_plugin_files::{
    dialog_type, FileDialogFilter, FileDialogOptions, FilesExt,
};

let options = FileDialogOptions::new(dialog_type::OPEN_FILE)
    .allow_many(true)
    .filters(vec![
        FileDialogFilter::new().name("Text").pattern("txt;md"),
        FileDialogFilter::new().name("Images").pattern("png;jpg"),
    ]);
let response = app.show_file_dialog(options).await?;
// response.files: Vec<String>, empty on cancellation
```

`dialog_type` 支持 `OPEN_FILE`、`SAVE_FILE` 与 `OPEN_FOLDER`；`SAVE_FILE` 可带 `default_location`
（如 `file://docs`）。folder 选择由系统 `DocumentViewPicker.select(FOLDER)` 判断是否支持，不按设备名称拦截；系统拒绝时错误信息包含错误码、设备类型和 API 版本。

## 线程与生命周期限制

- 异步 action：request/response 必须是 `Send + 'static` 的 Rust 所有权数据，经 TSFN 传输；不保存
  `Env`、`napi_value` 或 ArkTS 对象到 worker。
- 系统对话框关闭后才返回；Ability 销毁会导致调用以错误结束。
- 参数与结果都是具名 N-API object，不存在 JSON transport。

完整规范见 [插件开发规范](../../docs/plugin-development-standard.md)。

## License

可选择 [MIT](LICENSE-MIT) 或 [Apache-2.0](LICENSE-APACHE)。
