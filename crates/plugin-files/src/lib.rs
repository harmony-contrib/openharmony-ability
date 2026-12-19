//! File dialog and filesystem capability plugin facade (`ohos.files`).
//!
//! Provides system file pickers (`file-dialog`), trash (`trash-item`),
//! native binary file icons (`get-file-icon` returning raw PNG `Uint8Array`),
//! file open (`open-file`), and system file-manager reveal (`reveal-in-dir`).

use std::{fmt, future::Future, pin::Pin};

use napi_derive_ohos::napi;
use napi_ohos::bindgen_prelude::{FromNapiValue, ToNapiValue, Uint8Array, Unknown};
use napi_ohos::{Env, Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement,
    BridgeNapiType, BridgePlugin, BridgeRuntime, OpenHarmonyApp,
};

pub struct FilesBridgePlugin;

impl BridgePlugin for FilesBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.files";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::Ability];
}

/// Dialog kind. Constants mirror the picker document modes.
pub mod dialog_type {
    pub const OPEN_FILE: &str = "open-file";
    pub const SAVE_FILE: &str = "save-file";
    pub const OPEN_FOLDER: &str = "open-folder";
    pub const OPEN_MIXED: &str = "open-mixed";
}

/// One suffix filter group: a display name plus `;`-separated suffixes (e.g. `"md"`).
/// The pattern stays structured; the ArkTS plugin converts it to the picker grammar.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct FileDialogFilter {
    pub name: Option<String>,
    pub pattern: Option<String>,
}

impl_bridge_napi_type!(FileDialogFilter, "ohos.files.DialogFilter");

impl FileDialogFilter {
    pub fn new() -> Self {
        Self {
            name: None,
            pattern: None,
        }
    }

    pub fn name(mut self, name: impl Into<String>) -> Self {
        self.name = Some(name.into());
        self
    }

    pub fn pattern(mut self, pattern: impl Into<String>) -> Self {
        self.pattern = Some(pattern.into());
        self
    }
}

impl Default for FileDialogFilter {
    fn default() -> Self {
        Self::new()
    }
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct FileDialogOptions {
    /// One of [`dialog_type`] constants.
    pub dialog_type: String,
    pub allow_many: bool,
    pub default_location: Option<String>,
    /// Suggested file name for the save dialog.
    pub suggested_name: Option<String>,
    pub filters: Vec<FileDialogFilter>,
    /// Ability window ID that owns the dialog. Omit for the default Ability picker.
    pub parent_window_id: Option<i64>,
}

impl_bridge_napi_type!(FileDialogOptions, "ohos.files.DialogOptions");

impl FileDialogOptions {
    pub fn new(dialog_type: impl Into<String>) -> Self {
        Self {
            dialog_type: dialog_type.into(),
            allow_many: false,
            default_location: None,
            suggested_name: None,
            filters: Vec::new(),
            parent_window_id: None,
        }
    }

    pub fn allow_many(mut self, allow_many: bool) -> Self {
        self.allow_many = allow_many;
        self
    }

    pub fn default_location(mut self, default_location: impl Into<String>) -> Self {
        self.default_location = Some(default_location.into());
        self
    }

    pub fn suggested_name(mut self, suggested_name: impl Into<String>) -> Self {
        self.suggested_name = Some(suggested_name.into());
        self
    }

    pub fn filters(mut self, filters: Vec<FileDialogFilter>) -> Self {
        self.filters = filters;
        self
    }

    pub fn parent_window_id(mut self, window_id: i64) -> Self {
        self.parent_window_id = Some(window_id);
        self
    }

