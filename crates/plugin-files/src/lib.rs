//! File dialog capability plugin facade.
//!
//! Ports the `showFileDialog` half of PR #65 into the pluginized bridge model. The request
//! travels as a structured named N-API object (`FileDialogOptions`); **no string-encoded
//! filter/accept grammar crosses the bridge**. The ArkTS side owns the picker-specific
//! string formats (`name|*.ext` choices, `;`-separated patterns) and converts internally.

use std::{future::Future, pin::Pin};

use napi_derive_ohos::napi;
use napi_ohos::{Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement, BridgePlugin,
    OpenHarmonyApp,
};

/// Bridge plugin exposing the `ohos.files` actions (file dialog).
pub struct FilesBridgePlugin;

impl BridgePlugin for FilesBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.files";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::Ability];
}

/// Dialog kind. Constants mirror the picker document modes.
pub mod dialog_type {
    /// Opens one or more existing files.
    pub const OPEN_FILE: &str = "open-file";
    /// Saves a file under a user-chosen location.
    pub const SAVE_FILE: &str = "save-file";
    /// Opens a single folder instead of files.
    pub const OPEN_FOLDER: &str = "open-folder";
    pub const OPEN_MIXED: &str = "open-mixed";
}

/// One suffix filter group: a display name plus `;`-separated suffixes (e.g. `"md"`).
/// The pattern stays structured; the ArkTS plugin converts it to the picker grammar.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct FileDialogFilter {
    /// Display name of the filter group (e.g. `"Markdown"`).
    pub name: Option<String>,
    /// `;`-separated suffixes without dots (e.g. `"md;markdown"`).
    pub pattern: Option<String>,
}

impl_bridge_napi_type!(FileDialogFilter, "ohos.files.DialogFilter");

impl FileDialogFilter {
    /// Creates an empty filter group with no name and no pattern.
    pub fn new() -> Self {
        Self {
            name: None,
            pattern: None,
        }
    }

    /// Sets the display name of the filter group.
    pub fn name(mut self, name: impl Into<String>) -> Self {
        self.name = Some(name.into());
        self
    }

    /// Sets the `;`-separated suffix pattern of the filter group.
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

/// Options payload for one file-dialog bridge call.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct FileDialogOptions {
    /// One of [`dialog_type`] constants.
    pub dialog_type: String,
    /// Allow selecting multiple files (ignored for `open-folder`).
    pub allow_many: bool,
    /// Initial directory URI shown by the picker.
    pub default_location: Option<String>,
    /// Suggested file name for the save dialog.
    pub suggested_name: Option<String>,
    /// Suffix filter groups applied by the picker.
    pub filters: Vec<FileDialogFilter>,
    /// Ability window ID that owns the dialog. Omit for the default Ability picker.
    pub parent_window_id: Option<i64>,
}

impl_bridge_napi_type!(FileDialogOptions, "ohos.files.DialogOptions");

impl FileDialogOptions {
    /// Creates options for the given dialog kind with no filters.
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

    /// Enables or disables multi-file selection.
    pub fn allow_many(mut self, allow_many: bool) -> Self {
        self.allow_many = allow_many;
        self
    }

    /// Sets the initial directory URI shown by the picker.
    pub fn default_location(mut self, default_location: impl Into<String>) -> Self {
        self.default_location = Some(default_location.into());
        self
    }

    pub fn suggested_name(mut self, suggested_name: impl Into<String>) -> Self {
        self.suggested_name = Some(suggested_name.into());
        self
    }

    /// Replaces the suffix filter groups applied by the picker.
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

/// `show-file-dialog` response payload.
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

#[napi(object)]
#[derive(Clone, Debug)]
pub struct FileIconResponse {
    pub png_base64: String,
}

impl_bridge_napi_type!(FileIconResponse, "ohos.files.FileIconResponse");

/// Extension trait supplied by the capability package, never by `openharmony-ability` core.
pub trait FilesExt {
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

    /// Queries the system icon for a local path, `file://` URI, or filename extension as a PNG image.
    ///
    /// Requires API 17+, `SystemCapability.FileManagement.FileManagerService.Core`, and the
    /// `ohos.permission.GET_FILE_ICON` permission in `module.json5` (otherwise the platform
    /// returns error code 201). Non-square icons preserve their aspect ratio within `size_px`.
    fn file_icon(
        &self,
        request: FileIconRequest,
    ) -> Pin<Box<dyn Future<Output = Result<FileIconResponse>> + Send>>;
}

impl FilesExt for OpenHarmonyApp {
    fn show_file_dialog(
        &self,
        options: FileDialogOptions,
    ) -> Pin<Box<dyn Future<Output = Result<FileDialogResponse>> + Send>> {
        if let Err(error) = options.validate() {
            return Box::pin(async move { Err(error) });
        }
        let bridge = self.bridge();
        Box::pin(async move {
            bridge?
                .call_async::<FilesBridgePlugin, FileDialogOptions, FileDialogResponse>(
                    "file-dialog",
                    options,
                    BridgeCallOptions::for_user_interaction(),
                )
                .await
        })
    }

    fn trash_item(
        &self,
        path: impl Into<String>,
    ) -> Pin<Box<dyn Future<Output = Result<TrashItemResponse>> + Send>> {
        let path = path.into();
        if path.trim().is_empty() {
            return Box::pin(async {
                Err(Error::from_reason("trash-item path must not be empty"))
            });
        }
        let bridge = self.bridge();
        Box::pin(async move {
            bridge?
                .call_async::<FilesBridgePlugin, TrashItemRequest, TrashItemResponse>(
                    "trash-item",
                    TrashItemRequest { path },
                    BridgeCallOptions::default(),
                )
                .await
        })
    }

    fn file_icon(
        &self,
        request: FileIconRequest,
    ) -> Pin<Box<dyn Future<Output = Result<FileIconResponse>> + Send>> {
        if let Err(error) = request.validate() {
            return Box::pin(async move { Err(error) });
        }
        let bridge = self.bridge();
        Box::pin(async move {
            bridge?
                .call_async::<FilesBridgePlugin, FileIconRequest, FileIconResponse>(
                    "get-file-icon",
                    request,
                    BridgeCallOptions::default(),
                )
                .await
        })
    }
}

#[cfg(test)]
mod tests {
    use super::{
        dialog_type, FileDialogFilter, FileDialogOptions, FileDialogResponse, FileIconRequest,
        FileIconResponse, TrashItemRequest, TrashItemResponse,
    };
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
            "ohos.files.FileIconResponse"
        );
    }

    #[test]
    fn file_icon_request_validation() {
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
        assert_eq!(response.filter, -1_i32);
    }
}
