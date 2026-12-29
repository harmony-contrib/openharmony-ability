import common from "@ohos.app.ability.common";
import Want from "@ohos.app.ability.Want";
import { BusinessError } from "@ohos.base";
import deviceInfo from "@ohos.deviceInfo";
import picker from "@ohos.file.picker";
import resourceManager from "@ohos.resourceManager";
import { wantConstant } from "@kit.AbilityKit";
import { uniformTypeDescriptor } from "@kit.ArkData";
import { util } from "@kit.ArkTS";
import { fileIo, fileUri } from "@kit.CoreFileKit";
import { image } from "@kit.ImageKit";
import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
  expectBridgeRequestType,
  WindowManager,
} from "@ohos-rs/ability";

const PLUGIN_ID = "ohos.files";
const DIALOG_OPTIONS_TYPE = "ohos.files.DialogOptions";
const DIALOG_RESPONSE_TYPE = "ohos.files.DialogResponse";
const TRASH_ITEM_REQUEST_TYPE = "ohos.files.TrashItemRequest";
const TRASH_ITEM_RESPONSE_TYPE = "ohos.files.TrashItemResponse";
const FILE_ICON_REQUEST_TYPE = "ohos.files.FileIconRequest";
const FILE_ICON_RESPONSE_TYPE = "ohos.files.FileIconBytesResponse";
const OPEN_FILE_REQUEST_TYPE = "ohos.files.OpenFileRequest";
const REVEAL_IN_DIR_REQUEST_TYPE = "ohos.files.RevealInDirRequest";
const ACKNOWLEDGEMENT_TYPE = "ohos.files.Acknowledgement";

// This SysCap guards getSelectedIndex(), not opening the folder picker.
const SELECTED_FILTER_INDEX_SYSCAP =
  "SystemCapability.FileManagement.UserFileService.FolderSelection";
const MAX_ICON_CACHE_ENTRIES = 64;
const PARENT_WINDOW_WAIT_TIMEOUT_MS = 5_000;

export type FileIconSource = Resource | string | Uint8Array;

export interface FilesPlatformProvider {
  moveToTrash(
    context: common.UIAbilityContext,
    targetUri: string,
    rawPath: string,
  ): Promise<string>;
  getFileIcon(context: common.UIAbilityContext, utd: string): Promise<FileIconSource>;
}

export interface FilesPluginOptions {
  autoCreateEmptyFile?: boolean;
  provider?: FilesPlatformProvider;
}

export class UnsupportedFilesPlatformProvider implements FilesPlatformProvider {
  async moveToTrash(
    _context: common.UIAbilityContext,
    _targetUri: string,
    _rawPath: string,
  ): Promise<string> {
    throw new Error(
      "Unsupported: moving files to trash requires an HMS or custom FilesPlatformProvider",
    );
  }

  async getFileIcon(_context: common.UIAbilityContext, _utd: string): Promise<FileIconSource> {
    throw new Error(
      "Unsupported: file icon lookup requires an HMS or custom FilesPlatformProvider",
    );
  }
}

function isFilesPlatformProvider(value: FilesPluginOptions | FilesPlatformProvider): boolean {
  const candidate = value as FilesPlatformProvider;
  return typeof candidate.moveToTrash === "function" && typeof candidate.getFileIcon === "function";
}

interface FileDialogFilter {
  name?: string | null;
  pattern?: string | null;
}

interface FileDialogOptions {
  dialogType: string;
  allowMany: boolean;
  defaultLocation?: string | null;
  suggestedName?: string | null;
  filters: FileDialogFilter[];
  parentWindowId?: number | null;
}

interface DocumentSelectOptionsWithMultipleFolders {
  allowsMulFolderSelection?: boolean;
}

interface DocumentViewPickerWithSelectedIndex {
  getSelectedIndex(): number;
}

class FileDialogResponse {
  readonly files: string[];
  readonly filter: number;

  constructor(files: string[], filter: number) {
    this.files = files;
    this.filter = filter;
  }
}

interface TrashItemRequest {
  path: string;
}

class TrashItemResponse {
  readonly trashedUri: string;