    fn validate(&self) -> Result<()> {
        if self.parent_window_id.is_some_and(|window_id| window_id < 0) {
            return Err(Error::from_reason("parent window id must not be negative"));
        }
        match self.dialog_type.as_str() {
            dialog_type::OPEN_FILE
            | dialog_type::SAVE_FILE
            | dialog_type::OPEN_FOLDER
            | dialog_type::OPEN_MIXED => {}
            _ => {
                return Err(Error::from_reason(format!(
                    "unsupported file dialog type '{}'",
                    self.dialog_type
                )));
            }
        }
        if let Some(name) = &self.suggested_name {
            if self.dialog_type != dialog_type::SAVE_FILE || name.trim().is_empty() {
                return Err(Error::from_reason(
                    "suggested_name requires a save-file dialog and a non-empty name",
                ));
            }
        }
        for filter in &self.filters {
            if let Some(pattern) = filter.pattern.as_ref() {
                if pattern.trim().is_empty() {
                    return Err(Error::from_reason(
                        "file dialog filter pattern must not be empty",
                    ));
                }
            }
        }
        Ok(())
    }
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct FileDialogResponse {
    /// Selected file URIs.
    pub files: Vec<String>,
    /// Selected filter index, or -1 when the platform does not report one.
    pub filter: i32,
}

impl_bridge_napi_type!(FileDialogResponse, "ohos.files.DialogResponse");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct TrashItemRequest {
    pub path: String,
}

impl_bridge_napi_type!(TrashItemRequest, "ohos.files.TrashItemRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct TrashItemResponse {
    pub trashed_uri: String,
}

impl_bridge_napi_type!(TrashItemResponse, "ohos.files.TrashItemResponse");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct FileIconRequest {
    pub path: Option<String>,
    pub extension: Option<String>,
    pub size_px: i32,
}

impl_bridge_napi_type!(FileIconRequest, "ohos.files.FileIconRequest");

impl FileIconRequest {
    fn validate(&self) -> Result<()> {
        let has_path = self.path.as_ref().is_some_and(|p| !p.trim().is_empty());
        let has_ext = self
            .extension
            .as_ref()
            .is_some_and(|e| !e.trim().is_empty());
        if !has_path && !has_ext {
            return Err(Error::from_reason(
                "file-icon requires either path or extension",
            ));
        }
        if self.size_px <= 0 || self.size_px > 1024 {
            return Err(Error::from_reason("file-icon size_px must be 1..=1024"));
        }
        Ok(())
    }
}

/// Raw binary PNG icon bytes (zero Base64).
#[napi(object)]
pub struct FileIconResponse {
    pub png: Uint8Array,
}

impl Clone for FileIconResponse {
    fn clone(&self) -> Self {
        Self {
            png: Uint8Array::with_data_copied(self.png.as_ref()),
        }
    }
}

impl fmt::Debug for FileIconResponse {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("FileIconResponse")
            .field("png_bytes", &self.png.len())
            .finish()
    }
}

impl BridgeNapiType for FileIconResponse {
    const TYPE_NAME: &'static str = "ohos.files.FileIconBytesResponse";

    fn into_bridge_value<'env>(self, env: &'env Env) -> Result<Unknown<'env>> {
        <Self as ToNapiValue>::into_unknown(self, env)
    }

    fn from_bridge_value(value: Unknown<'_>) -> Result<Self> {
        let wire = <Self as FromNapiValue>::from_unknown(value)?;
        // Copy into Rust-owned storage on the N-API main thread so the incoming
        // JS TypedArray reference is released immediately while `Env` is active.
        let png = Uint8Array::with_data_copied(wire.png.as_ref());
        Ok(Self { png })
    }
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct OpenFileRequest {
    pub uri: String,
}

impl_bridge_napi_type!(OpenFileRequest, "ohos.files.OpenFileRequest");

/// Reveal-in-directory request.
///
/// `path` is the **absolute real filesystem path** of the directory to reveal
/// (the file's parent), e.g. `/storage/media/100/local/files/Docs/IDEProjects`.
/// Starts an implicit `ohos.want.action.viewData` Want; systems without a
/// matching handler report an explicit unsupported error.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct RevealInDirRequest {
    pub path: String,
}

