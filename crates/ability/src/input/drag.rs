//! Native drag/drop policy built on owned, typed platform bindings.
use crate::OpenHarmonyWaker;
use napi_ohos::{Error, Result};
use ohos_arkui_binding::{
    api::drag::{DragAction, DragCompletion, DragEvent},
    component::attribute::ArkUIAttributeBasic,
    image_native_binding::{
        PixelFormat, PixelMap, PixelMapAlphaType, PixelMapInitializationOptions,
    },
    types::advanced::DragStatus,
    XComponent,
};
use ohos_udmf_binding::{UdmfData, UdmfRecord, UdsFileUri, UdsHtml, UdsHyperlink, UdsPlainText};
use std::{
    collections::HashSet,
    sync::{
        atomic::{AtomicU8, Ordering},
        Arc, Mutex,
    },
};

const MAX_DRAG_RECORDS: usize = 512;
const MAX_DRAG_ENTRIES: usize = 512;
const MAX_DRAG_FORMAT_BYTES: usize = 1024;

/// Canonical MIME <-> UDMF native type table, matching `plugin-clipboard/src/mime.rs`.
const FORMATS: &[(&str, &str)] = &[
    ("text/plain", "general.plain-text"),
    ("text/html", "general.html"),
    ("text/uri-list", "general.file-uri"),
    ("image/png", "general.png"),
    ("image/jpeg", "general.jpeg"),
    ("image/gif", "general.gif"),
    ("image/webp", "general.webp"),
    ("image/bmp", "com.microsoft.bmp"),
    ("image/tiff", "general.tiff"),
    ("image/svg+xml", "general.svg"),
];

pub(crate) fn native_type(format: &str) -> &str {
    FORMATS
        .iter()
        .find_map(|(mime, native)| (*mime == format).then_some(*native))
        .unwrap_or(format)
}

pub(crate) fn mime_type(native: &str) -> &str {
    FORMATS
        .iter()
        .find_map(|(mime, candidate)| (*candidate == native).then_some(*mime))
        .unwrap_or(native)
}