  constructor(trashedUri: string) {
    this.trashedUri = trashedUri;
  }
}

interface FileIconRequest {
  path?: string | null;
  extension?: string | null;
  sizePx: number;
}

class FileIconResponse {
  readonly png: Uint8Array;

  constructor(png: Uint8Array) {
    this.png = png;
  }
}

interface OpenFileRequest {
  uri: string;
}

interface RevealInDirRequest {
  path: string;
}

// Public-directory path forms mapping into the file-manager virtual URI:
//   file://docs/storage/Users/currentUser/<Virtual>[/<subPath>]
const PUBLIC_BASE_PREFIXES: ReadonlyArray<string> = [
  "/storage/media/100/local/files/",
  "/storage/users/currentuser/files/",
  "/storage/users/currentuser/",
];

interface PublicDirEntry {
  realName: string;
  virtualName: string;
}

const TOP_DIR_TO_VIRTUAL: ReadonlyArray<PublicDirEntry> = [
  { realName: "docs", virtualName: "Documents" },
  { realName: "documents", virtualName: "Documents" },
  { realName: "desktop", virtualName: "Desktop" },
  { realName: "download", virtualName: "Download" },
  { realName: "pictures", virtualName: "Images" },
  { realName: "music", virtualName: "Music" },
  { realName: "audio", virtualName: "Music" },
  { realName: "audios", virtualName: "Music" },
  { realName: "videos", virtualName: "Videos" },
];

const SANDBOX_MARKERS: ReadonlyArray<string> = ["/data/storage/", "/data/app/"];

function isSandboxPath(p: string): boolean {
  const lower = p.toLowerCase();
  for (const marker of SANDBOX_MARKERS) {
    if (lower.startsWith(marker) || lower.includes(marker)) {
      return true;
    }
  }
  return false;
}

function mapToVirtualUri(realPath: string): string {
  const trimmedPath = realPath.replace(/\/+$/, "");
  const lower = trimmedPath.toLowerCase();

  if (isSandboxPath(realPath)) {
    throw new Error(
      `[reveal-in-dir] OHOS file manager cannot open app-sandbox paths (${realPath}). ` +
        "Reveal only works for public directories (e.g. /storage/media/100/local/files/Docs/...).",
    );
  }

  let base: string | undefined;
  for (const candidate of PUBLIC_BASE_PREFIXES) {
    if (lower === candidate.slice(0, -1) || lower.startsWith(candidate)) {
      base = candidate;
      break;
    }
  }
  if (!base) {
    throw new Error(
      `[reveal-in-dir] path is not under a mappable public directory (${realPath}). ` +
        `Mappable bases: ${PUBLIC_BASE_PREFIXES.join(", ")}.`,
    );
  }

  const topSegment = lower.slice(base.length).split("/")[0];
  let matched: PublicDirEntry | undefined;
  for (const entry of TOP_DIR_TO_VIRTUAL) {
    if (entry.realName === topSegment) {
      matched = entry;
      break;
    }
  }
  if (!matched) {
    throw new Error(
      `[reveal-in-dir] top-level directory "${topSegment}" has no file-manager virtual name mapping (${realPath}).`,
    );
  }

  const subPath = trimmedPath.slice(base.length + topSegment.length).replace(/^\/+/, "");
  return subPath.length > 0
    ? `file://docs/storage/Users/currentUser/${matched.virtualName}/${subPath}`
    : `file://docs/storage/Users/currentUser/${matched.virtualName}`;
}

function normalizeLocalPath(raw: string): string {
  if (!raw.startsWith("file://")) {
    return raw;
  }
  try {
    return new fileUri.FileUri(raw).path;
  } catch {
    return raw.slice("file://".length);
  }
}