impl_bridge_napi_type!(RevealInDirRequest, "ohos.files.RevealInDirRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct FilesAcknowledgement {
    pub accepted: bool,
}

impl_bridge_napi_type!(FilesAcknowledgement, "ohos.files.Acknowledgement");

impl FilesAcknowledgement {
    fn ensure(self, action: &str) -> Result<()> {
        if self.accepted {
            Ok(())
        } else {
            Err(Error::from_reason(format!(
                "Files plugin rejected '{action}'"
            )))
        }
    }
}

fn validate_file_uri(uri: &str) -> Result<()> {
    if !uri.starts_with("file://") || uri.len() <= "file://".len() {
        return Err(Error::from_reason("open_file requires a file:// URI"));
    }
    Ok(())
}

fn validate_non_empty_path(path: &str, label: &str) -> Result<()> {
    if path.trim().is_empty() {
        return Err(Error::from_reason(format!(
            "{label} path must not be empty"
        )));
    }
    Ok(())
}

/// Worker-safe facade for file dialogs, trash, file icons, open-file, and reveal-in-dir.
#[derive(Clone)]
pub struct FilesClient {
    bridge: BridgeRuntime,
}

impl FilesClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self {
            bridge: app.bridge()?,
        })
    }

    pub fn from_bridge(bridge: BridgeRuntime) -> Self {
        Self { bridge }
    }

    pub async fn show_file_dialog(&self, options: FileDialogOptions) -> Result<FileDialogResponse> {
        options.validate()?;
        self.bridge
            .call_async::<FilesBridgePlugin, FileDialogOptions, FileDialogResponse>(
                "file-dialog",
                options,
                BridgeCallOptions::for_user_interaction(),
            )
            .await
    }

    pub async fn trash_item(&self, path: impl Into<String>) -> Result<TrashItemResponse> {
        let path = path.into();
        validate_non_empty_path(&path, "trash-item")?;
        self.bridge
            .call_async::<FilesBridgePlugin, TrashItemRequest, TrashItemResponse>(
                "trash-item",
                TrashItemRequest { path },
                BridgeCallOptions::default(),
            )
            .await
    }

    pub async fn file_icon(&self, request: FileIconRequest) -> Result<FileIconResponse> {
        request.validate()?;
        self.bridge
            .call_async::<FilesBridgePlugin, FileIconRequest, FileIconResponse>(
                "get-file-icon",
                request,
                BridgeCallOptions::default(),
            )
            .await
    }

    pub async fn open_file(&self, uri: impl Into<String>) -> Result<()> {
        let uri = uri.into();
        validate_file_uri(&uri)?;
        self.bridge
            .call_async::<FilesBridgePlugin, OpenFileRequest, FilesAcknowledgement>(
                "open-file",
                OpenFileRequest { uri },
                BridgeCallOptions::default(),
            )
            .await?
            .ensure("open-file")
    }

    pub async fn reveal_in_dir(&self, path: impl Into<String>) -> Result<()> {
        let path = path.into();
        validate_non_empty_path(&path, "reveal-in-dir")?;
        self.bridge
            .call_async::<FilesBridgePlugin, RevealInDirRequest, FilesAcknowledgement>(
                "reveal-in-dir",
                RevealInDirRequest { path },
                BridgeCallOptions::default(),
            )
            .await?
            .ensure("reveal-in-dir")
    }
}

/// Extension trait supplied by the capability package, never by `openharmony-ability` core.
pub trait FilesExt {
    /// Returns the worker-safe [`FilesClient`] bound to this app session.
    fn files(&self) -> Result<FilesClient>;

    /// Shows the system file dialog (open / save / folder). Returns selected file URIs.
    fn show_file_dialog(
        &self,
        options: FileDialogOptions,
    ) -> Pin<Box<dyn Future<Output = Result<FileDialogResponse>> + Send>>;