fn push_unique(list: &mut Vec<String>, value: String) {
    if !list.contains(&value) {
        list.push(value);
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DragPhase {
    Enter,
    Move,
    Leave,
    Drop,
}

#[derive(Clone, Debug, Default)]
pub struct DragResponse(Arc<AtomicU8>);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DragOperation {
    Copy,
    Move,
}

impl DragOperation {
    pub(crate) fn native(self) -> ohos_arkui_binding::types::drag::DropOperation {
        match self {
            Self::Copy => ohos_arkui_binding::types::drag::DropOperation::Copy,
            Self::Move => ohos_arkui_binding::types::drag::DropOperation::Move,
        }
    }
}

/// Validated RGBA preview, in image pixels. The hotspot is relative to its top left.
#[derive(Clone, Debug)]
pub struct DragPreview {
    pub rgba: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub hotspot_x: f32,
    pub hotspot_y: f32,
}

impl DragPreview {
    pub fn validate(&self) -> Result<()> {
        if self.width == 0
            || self.height == 0
            || self.width > 1024
            || self.height > 1024
            || self.rgba.len() != (self.width * self.height * 4) as usize
            || !self.hotspot_x.is_finite()
            || !self.hotspot_y.is_finite()
        {
            return Err(Error::from_reason(
                "Invalid drag preview dimensions, RGBA bytes or hotspot",
            ));
        }
        Ok(())
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NativeDragResult {
    Dropped(DragOperation),
    Cancelled,
    Failed,
}

impl DragResponse {
    pub fn accept(&self) {
        self.accept_operation(DragOperation::Copy);
    }
    pub fn accepted(&self) -> bool {
        self.operation().is_some()
    }
    pub fn accept_operation(&self, operation: DragOperation) {
        self.0.store(
            match operation {
                DragOperation::Copy => 1,
                DragOperation::Move => 2,
            },
            Ordering::Release,
        );
    }
    pub fn reject(&self) {
        self.0.store(0, Ordering::Release);
    }
    pub fn operation(&self) -> Option<DragOperation> {
        match self.0.load(Ordering::Acquire) {
            1 => Some(DragOperation::Copy),
            2 => Some(DragOperation::Move),
            _ => None,
        }
    }
}

impl PartialEq for DragResponse {
    fn eq(&self, other: &Self) -> bool {
        Arc::ptr_eq(&self.0, &other.0)
    }
}

/// One owned representation inside a [`DragRecord`].
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum DragEntry {
    /// Local or provider file/folder URI (`file://...`, without interior NUL).
    FileUri { uri: String, directory: bool },
    /// UTF-8 plain text (`text/plain` / `general.plain-text`), without interior NUL.
    PlainText(String),
    /// UTF-8 HTML (`text/html` / `general.html`), without interior NUL.
    Html(String),
    /// Hyperlink (`general.hyperlink`), URL and description without interior NUL.
    Hyperlink { url: String, description: String },
    /// Non-empty binary payload under a MIME or UDMF type identifier (e.g. `"image/png"`, `"application/x-custom"`).
    Bytes { format: String, data: Vec<u8> },
}

/// One owned UDMF drag record carrying one or more representations of the same dragged item.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct DragRecord {
    pub entries: Vec<DragEntry>,
}

impl DragRecord {
    pub fn new(entries: Vec<DragEntry>) -> Self {
        Self { entries }
    }

    pub fn file_uri(uri: impl Into<String>, directory: bool) -> Self {
        Self {
            entries: vec![DragEntry::FileUri {
                uri: uri.into(),
                directory,
            }],
        }
    }

    pub fn plain_text(text: impl Into<String>) -> Self {
        Self {
            entries: vec![DragEntry::PlainText(text.into())],
        }
    }

    pub fn html(html: impl Into<String>) -> Self {
        Self {
            entries: vec![DragEntry::Html(html.into())],
        }
    }

    pub fn hyperlink(url: impl Into<String>, description: impl Into<String>) -> Self {
        Self {
            entries: vec![DragEntry::Hyperlink {
                url: url.into(),
                description: description.into(),
            }],
        }
    }

    pub fn bytes(format: impl Into<String>, data: Vec<u8>) -> Self {
        Self {
            entries: vec![DragEntry::Bytes {
                format: format.into(),
                data,
            }],
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct DragInputData {
    pub phase: DragPhase,
    /// Physical pixels relative to the window, including native content offsets.
    pub window_x: f32,
    pub window_y: f32,
    /// Canonical MIME / UDMF type identifiers advertised by the platform drag container (`Enter` / `Drop`).
    pub available_types: Vec<String>,
    /// Owned UDMF records copied out of the callback-scoped native `DragEvent` (`Enter` / `Drop`).
    pub records: Vec<DragRecord>,
    /// Convenience projection of distinct `file://` URIs across `records`.
    pub file_uris: Vec<String>,
    pub response: DragResponse,
}

fn read_file_uri_entry(
    record: &ohos_udmf_binding::UdmfRecordRef<'_>,
    entries: &mut Vec<DragEntry>,
    file_uris: &mut Vec<String>,
    available_types: &mut Vec<String>,
) {
    let Ok(file_uri) = record.file_uri() else {
        return;
    };
    let Ok(uri) = file_uri.file_uri() else {
        return;
    };
    if uri.starts_with("file://") && !uri.contains('\0') {
        let directory = file_uri.file_type().ok().as_deref() == Some("general.folder");
        push_unique(file_uris, uri.clone());
        push_unique(available_types, "text/uri-list".to_owned());
        entries.push(DragEntry::FileUri { uri, directory });
    }
}

impl DragInputData {
    /// Copies callback-scoped data. No native event or record escapes delivery.
    pub(crate) fn from_event(event: &DragEvent<'_>, phase: DragPhase) -> Self {
        let mut available_types = Vec::new();
        let mut records = Vec::new();
        let mut file_uris = Vec::new();
        if matches!(phase, DragPhase::Enter | DragPhase::Drop) {
            if let Ok(types) = event.data_types() {
                for ty in types.into_iter().take(MAX_DRAG_ENTRIES) {
                    push_unique(&mut available_types, mime_type(&ty).to_owned());
                }
            }
            if let Ok(mut data) = UdmfData::try_new() {
                if event.get_udmf_data(&mut data).is_ok() {
                    if let Ok(types) = data.types() {
                        for ty in types.into_iter().take(MAX_DRAG_ENTRIES) {
                            push_unique(&mut available_types, mime_type(&ty).to_owned());
                        }
                    }
                    if (0..=MAX_DRAG_RECORDS as i32).contains(&data.count()) {
                        if let Ok(native_records) = data.records() {
                            for record in native_records {
                                let types = record.types().unwrap_or_default();
                                let mut entries = Vec::new();
                                if types.is_empty() {
                                    read_file_uri_entry(
                                        &record,
                                        &mut entries,
                                        &mut file_uris,
                                        &mut available_types,
                                    );
                                } else {
                                    let mut seen_types = HashSet::new();
                                    for ty in types.into_iter().take(MAX_DRAG_ENTRIES) {
                                        if !seen_types.insert(ty.clone()) {
                                            continue;
                                        }
                                        match ty.as_str() {
                                            "general.file-uri" => {
                                                read_file_uri_entry(
                                                    &record,
                                                    &mut entries,
                                                    &mut file_uris,
                                                    &mut available_types,
                                                );
                                            }
                                            "general.plain-text" => {
                                                if let Ok(text) = record
                                                    .plain_text()
                                                    .and_then(|t| t.get_content())
                                                {
                                                    push_unique(
                                                        &mut available_types,
                                                        "text/plain".to_owned(),
                                                    );
                                                    entries.push(DragEntry::PlainText(text));
                                                }
                                            }
                                            "general.html" => {
                                                if let Ok(html) =
                                                    record.html().and_then(|h| h.get_html())
                                                {
                                                    push_unique(
                                                        &mut available_types,
                                                        "text/html".to_owned(),
                                                    );
                                                    entries.push(DragEntry::Html(html));
                                                }
                                            }
                                            "general.hyperlink" => {
                                                if let Ok(link) = record.hyperlink() {
                                                    if let Ok(url) = link.url() {
                                                        let description =
                                                            link.description().unwrap_or_default();
                                                        push_unique(
                                                            &mut available_types,
                                                            "general.hyperlink".to_owned(),
                                                        );
                                                        entries.push(DragEntry::Hyperlink {
                                                            url,
                                                            description,
                                                        });
                                                    }
                                                }
                                            }
                                            _ => {
                                                if let Ok(bytes) = record.general_entry(&ty) {
                                                    if !bytes.is_empty() {
                                                        let format = mime_type(&ty).to_owned();
                                                        push_unique(
                                                            &mut available_types,
                                                            format.clone(),
                                                        );
                                                        entries.push(DragEntry::Bytes {
                                                            format,
                                                            data: bytes,
                                                        });
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                                if !entries.is_empty() {
                                    records.push(DragRecord { entries });
                                }
                            }
                        }
                    }
                }
            }
        }
        Self {
            phase,
            window_x: event.touch_point_x_to_window(),
            window_y: event.touch_point_y_to_window(),
            available_types,
            records,
            file_uris,
            response: DragResponse::default(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum EncodedDragEntry<'a> {
    FileUri {
        uri: &'a str,
        directory: bool,
    },
    PlainText(&'a str),
    Html(&'a str),
    Hyperlink {
        url: &'a str,
        description: &'a str,
    },
    Bytes {
        native_type: &'a str,
        data: &'a [u8],
    },
}

fn validate_file_uri(uri: &str) -> Result<()> {
    if !uri.starts_with("file://") || uri.contains('\0') {
        return Err(Error::from_reason(
            "Native drag requires file:// URIs without interior NUL bytes",
        ));
    }
    Ok(())
}

fn validate_c_text(kind: &str, value: &str) -> Result<()> {
    if value.contains('\0') {
        return Err(Error::from_reason(format!(
            "Native drag {kind} must not contain interior NUL bytes"
        )));
    }
    Ok(())
}

fn parse_single_uri_list_entry(raw: &str) -> Result<&str> {
    let mut uris = raw
        .split('\n')
        .map(|line| line.strip_suffix('\r').unwrap_or(line))
        .filter(|line| !line.is_empty() && !line.starts_with('#'));
    let Some(single_uri) = uris.next() else {
        return Err(Error::from_reason(
            "Each drag record text/uri-list entry must contain exactly one file:// URI; use multiple DragRecords for multiple files",
        ));
    };
    if uris.next().is_some() {
        return Err(Error::from_reason(
            "Each drag record text/uri-list entry must contain exactly one file:// URI; use multiple DragRecords for multiple files",
        ));
    }
    validate_file_uri(single_uri)?;
    Ok(single_uri)
}

pub(crate) fn encode_drag_records<'a>(
    records: &'a [DragRecord],
) -> Result<Vec<Vec<EncodedDragEntry<'a>>>> {
    if records.is_empty() || records.len() > MAX_DRAG_RECORDS {
        return Err(Error::from_reason("Native drag requires 1..=512 records"));
    }
    let mut encoded_records = Vec::with_capacity(records.len());
    for record in records {
        if record.entries.is_empty() || record.entries.len() > MAX_DRAG_ENTRIES {
            return Err(Error::from_reason(
                "Each native drag record requires 1..=512 entries",
            ));
        }
        let mut seen: HashSet<&'a str> = HashSet::with_capacity(record.entries.len());
        let mut encoded_entries = Vec::with_capacity(record.entries.len());
        for entry in &record.entries {
            let (utd, encoded) = match entry {
                DragEntry::FileUri { uri, directory } => {
                    validate_file_uri(uri)?;
                    (
                        "general.file-uri",
                        EncodedDragEntry::FileUri {
                            uri: uri.as_str(),
                            directory: *directory,
                        },
                    )
                }
                DragEntry::PlainText(text) => {
                    validate_c_text("plain text", text)?;
                    (
                        "general.plain-text",
                        EncodedDragEntry::PlainText(text.as_str()),
                    )
                }
                DragEntry::Html(html) => {
                    validate_c_text("HTML", html)?;
                    ("general.html", EncodedDragEntry::Html(html.as_str()))
                }
                DragEntry::Hyperlink { url, description } => {
                    if url.is_empty() {
                        return Err(Error::from_reason(
                            "Native drag hyperlink requires a non-empty URL",
                        ));
                    }
                    validate_c_text("hyperlink URL", url)?;
                    validate_c_text("hyperlink description", description)?;
                    (
                        "general.hyperlink",
                        EncodedDragEntry::Hyperlink {
                            url: url.as_str(),
                            description: description.as_str(),
                        },
                    )
                }
                DragEntry::Bytes { format, data } => {
                    if format.is_empty()
                        || format.len() > MAX_DRAG_FORMAT_BYTES
                        || format.contains('\0')
                    {
                        return Err(Error::from_reason(
                            "Native drag format must be 1..=1024 bytes without interior NUL",
                        ));
                    }
                    if data.is_empty() {
                        return Err(Error::from_reason(
                            "Native drag binary entry must be non-empty",
                        ));
                    }
                    let native = native_type(format.as_str());
                    let encoded = match native {
                        "general.plain-text" => {
                            let text = std::str::from_utf8(data).map_err(|_| {
                                Error::from_reason(
                                    "Native drag text/plain entry must be valid UTF-8",
                                )
                            })?;
                            validate_c_text("plain text", text)?;
                            EncodedDragEntry::PlainText(text)
                        }
                        "general.html" => {
                            let html = std::str::from_utf8(data).map_err(|_| {
                                Error::from_reason(
                                    "Native drag text/html entry must be valid UTF-8",
                                )
                            })?;
                            validate_c_text("HTML", html)?;
                            EncodedDragEntry::Html(html)
                        }
                        "general.file-uri" => {
                            let raw = std::str::from_utf8(data).map_err(|_| {
                                Error::from_reason(
                                    "Native drag text/uri-list entry must be valid UTF-8",
                                )
                            })?;
                            let uri = parse_single_uri_list_entry(raw)?;
                            EncodedDragEntry::FileUri {
                                uri,
                                directory: false,
                            }
                        }
                        "general.hyperlink" => {
                            let url = std::str::from_utf8(data).map_err(|_| {
                                Error::from_reason(
                                    "Native drag hyperlink entry must be valid UTF-8",
                                )
                            })?;
                            validate_c_text("hyperlink URL", url)?;
                            EncodedDragEntry::Hyperlink {
                                url,
                                description: "",
                            }
                        }
                        _ => EncodedDragEntry::Bytes {
                            native_type: native,
                            data: data.as_slice(),
                        },
                    };
                    (native, encoded)
                }
            };
            let secondary_utd = match encoded {
                EncodedDragEntry::FileUri {
                    directory: true, ..
                } => Some("general.folder"),
                EncodedDragEntry::FileUri {
                    directory: false, ..
                } => Some("general.file"),
                _ => None,
            };
            if !seen.insert(utd) || secondary_utd.is_some_and(|subtype| !seen.insert(subtype)) {
                return Err(Error::from_reason(
                    "Duplicate native UDMF type within a single drag record",
                ));
            }
            encoded_entries.push(encoded);
        }
        encoded_records.push(encoded_entries);
    }
    Ok(encoded_records)
}

/// UI-thread owner of an outbound native UDMF drag.
/// Keep the source surface alive until completion, and drop this before releasing that surface.
pub struct NativeDrag {
    // Native action disposal unregisters callbacks before releasing its data and preview.
    _action: DragAction,
    completion: Arc<Mutex<Option<NativeDragResult>>>,
    _source: XComponent,
    _pixels: Vec<u8>,
    _records: Vec<UdmfRecord>,
    _uris: Vec<UdsFileUri>,
    _hyperlinks: Vec<UdsHyperlink>,
}

/// Backwards-compatible alias for [`NativeDrag`].
pub type NativeFileDrag = NativeDrag;

impl NativeDrag {
    /// Capture a typed source view, then release the surface lock before `start`
    /// because ArkUI can synchronously reenter input dispatch.
    pub fn node_handle(component: &XComponent) -> XComponent {
        component.clone()
    }

    pub fn start(
        source: XComponent,
        pointer_id: i32,
        files: &[(String, bool)],
        waker: OpenHarmonyWaker,
    ) -> Result<Self> {
        Self::start_with_preview(source, pointer_id, files, None, waker)
    }

    pub fn start_with_preview(
        source: XComponent,
        pointer_id: i32,
        files: &[(String, bool)],
        preview: Option<DragPreview>,
        waker: OpenHarmonyWaker,
    ) -> Result<Self> {
        let records: Vec<DragRecord> = files
            .iter()
            .map(|(uri, directory)| DragRecord::file_uri(uri.clone(), *directory))
            .collect();
        Self::start_records(source, pointer_id, &records, preview, waker)
    }

    pub fn start_records(
        source: XComponent,
        pointer_id: i32,
        records: &[DragRecord],
        preview: Option<DragPreview>,
        waker: OpenHarmonyWaker,
    ) -> Result<Self> {
        if let Some(preview) = &preview {
            preview.validate()?;
        }
        let encoded_records = encode_drag_records(records)?;

        let mut data = UdmfData::try_new().map_err(|e| Error::from_reason(e.to_string()))?;
        let mut native_records = Vec::with_capacity(encoded_records.len());
        let mut uris = Vec::new();
        let mut hyperlinks = Vec::new();

        for entries in encoded_records {
            let record = UdmfRecord::try_new().map_err(|e| Error::from_reason(e.to_string()))?;
            for entry in entries {
                match entry {
                    EncodedDragEntry::FileUri { uri, directory } => {
                        let uds =
                            UdsFileUri::new().map_err(|e| Error::from_reason(e.to_string()))?;
                        uds.set_file_uri(uri)
                            .map_err(|e| Error::from_reason(e.to_string()))?;
                        uds.set_file_type(if directory {
                            "general.folder"
                        } else {
                            "general.file"
                        })
                        .map_err(|e| Error::from_reason(e.to_string()))?;
                        record
                            .add_file_uri(&uds)
                            .map_err(|e| Error::from_reason(e.to_string()))?;
                        uris.push(uds);
                    }
                    EncodedDragEntry::PlainText(text) => {
                        let uds = UdsPlainText::new();
                        uds.set_content(text)
                            .map_err(|e| Error::from_reason(e.to_string()))?;
                        record
                            .add(uds.into())
                            .map_err(|e| Error::from_reason(e.to_string()))?;
                    }
                    EncodedDragEntry::Html(html) => {
                        let uds = UdsHtml::new();
                        uds.set_html(html)
                            .map_err(|e| Error::from_reason(e.to_string()))?;
                        record
                            .add(uds.into())
                            .map_err(|e| Error::from_reason(e.to_string()))?;
                    }
                    EncodedDragEntry::Hyperlink { url, description } => {
                        let link =
                            UdsHyperlink::new().map_err(|e| Error::from_reason(e.to_string()))?;
                        link.set_url(url)
                            .map_err(|e| Error::from_reason(e.to_string()))?;
                        if !description.is_empty() {
                            link.set_description(description)
                                .map_err(|e| Error::from_reason(e.to_string()))?;
                        }
                        record
                            .add_hyperlink(&link)
                            .map_err(|e| Error::from_reason(e.to_string()))?;
                        hyperlinks.push(link);
                    }
                    EncodedDragEntry::Bytes {
                        native_type,
                        data: bytes,
                    } => {
                        record
                            .add_general_entry(native_type, bytes)
                            .map_err(|e| Error::from_reason(e.to_string()))?;
                    }
                }
            }
            data.add_record(&record)
                .map_err(|e| Error::from_reason(e.to_string()))?;
            native_records.push(record);
        }

        let mut options =
            PixelMapInitializationOptions::new().map_err(|e| Error::from_reason(e.to_string()))?;
        options
            .set_width(preview.as_ref().map_or(32, |p| p.width))
            .map_err(|e| Error::from_reason(e.to_string()))?;
        options
            .set_height(preview.as_ref().map_or(32, |p| p.height))
            .map_err(|e| Error::from_reason(e.to_string()))?;
        options
            .set_pixel_format(PixelFormat::Rgba8888)
            .map_err(|e| Error::from_reason(e.to_string()))?;
        options
            .set_src_pixel_format(PixelFormat::Rgba8888)
            .map_err(|e| Error::from_reason(e.to_string()))?;
        options
            .set_alpha_type(PixelMapAlphaType::Unpremultiplied)
            .map_err(|e| Error::from_reason(e.to_string()))?;
        let hotspot = preview.as_ref().map(|p| (p.hotspot_x, p.hotspot_y));
        let mut pixels =
            preview.map_or_else(|| [0x3c, 0xc7, 0x55, 0xff].repeat(32 * 32), |p| p.rgba);
        let preview = PixelMap::create(&mut pixels, &mut options)
            .map_err(|e| Error::from_reason(e.to_string()))?;
        let mut action = DragAction::new_with_node(source.raw())
            .map_err(|e| Error::from_reason(e.to_string()))?;
        action
            .set_pixel_maps(vec![preview])
            .map_err(|e| Error::from_reason(e.to_string()))?;
        action
            .set_pointer_id(pointer_id)
            .map_err(|e| Error::from_reason(e.to_string()))?;
        action
            .set_data(data)
            .map_err(|e| Error::from_reason(e.to_string()))?;
        if let Some((x, y)) = hotspot {
            action
                .set_touch_point_x(x)
                .map_err(|e| Error::from_reason(e.to_string()))?;
            action
                .set_touch_point_y(y)
                .map_err(|e| Error::from_reason(e.to_string()))?;
        }
        let completion = Arc::new(Mutex::new(None));
        let completed = completion.clone();
        action
            .register_completion_listener(move |event| {
                if let Some(result) = native_drag_result(event) {
                    *completed.lock().unwrap_or_else(|e| e.into_inner()) = Some(result);
                    waker.wake();
                }
            })
            .map_err(|e| Error::from_reason(e.to_string()))?;
        action
            .start_drag()
            .map_err(|e| Error::from_reason(e.to_string()))?;
        Ok(Self {
            _action: action,
            completion,
            _source: source,
            _pixels: pixels,
            _records: native_records,
            _uris: uris,
            _hyperlinks: hyperlinks,
        })
    }

    pub fn ended(&self) -> bool {
        self.result().is_some()
    }

    pub fn result(&self) -> Option<NativeDragResult> {
        *self.completion.lock().unwrap_or_else(|e| e.into_inner())
    }
}

fn native_drag_result(event: DragCompletion) -> Option<NativeDragResult> {
    use ohos_arkui_binding::types::drag::{DragResult, DropOperation};
    if event.status != DragStatus::Ended {
        return None;
    }
    Some(match (event.result, event.operation) {
        (Some(DragResult::Successful), Some(DropOperation::Copy)) => {
            NativeDragResult::Dropped(DragOperation::Copy)
        }
        (Some(DragResult::Successful), Some(DropOperation::Move)) => {
            NativeDragResult::Dropped(DragOperation::Move)
        }
        (Some(DragResult::Canceled), _) => NativeDragResult::Cancelled,
        _ => NativeDragResult::Failed,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn completion_does_not_report_cancellation_as_success() {
        use ohos_arkui_binding::types::drag::{DragResult, DropOperation};
        for (result, operation, expected) in [
            (
                Some(DragResult::Successful),
                Some(DropOperation::Move),
                NativeDragResult::Dropped(DragOperation::Move),
            ),
            (
                Some(DragResult::Canceled),
                Some(DropOperation::Copy),
                NativeDragResult::Cancelled,
            ),
            (None, None, NativeDragResult::Failed),
        ] {
            assert_eq!(
                native_drag_result(DragCompletion {
                    status: DragStatus::Ended,
                    result,
                    operation
                }),
                Some(expected)
            );
        }
        let response = DragResponse::default();
        response.accept_operation(DragOperation::Move);
        assert_eq!(response.operation(), Some(DragOperation::Move));
        response.reject();
        assert!(!response.accepted());
    }

    #[test]
    fn mime_and_udmf_type_mapping_matches_standard_table() {
        for (mime, native) in FORMATS {
            assert_eq!(native_type(mime), *native);
            assert_eq!(mime_type(native), *mime);
        }
        assert_eq!(native_type("general.hyperlink"), "general.hyperlink");
        assert_eq!(mime_type("general.hyperlink"), "general.hyperlink");
        assert_eq!(native_type("application/x-custom"), "application/x-custom");
        assert_eq!(mime_type("application/x-custom"), "application/x-custom");
    }

    #[test]
    fn encode_drag_records_handles_multi_format_and_mime_bytes_routing() {
        let records = vec![
            DragRecord::new(vec![
                DragEntry::PlainText("hello world".into()),
                DragEntry::Html("<b>hello</b>".into()),
                DragEntry::Hyperlink {
                    url: "https://example.com".into(),
                    description: "Example".into(),
                },
                DragEntry::FileUri {
                    uri: "file:///data/doc.pdf".into(),
                    directory: false,
                },
                DragEntry::Bytes {
                    format: "image/png".into(),
                    data: vec![0x89, 0x50, 0x4e, 0x47],
                },
                DragEntry::Bytes {
                    format: "application/x-custom".into(),
                    data: vec![0, 1, 2],
                },
            ]),
            // Same UTDs in a separate record are allowed; MIME Bytes route to typed UDS.
            DragRecord::new(vec![
                DragEntry::Bytes {
                    format: "text/plain".into(),
                    data: b"second".to_vec(),
                },
                DragEntry::Bytes {
                    format: "text/html".into(),
                    data: b"<i>second</i>".to_vec(),
                },
                DragEntry::Bytes {
                    format: "text/uri-list".into(),
                    data: b"file:///data/dir".to_vec(),
                },
                DragEntry::Bytes {
                    format: "image/bmp".into(),
                    data: vec![0x42, 0x4d],
                },
            ]),
        ];

        let encoded = encode_drag_records(&records).unwrap();
        assert_eq!(encoded.len(), 2);
        assert_eq!(
            encoded[0],
            vec![
                EncodedDragEntry::PlainText("hello world"),
                EncodedDragEntry::Html("<b>hello</b>"),
                EncodedDragEntry::Hyperlink {
                    url: "https://example.com",
                    description: "Example",
                },
                EncodedDragEntry::FileUri {
                    uri: "file:///data/doc.pdf",
                    directory: false,
                },
                EncodedDragEntry::Bytes {
                    native_type: "general.png",
                    data: &[0x89, 0x50, 0x4e, 0x47],
                },
                EncodedDragEntry::Bytes {
                    native_type: "application/x-custom",
                    data: &[0, 1, 2],
                },
            ]
        );
        assert_eq!(
            encoded[1],
            vec![
                EncodedDragEntry::PlainText("second"),
                EncodedDragEntry::Html("<i>second</i>"),
                EncodedDragEntry::FileUri {
                    uri: "file:///data/dir",
                    directory: false,
                },
                EncodedDragEntry::Bytes {
                    native_type: "com.microsoft.bmp",
                    data: &[0x42, 0x4d],
                },
            ]
        );
    }

    #[test]
    fn encode_drag_records_rejects_invalid_nul_empty_duplicate_and_count_bounds() {
        // Empty or oversized record count.
        assert!(encode_drag_records(&[]).is_err());
        let too_many_records: Vec<DragRecord> = (0..513)
            .map(|i| DragRecord::plain_text(format!("item {i}")))
            .collect();
        assert!(encode_drag_records(&too_many_records).is_err());
        assert!(encode_drag_records(&[DragRecord::default()]).is_err());

        // Interior NUL rejected cleanly without panicking.
        assert!(encode_drag_records(&[DragRecord::plain_text("a\0b")]).is_err());
        assert!(encode_drag_records(&[DragRecord::html("<b>\0</b>")]).is_err());
        assert!(encode_drag_records(&[DragRecord::file_uri("file:///a\0b", false)]).is_err());
        assert!(encode_drag_records(&[DragRecord::hyperlink("https://a\0b", "ok")]).is_err());
        assert!(encode_drag_records(&[DragRecord::hyperlink("https://ok", "bad\0")]).is_err());
        assert!(encode_drag_records(&[DragRecord::bytes("bad\0fmt", vec![1])]).is_err());
        assert!(encode_drag_records(&[DragRecord::bytes("text/plain", b"a\0b".to_vec())]).is_err());

        // Empty bytes, bad scheme, empty hyperlink URL, empty/oversized format.
        assert!(encode_drag_records(&[DragRecord::bytes("image/png", vec![])]).is_err());
        assert!(encode_drag_records(&[DragRecord::bytes("text/plain", vec![])]).is_err());
        assert!(encode_drag_records(&[DragRecord::bytes("", vec![1])]).is_err());
        assert!(encode_drag_records(&[DragRecord::bytes("a".repeat(1025), vec![1])]).is_err());
        assert!(
            encode_drag_records(&[DragRecord::file_uri("https://example.com", false)]).is_err()
        );
        assert!(encode_drag_records(&[DragRecord::hyperlink("", "desc")]).is_err());

        // Duplicate mapped native UTD within a single record.
        assert!(encode_drag_records(&[DragRecord::new(vec![
            DragEntry::PlainText("a".into()),
            DragEntry::Bytes {
                format: "text/plain".into(),
                data: b"b".to_vec(),
            },
        ])])
        .is_err());
        assert!(encode_drag_records(&[DragRecord::new(vec![
            DragEntry::Bytes {
                format: "image/png".into(),
                data: vec![1],
            },
            DragEntry::Bytes {
                format: "general.png".into(),
                data: vec![2],
            },
        ])])
        .is_err());
    }

    #[test]
    fn encode_drag_records_borrows_without_cloning_blocks_file_subtype_collisions_and_parses_uri_list(
    ) {
        // Zero-copy borrowing: encoded slices point directly into source DragRecord buffers.
        let payload = vec![0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a];
        let records = vec![DragRecord::new(vec![
            DragEntry::PlainText("borrowed text".into()),
            DragEntry::Bytes {
                format: "image/png".into(),
                data: payload,
            },
        ])];
        let encoded = encode_drag_records(&records).unwrap();
        let DragEntry::PlainText(ref src_text) = records[0].entries[0] else {
            unreachable!();
        };
        let DragEntry::Bytes {
            data: ref src_bytes,
            ..
        } = records[0].entries[1]
        else {
            unreachable!();
        };
        match encoded[0][0] {
            EncodedDragEntry::PlainText(s) => assert!(std::ptr::eq(s.as_ptr(), src_text.as_ptr())),
            _ => panic!("expected borrowed PlainText"),
        }
        match encoded[0][1] {
            EncodedDragEntry::Bytes { data, .. } => {
                assert!(std::ptr::eq(data.as_ptr(), src_bytes.as_ptr()));
            }
            _ => panic!("expected borrowed Bytes"),
        }

        // FileUri reserves its UDMF file subtype ("general.file" or "general.folder") in either order.
        assert!(encode_drag_records(&[DragRecord::new(vec![
            DragEntry::FileUri {
                uri: "file:///data/doc.txt".into(),
                directory: false,
            },
            DragEntry::Bytes {
                format: "general.file".into(),
                data: vec![1, 2, 3],
            },
        ])])
        .is_err());
        assert!(encode_drag_records(&[DragRecord::new(vec![
            DragEntry::Bytes {
                format: "general.file".into(),
                data: vec![1, 2, 3],
            },
            DragEntry::FileUri {
                uri: "file:///data/doc.txt".into(),
                directory: false,
            },
        ])])
        .is_err());
        assert!(encode_drag_records(&[DragRecord::new(vec![
            DragEntry::FileUri {
                uri: "file:///data/folder".into(),
                directory: true,
            },
            DragEntry::Bytes {
                format: "general.folder".into(),
                data: vec![4, 5],
            },
        ])])
        .is_err());
        assert!(encode_drag_records(&[DragRecord::new(vec![
            DragEntry::Bytes {
                format: "text/uri-list".into(),
                data: b"file:///data/doc.txt".to_vec(),
            },
            DragEntry::Bytes {
                format: "general.file".into(),
                data: vec![6],
            },
        ])])
        .is_err());

        // RFC 2483 text/uri-list normalization with comments and CRLF.
        let uri_list_records = [DragRecord::bytes(
            "text/uri-list",
            b"# RFC 2483 comment\r\n\r\nfile:///data/report.pdf\r\n# trailing comment\r\n".to_vec(),
        )];
        let encoded_uri = encode_drag_records(&uri_list_records).unwrap();
        assert_eq!(
            encoded_uri[0],
            vec![EncodedDragEntry::FileUri {
                uri: "file:///data/report.pdf",
                directory: false,
            }]
        );

        // Reject comment-only / empty or multi-URI single-record text/uri-list entries.
        let multi_uri = DragRecord::bytes(
            "text/uri-list",
            b"file:///data/a.txt\r\nfile:///data/b.txt\r\n".to_vec(),
        );
        let err = encode_drag_records(&[multi_uri]).unwrap_err();
        assert!(err.reason.contains("exactly one file:// URI"));

        let comments_only = DragRecord::bytes("text/uri-list", b"# comment\r\n\r\n".to_vec());
        let err = encode_drag_records(&[comments_only]).unwrap_err();
        assert!(err.reason.contains("exactly one file:// URI"));
    }
}