function resolveUtdForIcon(req: FileIconRequest): string {
  const rawPath = req.path?.trim() ?? "";
  if (rawPath.length > 0) {
    const localPath = normalizeLocalPath(rawPath);
    try {
      if (fileIo.statSync(localPath).isDirectory()) {
        return uniformTypeDescriptor.UniformDataType.FOLDER;
      }
    } catch {
      // Fall back to filename extension if stat fails.
    }
    const cleanPath = localPath.split("?")[0].split("#")[0];
    const base = cleanPath.slice(cleanPath.lastIndexOf("/") + 1);
    const dot = base.lastIndexOf(".");
    if (dot > 0 && dot < base.length - 1) {
      const ext = base.slice(dot).toLowerCase();
      try {
        const utd = uniformTypeDescriptor.getUniformDataTypeByFilenameExtension(ext);
        if (utd) {
          return utd;
        }
      } catch {}
    }
    return uniformTypeDescriptor.UniformDataType.FILE;
  }
  const rawExt = (req.extension ?? "").trim().toLowerCase();
  if (rawExt.length > 0) {
    const ext = rawExt.startsWith(".") ? rawExt : `.${rawExt}`;
    try {
      const utd = uniformTypeDescriptor.getUniformDataTypeByFilenameExtension(ext);
      if (utd) {
        return utd;
      }
    } catch {}
  }
  return uniformTypeDescriptor.UniformDataType.FILE;
}

async function packPixelMapToPng(
  pixelMap: image.PixelMap,
  scaleToSizePx?: number,
): Promise<Uint8Array> {
  if (scaleToSizePx !== undefined) {
    const info = await pixelMap.getImageInfo();
    if (info.size.width > 0 && info.size.height > 0) {
      const ratio = Math.min(scaleToSizePx / info.size.width, scaleToSizePx / info.size.height);
      if (Math.abs(ratio - 1) > 1e-3) {
        await pixelMap.scale(ratio, ratio);
      }
    }
  }
  let packer: image.ImagePacker | null = null;
  try {
    packer = image.createImagePacker();
    const pngBuffer = await packer.packToData(pixelMap, { format: "image/png", quality: 100 });
    return new Uint8Array(pngBuffer);
  } finally {
    try {
      await packer?.release();
    } catch {}
  }
}

async function decodeBytesToPng(rawBytes: Uint8Array, sizePx: number): Promise<Uint8Array> {
  const copy = new Uint8Array(rawBytes.byteLength);
  copy.set(rawBytes);
  const source = image.createImageSource(copy.buffer as ArrayBuffer);
  let pixelMap: image.PixelMap | null = null;
  try {
    const info = await source.getImageInfo();
    let desiredSize: image.Size = { width: sizePx, height: sizePx };
    if (info.size.width > 0 && info.size.height > 0) {
      const ratio = Math.min(sizePx / info.size.width, sizePx / info.size.height);
      desiredSize = {
        width: Math.max(1, Math.round(info.size.width * ratio)),
        height: Math.max(1, Math.round(info.size.height * ratio)),
      };
    }
    pixelMap = await source.createPixelMap({ desiredSize });
    // ImageSource already decoded at `desiredSize`; do not scale a second time.
    return await packPixelMapToPng(pixelMap);
  } finally {
    try {
      await pixelMap?.release();
    } catch {}
    try {
      await source.release();
    } catch {}
  }
}

async function decodeResourceIconToPng(
  context: BridgeCallContext,
  icon: Resource,
  sizePx: number,
  errors: string[],
): Promise<Uint8Array | null> {
  const managers: resourceManager.ResourceManager[] = [context.abilityContext.resourceManager];
  try {
    const sysRm =
      deviceInfo.sdkApiVersion >= 20
        ? resourceManager.getSysResourceManager()
        : resourceManager.getSystemResourceManager();
    managers.push(sysRm);
  } catch (error) {
    errors.push(`sysRm: ${String(error)}`);
  }

  for (const rm of managers) {
    // 1. Authoritative DrawableDescriptor -> PixelMap path
    let pixelMap: image.PixelMap | null = null;
    try {
      pixelMap = rm.getDrawableDescriptor(icon).getPixelMap();
      if (pixelMap !== null) {
        return await packPixelMapToPng(pixelMap, sizePx);
      }
    } catch (error) {
      errors.push(`drawable: ${String(error)}`);
    } finally {
      try {
        await pixelMap?.release();
      } catch {}
    }

    // 2. Direct media bytes -> ImageSource decode path
    try {
      const raw = rm.getMediaContentSync(icon);
      if (raw.byteLength > 0) {
        return await decodeBytesToPng(raw, sizePx);
      }
    } catch (error) {
      errors.push(`media: ${String(error)}`);
    }
  }

  return null;
}