    /// Moves a local file or directory into the system trash (FileManagerService).
    fn trash_item(
        &self,
        path: impl Into<String>,
    ) -> Pin<Box<dyn Future<Output = Result<TrashItemResponse>> + Send>>;

    /// Queries the system icon for a local path, `file://` URI, or filename extension as raw PNG bytes.
    fn file_icon(
        &self,
        request: FileIconRequest,
    ) -> Pin<Box<dyn Future<Output = Result<FileIconResponse>> + Send>>;

    /// Opens a `file://` URI with the system file handler.
    fn open_file(&self, uri: impl Into<String>)
        -> Pin<Box<dyn Future<Output = Result<()>> + Send>>;

    /// Reveals an absolute directory path in the system file manager.
    fn reveal_in_dir(
        &self,
        path: impl Into<String>,
    ) -> Pin<Box<dyn Future<Output = Result<()>> + Send>>;
}

impl FilesExt for OpenHarmonyApp {
    fn files(&self) -> Result<FilesClient> {
        FilesClient::new(self)
    }

    fn show_file_dialog(
        &self,
        options: FileDialogOptions,
    ) -> Pin<Box<dyn Future<Output = Result<FileDialogResponse>> + Send>> {
        if let Err(error) = options.validate() {
            return Box::pin(async move { Err(error) });
        }
        let client = FilesClient::new(self);
        Box::pin(async move { client?.show_file_dialog(options).await })
    }

    fn trash_item(
        &self,
        path: impl Into<String>,
    ) -> Pin<Box<dyn Future<Output = Result<TrashItemResponse>> + Send>> {
        let path = path.into();
        if let Err(error) = validate_non_empty_path(&path, "trash-item") {
            return Box::pin(async move { Err(error) });
        }
        let client = FilesClient::new(self);
        Box::pin(async move { client?.trash_item(path).await })
    }

    fn file_icon(
        &self,
        request: FileIconRequest,
    ) -> Pin<Box<dyn Future<Output = Result<FileIconResponse>> + Send>> {
        if let Err(error) = request.validate() {
            return Box::pin(async move { Err(error) });
        }
        let client = FilesClient::new(self);
        Box::pin(async move { client?.file_icon(request).await })
    }

    fn open_file(
        &self,
        uri: impl Into<String>,
    ) -> Pin<Box<dyn Future<Output = Result<()>> + Send>> {
        let uri = uri.into();
        if let Err(error) = validate_file_uri(&uri) {
            return Box::pin(async move { Err(error) });
        }
        let client = FilesClient::new(self);
        Box::pin(async move { client?.open_file(uri).await })
    }

    fn reveal_in_dir(
        &self,
        path: impl Into<String>,
    ) -> Pin<Box<dyn Future<Output = Result<()>> + Send>> {
        let path = path.into();
        if let Err(error) = validate_non_empty_path(&path, "reveal-in-dir") {
            return Box::pin(async move { Err(error) });
        }
        let client = FilesClient::new(self);
        Box::pin(async move { client?.reveal_in_dir(path).await })
    }
}

#[cfg(test)]
mod tests {
    use super::{
        dialog_type, validate_file_uri, validate_non_empty_path, FileDialogFilter,
        FileDialogOptions, FileDialogResponse, FileIconRequest, FileIconResponse,
        FilesAcknowledgement, FilesClient, OpenFileRequest, RevealInDirRequest, TrashItemRequest,
        TrashItemResponse,
    };
    use napi_ohos::bindgen_prelude::Uint8Array;
    use openharmony_ability::BridgeNapiType;