async function loadFileIconPng(
  context: BridgeCallContext,
  provider: FilesPlatformProvider,
  req: FileIconRequest,
  sizePx: number,
  cache: Map<string, Uint8Array>,
  isDisposed: () => boolean,
): Promise<Uint8Array> {
  const utd = resolveUtdForIcon(req);
  const cacheKey = `${utd}@${sizePx}`;
  const cached = cache.get(cacheKey);
  if (cached !== undefined) {
    cache.delete(cacheKey);
    cache.set(cacheKey, cached);
    return cached;
  }

  const icon = await provider.getFileIcon(context.abilityContext, utd);
  if (isDisposed() || !context.isActive() || context.isCancelled()) {
    throw new Error("get-file-icon was cancelled or its Ability was destroyed");
  }

  let png: Uint8Array | null = null;
  const errors: string[] = [];

  if (icon instanceof Uint8Array) {
    if (icon.byteLength === 0) {
      throw new Error(`File icon provider returned empty bytes for utd=${utd}`);
    }
    png = await decodeBytesToPng(icon, sizePx);
  } else if (typeof icon === "string") {
    // Platform getFileIcon returns a Resource, raw bytes, or a base64-encoded icon string.
    const comma = icon.indexOf(",");
    const payload = icon.startsWith("data:") && comma >= 0 ? icon.slice(comma + 1) : icon;
    const rawBytes = new util.Base64Helper().decodeSync(payload);
    png = await decodeBytesToPng(rawBytes, sizePx);
  } else {
    png = await decodeResourceIconToPng(context, icon, sizePx, errors);
  }

  if (png === null) {
    const res = icon as Resource;
    throw new Error(
      `Unable to decode file icon for utd=${utd} resource(id=${res.id}, bundle=${res.bundleName}, module=${res.moduleName}): ${errors.slice(0, 4).join("; ")}`,
    );
  }

  if (isDisposed() || !context.isActive() || context.isCancelled()) {
    throw new Error("get-file-icon was cancelled or its Ability was destroyed");
  }

  if (cache.size >= MAX_ICON_CACHE_ENTRIES) {
    const oldest = cache.keys().next().value as string | undefined;
    if (oldest !== undefined) {
      cache.delete(oldest);
    }
  }
  cache.set(cacheKey, png);
  return png;
}

function parseDialogOptions(payload: BridgeTypedValue): FileDialogOptions {
  const request = expectBridgeRequestType(
    payload,
    PLUGIN_ID,
    "file-dialog",
    DIALOG_OPTIONS_TYPE,
  ) as FileDialogOptions;
  if (
    request.parentWindowId != null &&
    (!Number.isSafeInteger(request.parentWindowId) || request.parentWindowId < 0)
  ) {
    throw new Error("file-dialog.parentWindowId must be a non-negative safe integer");
  }
  if (
    request.dialogType !== "open-file" &&
    request.dialogType !== "save-file" &&
    request.dialogType !== "open-folder" &&
    request.dialogType !== "open-mixed"
  ) {
    throw new Error(`file-dialog.dialogType '${request.dialogType}' is unsupported`);
  }
  if (!Array.isArray(request.filters)) {
    throw new Error("file-dialog.filters must be an array");
  }
  if (request.suggestedName != null) {
    if (
      typeof request.suggestedName !== "string" ||
      request.dialogType !== "save-file" ||
      request.suggestedName.trim().length === 0
    ) {
      throw new Error("file-dialog.suggestedName requires a save-file dialog and a non-empty name");
    }
  }
  return request;
}

function pickerSuffixFilters(filters: FileDialogFilter[]): string[] | undefined {
  const choices: string[] = [];
  for (const filter of filters) {
    const pattern = filter.pattern || "*";
    const name = (filter.name || "Files").split("|").join(" ");
    if (pattern === "*") {
      choices.push(`${name}|.*`);
      continue;
    }
    const suffixes: string[] = [];
    const parts = pattern.split(";");
    for (const part of parts) {
      const trimmed = part.trim();
      if (trimmed.length > 0) {
        suffixes.push(trimmed.startsWith(".") ? trimmed : `.${trimmed}`);
      }
    }
    if (suffixes.length > 0) {
      choices.push(`${name}|${suffixes.join(",")}`);
    }
  }
  return choices.length > 0 ? choices : undefined;
}

function pickerLocation(location: string | undefined | null): string | undefined {
  return location && location.indexOf("://") > 0 ? location : undefined;
}

function waitForParentWindow(
  manager: WindowManager,
  windowId: number,
  context: BridgeCallContext,
): Promise<void> {
  return new Promise<void>((resolve, reject): void => {
    let settled = false;
    let removeCancel: () => void = (): void => {};
    const finish = (error?: Error): void => {
      if (settled) {
        return;
      }
      settled = true;
      clearTimeout(timerId);
      removeCancel();
      if (error !== undefined) {
        reject(error);
      } else {
        resolve();
      }
    };
    const timerId = setTimeout((): void => {
      finish(
        new Error(
          `Timed out waiting ${PARENT_WINDOW_WAIT_TIMEOUT_MS}ms for parent window ${windowId}`,
        ),
      );
    }, PARENT_WINDOW_WAIT_TIMEOUT_MS);
    removeCancel = context.onCancel((): void => {
      finish(new Error("File dialog was cancelled before its parent window was ready"));
    });
    manager.waitForWindowCreation(windowId).then(
      (): void => finish(),
      (err: Error): void => finish(err instanceof Error ? err : new Error(String(err))),
    );
  });
}

async function showFileDialog(
  context: BridgeCallContext,
  options: FileDialogOptions,
  autoCreateEmptyFile: boolean,
): Promise<FileDialogResponse> {
  let documentPicker: picker.DocumentViewPicker;
  if (options.parentWindowId != null) {
    if (deviceInfo.sdkApiVersion < 13) {
      throw new Error("Window-owned file dialogs require API 13 or newer");
    }
    const manager = WindowManager.getInstance();
    const hostWindow = options.parentWindowId === 0 ? context.getWindow() : undefined;
    if (hostWindow === undefined) {
      await waitForParentWindow(manager, options.parentWindowId, context);
    }
    if (!context.isActive() || context.isCancelled()) {
      throw new Error("File dialog was cancelled before its parent window was ready");
    }
    const parent = hostWindow ?? manager.getWindow(options.parentWindowId);
    if (parent === undefined) {
      throw new Error(`File dialog parent window ${options.parentWindowId} no longer exists`);
    }
    const abilityContext = parent.getUIContext().getHostContext() as common.UIAbilityContext;
    if (deviceInfo.deviceType === "phone") {
      documentPicker = new picker.DocumentViewPicker(abilityContext);
    } else {
      documentPicker = new picker.DocumentViewPicker(abilityContext, parent);
    }
  } else {
    documentPicker = new picker.DocumentViewPicker(context.abilityContext);
  }
  const location = pickerLocation(options.defaultLocation);
  const suffixFilters = pickerSuffixFilters(options.filters || []);

  if (options.dialogType === "save-file") {
    const saveOptions = new picker.DocumentSaveOptions();
    if (deviceInfo.sdkApiVersion >= 23 && canIUse(SELECTED_FILTER_INDEX_SYSCAP)) {
      saveOptions.autoCreateEmptyFile = autoCreateEmptyFile;
    }
    saveOptions.defaultFilePathUri = location;
    if (options.suggestedName) {
      saveOptions.newFileNames = [options.suggestedName];
    }
    saveOptions.fileSuffixChoices = suffixFilters;
    const files = await documentPicker.save(saveOptions);
    let filter = -1;
    if (deviceInfo.sdkApiVersion >= 14 && canIUse(SELECTED_FILTER_INDEX_SYSCAP)) {
      filter = (documentPicker as DocumentViewPickerWithSelectedIndex).getSelectedIndex();
    }
    return new FileDialogResponse(files, filter);
  }

  const selectOptions = new picker.DocumentSelectOptions();
  selectOptions.defaultFilePathUri = location;
  selectOptions.maxSelectNumber = options.allowMany ? 500 : 1;
  selectOptions.fileSuffixFilters = suffixFilters;
  if (options.dialogType === "open-folder") {
    selectOptions.selectMode = picker.DocumentSelectMode.FOLDER;
    if (deviceInfo.sdkApiVersion < 26) {
      selectOptions.maxSelectNumber = 1;
    }
    selectOptions.fileSuffixFilters = undefined;
  } else if (options.dialogType === "open-mixed") {
    if (!canIUse(SELECTED_FILTER_INDEX_SYSCAP)) {
      throw new Error("This device does not support mixed file and folder selection");
    }
    selectOptions.selectMode = picker.DocumentSelectMode.MIXED;
  }
  if (
    options.dialogType !== "open-file" &&
    deviceInfo.sdkApiVersion >= 26 &&
    canIUse(SELECTED_FILTER_INDEX_SYSCAP)
  ) {
    (selectOptions as DocumentSelectOptionsWithMultipleFolders).allowsMulFolderSelection =
      options.allowMany;
  }
  return new FileDialogResponse(await documentPicker.select(selectOptions), -1);
}