    #[test]
    fn files_uses_stable_named_napi_contracts() {
        assert_eq!(
            <FileDialogOptions as BridgeNapiType>::TYPE_NAME,
            "ohos.files.DialogOptions"
        );
        assert_eq!(
            <FileDialogResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.files.DialogResponse"
        );
        assert_eq!(
            <FileDialogFilter as BridgeNapiType>::TYPE_NAME,
            "ohos.files.DialogFilter"
        );
        assert_eq!(
            <TrashItemRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.files.TrashItemRequest"
        );
        assert_eq!(
            <TrashItemResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.files.TrashItemResponse"
        );
        assert_eq!(
            <FileIconRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.files.FileIconRequest"
        );
        assert_eq!(
            <FileIconResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.files.FileIconBytesResponse"
        );
        assert_eq!(
            <OpenFileRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.files.OpenFileRequest"
        );
        assert_eq!(
            <RevealInDirRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.files.RevealInDirRequest"
        );
        assert_eq!(
            <FilesAcknowledgement as BridgeNapiType>::TYPE_NAME,
            "ohos.files.Acknowledgement"
        );
    }

    #[test]
    fn files_client_and_binary_icon_response_are_send_sync() {
        fn assert_send_sync<T: Send + Sync>() {}
        assert_send_sync::<FilesClient>();
        assert_send_sync::<FileIconResponse>();
        let resp = FileIconResponse {
            png: Uint8Array::new(vec![0x89, b'P', b'N', b'G']),
        };
        assert_eq!(resp.clone().png.as_ref(), &[0x89, b'P', b'N', b'G']);
    }

    #[test]
    fn file_icon_open_and_reveal_validation() {
        assert!(FileIconRequest {
            path: None,
            extension: Some("rs".to_owned()),
            size_px: 64,
        }
        .validate()
        .is_ok());
        assert!(FileIconRequest {
            path: None,
            extension: None,
            size_px: 64,
        }
        .validate()
        .is_err());
        assert!(FileIconRequest {
            path: Some("/tmp/a.txt".to_owned()),
            extension: None,
            size_px: 0,
        }
        .validate()
        .is_err());
        assert!(FileIconRequest {
            path: Some("/tmp/a.txt".to_owned()),
            extension: None,
            size_px: 1025,
        }
        .validate()
        .is_err());

        assert!(validate_file_uri("file://docs/test.txt").is_ok());
        assert!(validate_file_uri("file://").is_err());
        assert!(validate_file_uri("https://example.com").is_err());
        assert!(validate_non_empty_path("/storage/media/100/local/files/Docs", "reveal").is_ok());
        assert!(validate_non_empty_path("   ", "reveal").is_err());
    }

    #[test]
    fn dialog_options_validate_kind_and_shape() {
        let open = FileDialogOptions::new(dialog_type::OPEN_FILE)
            .allow_many(true)
            .filters(vec![FileDialogFilter::new()
                .name("Documents")
                .pattern("md;txt")]);
        assert!(open.validate().is_ok());

        let bad_kind = FileDialogOptions::new("open-filesystem");
        assert!(bad_kind.validate().is_err());

        let folder_many = FileDialogOptions::new(dialog_type::OPEN_FOLDER).allow_many(true);
        assert!(folder_many.validate().is_ok());
        let mixed = FileDialogOptions::new(dialog_type::OPEN_MIXED).allow_many(true);
        assert!(mixed.validate().is_ok());
        assert!(mixed.suggested_name("report.txt").validate().is_err());

        let save = FileDialogOptions::new(dialog_type::SAVE_FILE).suggested_name("report.txt");
        assert!(save.validate().is_ok());
        let invalid_name =
            FileDialogOptions::new(dialog_type::OPEN_FILE).suggested_name("report.txt");
        assert!(invalid_name.validate().is_err());

        assert!(FileDialogOptions::new(dialog_type::OPEN_FILE)
            .parent_window_id(0)
            .validate()
            .is_ok());
        assert!(FileDialogOptions::new(dialog_type::OPEN_FILE)
            .parent_window_id(-1)
            .validate()
            .is_err());
    }

    #[test]
    fn dialog_response_shape() {
        let response = FileDialogResponse {
            files: vec!["file://media/1.txt".to_owned()],
            filter: -1,
        };
        assert_eq!(response.files.len(), 1);
        assert_eq!(response.filter, -1);
    }
}