export class FilesPlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ability"];
  private readonly autoCreateEmptyFile: boolean;
  private readonly provider: FilesPlatformProvider;
  private readonly iconCache: Map<string, Uint8Array> = new Map();
  private disposed: boolean = false;

  constructor(
    optionsOrAutoCreate?: boolean | FilesPluginOptions | FilesPlatformProvider,
    provider?: FilesPlatformProvider,
  ) {
    super();
    let autoCreate = true;
    let resolvedProvider: FilesPlatformProvider | undefined = provider;
    if (typeof optionsOrAutoCreate === "boolean") {
      autoCreate = optionsOrAutoCreate;
    } else if (optionsOrAutoCreate !== undefined) {
      if (isFilesPlatformProvider(optionsOrAutoCreate)) {
        resolvedProvider = optionsOrAutoCreate as FilesPlatformProvider;
      } else {
        const opts = optionsOrAutoCreate as FilesPluginOptions;
        if (opts.autoCreateEmptyFile !== undefined) {
          autoCreate = opts.autoCreateEmptyFile;
        }
        if (opts.provider !== undefined) {
          resolvedProvider = opts.provider;
        }
      }
    }
    this.autoCreateEmptyFile = autoCreate;
    this.provider = resolvedProvider ?? new UnsupportedFilesPlatformProvider();
  }

  override onDispose(): void {
    this.disposed = true;
    this.iconCache.clear();
  }

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (this.disposed || !context.isActive() || context.isCancelled()) {
      throw new Error("Files bridge session is no longer active");
    }

    if (action === "trash-item") {
      const req = expectBridgeRequestType(
        payload,
        this.id,
        action,
        TRASH_ITEM_REQUEST_TYPE,
      ) as TrashItemRequest;
      if (typeof req.path !== "string" || !req.path.trim()) {
        throw new Error("trash-item.path must not be empty");
      }
      const targetUri = req.path.includes("://") ? req.path : fileUri.getUriFromPath(req.path);
      const trashedUri = await this.provider.moveToTrash(
        context.abilityContext,
        targetUri,
        req.path,
      );
      if (!context.isActive() || context.isCancelled()) {
        throw new Error("trash-item was cancelled or its Ability was destroyed");
      }
      return { typeName: TRASH_ITEM_RESPONSE_TYPE, value: new TrashItemResponse(trashedUri) };
    }

    if (action === "get-file-icon") {
      const req = expectBridgeRequestType(
        payload,
        this.id,
        action,
        FILE_ICON_REQUEST_TYPE,
      ) as FileIconRequest;
      const sizePx = req.sizePx;
      if (!Number.isInteger(sizePx) || sizePx <= 0 || sizePx > 1024) {
        throw new Error("get-file-icon.sizePx must be 1..1024");
      }
      const png = await loadFileIconPng(
        context,
        this.provider,
        req,
        sizePx,
        this.iconCache,
        (): boolean => this.disposed,
      );
      if (!context.isActive() || context.isCancelled()) {
        throw new Error("get-file-icon was cancelled or its Ability was destroyed");
      }
      return { typeName: FILE_ICON_RESPONSE_TYPE, value: new FileIconResponse(png) };
    }

    if (action === "open-file") {
      const req = expectBridgeRequestType(
        payload,
        this.id,
        action,
        OPEN_FILE_REQUEST_TYPE,
      ) as OpenFileRequest;
      if (typeof req.uri !== "string" || !req.uri.startsWith("file://")) {
        throw new Error("open-file.uri must be a file:// URI");
      }
      const want: Want = {
        action: "ohos.want.action.viewData",
        uri: req.uri,
        flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION,
      };
      await context.abilityContext.startAbility(want);
      if (!context.isActive() || context.isCancelled()) {
        throw new Error("Ability was destroyed while the file was being opened");
      }
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "reveal-in-dir") {
      const req = expectBridgeRequestType(
        payload,
        this.id,
        action,
        REVEAL_IN_DIR_REQUEST_TYPE,
      ) as RevealInDirRequest;
      if (typeof req.path !== "string" || !req.path.trim()) {
        throw new Error("reveal-in-dir.path must be a non-empty string");
      }
      // Implicit viewData Want targeting the filemanager://openDirectory skill
      // (no vendor bundle/ability/module triple). Top-level `uri` selects the
      // system file manager's directory-open skill instead of unrelated empty-URI
      // viewData handlers, while the target folder itself is read from
      // parameters.fileUri + parameters.external_storage_uuid ("LOCAL").
      const want: Want = {
        action: "ohos.want.action.viewData",
        uri: "filemanager://openDirectory",
        parameters: {
          fileUri: mapToVirtualUri(req.path),
          external_storage_uuid: "LOCAL",
        },
      };
      try {
        await context.abilityContext.startAbility(want);
      } catch (error) {
        // 16000019: no ability matches the implicit Want; 16000001: resolved
        // ability does not exist; 801: capability not supported — report as
        // explicitly unsupported. 16000011 / 16200001: calling context does not
        // exist or has been released — report as a context failure.
        const err = error as BusinessError;
        const code = err?.code;
        if (code === 16000019) {
          throw new Error(
            "reveal-in-dir is unsupported on this system: no ability matches " +
              "the implicit filemanager://openDirectory viewData Want (16000019)",
          );
        }
        if (code === 16000001) {
          throw new Error(
            "reveal-in-dir is unsupported on this system: resolved file-manager " +
              "ability does not exist (16000001)",
          );
        }
        if (code === 801) {
          throw new Error(
            "reveal-in-dir is unsupported on this system: capability not supported (801)",
          );
        }
        if (code === 16000011 || code === 16200001) {
          throw new Error(
            `reveal-in-dir failed: the calling ability context is no longer valid (${code})`,
          );
        }
        throw new Error(`reveal-in-dir startAbility failed: ${String(error)}`);
      }
      if (!context.isActive() || context.isCancelled()) {
        throw new Error("Ability was destroyed while the directory was being revealed");
      }
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "file-dialog") {
      const options = parseDialogOptions(payload);
      let response: FileDialogResponse;
      try {
        response = await showFileDialog(context, options, this.autoCreateEmptyFile);
      } catch (error) {
        const detail = error as BusinessError;
        throw new Error(
          `file-dialog ${options.dialogType} failed (device=${deviceInfo.deviceType}, ` +
            `api=${deviceInfo.sdkApiVersion}, code=${detail.code ?? "unknown"}): ${detail.message}`,
        );
      }
      if (!context.isActive() || context.isCancelled()) {
        throw new Error("File dialog was cancelled or its Ability was destroyed");
      }
      return { typeName: DIALOG_RESPONSE_TYPE, value: response };
    }

    throw new Error(`Unsupported ${PLUGIN_ID} action '${action}'`);
  }
}
