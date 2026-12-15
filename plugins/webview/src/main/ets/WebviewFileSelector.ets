import common from "@ohos.app.ability.common";
import picker from "@ohos.file.picker";
import { UIContext, window } from "@kit.ArkUI";
import { deviceInfo } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { DOMAIN, WindowManager } from "@ohos-rs/ability";
import { WebviewPendingHandlers } from "./WebviewPendingHandlers";

const TAG = "WebviewFileSelector";
const FOLDER_SELECTION_SYSCAP = "SystemCapability.FileManagement.UserFileService.FolderSelection";
const MAX_PICKER_FILTERS = 100;

function isAcceptAllExcluded(param: FileSelectorParam): boolean {
  if (deviceInfo.sdkApiVersion < 23) {
    return false;
  }
  try {
    return param.isAcceptAllOptionExcluded();
  } catch {
    return false;
  }
}

function isValidFileSuffix(item: string): boolean {
  return (
    item.startsWith(".") &&
    item.length > 1 &&
    !item.includes("/") &&
    !item.includes(",") &&
    !item.includes("|") &&
    !item.includes("*")
  );
}

export interface FileSelectorAcceptableType {
  mimeType: string;
  acceptableType: Array<string>;
}

/**
 * Maps ArkWeb API 23+ `FileSelectorParam.getAcceptableFileTypes()` groups and
 * optional `getDescriptions()` labels into `DocumentSelectOptions.fileSuffixFilters`.
 * Returns `undefined` when any non-empty group contains an unmapped MIME/wildcard
 * entry without valid `.ext` suffixes so callers can fall back to ArkWeb's expanded
 * `getAcceptType()` list without silently dropping accepted MIME groups.
 */
export function buildFileSuffixFiltersFromGroups(
  groups: Array<Array<FileSelectorAcceptableType>> | undefined,
  descriptions: Array<string> | undefined,
  excludeAcceptAll: boolean,
): string[] | undefined {
  if (!groups || groups.length === 0) {
    return undefined;
  }
  const maxGroups = excludeAcceptAll ? MAX_PICKER_FILTERS : MAX_PICKER_FILTERS - 1;
  const filters: string[] = [];
  let lastDesc = "";
  let lastSuffixes: string[] = [];
  let lastSeen: Set<string> = new Set();
  let hasLastSlot = false;
  for (let i = 0; i < groups.length; i++) {
    const group = groups[i];
    if (!Array.isArray(group) || group.length === 0) {
      continue;
    }
    const seen: Set<string> = new Set();
    const suffixes: string[] = [];
    for (const entry of group) {
      if (!entry) {
        continue;
      }
      const mime = typeof entry.mimeType === "string" ? entry.mimeType.trim().toLowerCase() : "";
      if (mime === "*" || mime === "*/*") {
        return undefined;
      }
      const entrySuffixes: string[] = [];
      if (Array.isArray(entry.acceptableType)) {
        for (const raw of entry.acceptableType) {
          if (typeof raw !== "string") {
            continue;
          }
          const item = raw.trim().toLowerCase();
          if (item === "*" || item === "*/*" || item === ".*") {
            return undefined;
          }
          if (isValidFileSuffix(item)) {
            entrySuffixes.push(item);
            if (!seen.has(item)) {
              seen.add(item);
              suffixes.push(item);
            }
          }
        }
      }
      if (entrySuffixes.length === 0 && mime.length > 0) {
        return undefined;
      }
    }
    if (suffixes.length === 0) {
      continue;
    }
    if (filters.length < maxGroups - 1) {
      const rawDesc =
        descriptions && i < descriptions.length && typeof descriptions[i] === "string"
          ? descriptions[i]
          : "";
      const desc = rawDesc.replace(/\|/g, "").trim();
      const suffixList = suffixes.join(",");
      filters.push(desc.length > 0 ? `${desc}|${suffixList}` : suffixList);
    } else if (!hasLastSlot) {
      const rawDesc =
        descriptions && i < descriptions.length && typeof descriptions[i] === "string"
          ? descriptions[i]
          : "";
      lastDesc = rawDesc.replace(/\|/g, "").trim();
      lastSuffixes = suffixes;
      lastSeen = seen;
      hasLastSlot = true;
    } else {
      // Linearly merge overflow groups into the final slot so no allowed extension is lost.
      for (const s of suffixes) {
        if (!lastSeen.has(s)) {
          lastSeen.add(s);
          lastSuffixes.push(s);
        }
      }
    }
  }
  if (hasLastSlot) {
    const suffixList = lastSuffixes.join(",");
    filters.push(lastDesc.length > 0 ? `${lastDesc}|${suffixList}` : suffixList);
  }
  if (filters.length === 0) {
    return undefined;
  }
  if (!excludeAcceptAll) {
    filters.push(".*");
  }
  return filters;
}

function hasNonWildcardFilterConstraint(
  acceptTypes: Array<string> | undefined,
  acceptableFileTypes: Array<Array<FileSelectorAcceptableType>> | undefined,
): boolean {
  let hasConstraint = false;
  if (acceptableFileTypes && acceptableFileTypes.length > 0) {
    for (const group of acceptableFileTypes) {
      if (!Array.isArray(group)) {
        continue;
      }
      for (const entry of group) {
        if (!entry) {
          continue;
        }
        const mime = typeof entry.mimeType === "string" ? entry.mimeType.trim().toLowerCase() : "";
        if (mime === "*" || mime === "*/*") {
          return false;
        }
        if (mime.length > 0) {
          hasConstraint = true;
        }
        if (Array.isArray(entry.acceptableType)) {
          for (const raw of entry.acceptableType) {
            if (typeof raw !== "string") {
              continue;
            }
            const item = raw.trim().toLowerCase();
            if (item === "*" || item === "*/*" || item === ".*") {
              return false;
            }
            if (item.length > 0) {
              hasConstraint = true;
            }
          }
        }
      }
    }
  }
  if (acceptTypes && acceptTypes.length > 0) {
    for (const raw of acceptTypes) {
      if (typeof raw !== "string") {
        continue;
      }
      const item = raw.trim().toLowerCase();
      if (item === "*" || item === "*/*" || item === ".*") {
        return false;
      }
      if (item.length > 0) {
        hasConstraint = true;
      }
    }
  }
  return hasConstraint;
}

function getWindowManagerOrUndefined(): WindowManager | undefined {
  try {
    return WindowManager.getInstance();
  } catch {
    return undefined;
  }
}

function isTargetWindowDestroying(
  wm: WindowManager | undefined,
  hostWindow: window.Window | undefined,
  windowId: number,
): boolean {
  if (wm === undefined) {
    return false;
  }
  const hintId = windowId > 0 ? windowId : undefined;
  if (windowId > 0 && wm.isWindowDestroying(windowId)) {
    return true;
  }
  if (hostWindow !== undefined && wm.isWindowObjDestroying(hostWindow, hintId)) {
    return true;
  }
  return false;
}

function isApplicationCreatedSubWindow(
  wm: WindowManager | undefined,
  hostWindow: window.Window,
  windowId: number,
): boolean {
  if (wm !== undefined) {
    try {
      return !wm.isUIAbilityWindow(hostWindow, windowId > 0 ? windowId : undefined);
    } catch {}
  }
  return windowId > 0;
}

function resolveWindowHostContext(
  hostWindow: window.Window | undefined,
  uiContext: UIContext,
): common.UIAbilityContext | undefined {
  if (hostWindow !== undefined) {
    try {
      const ctx = hostWindow.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
      if (ctx !== undefined) {
        return ctx;
      }
    } catch {}
  }
  try {
    return uiContext.getHostContext() as common.UIAbilityContext | undefined;
  } catch {
    return undefined;
  }
}
// Maps ArkWeb's API 23+ `getAcceptableFileTypes()` groups (when available and
// non-empty) or expanded `FileSelectorParam.getAcceptType()` entries into
// `DocumentSelectOptions.fileSuffixFilters`. Returns `undefined` (show all files)
// when no filter was specified, when any wildcard (`*`, `*/*`, `.*`) is present,
// or when no valid `.ext` suffixes exist.
export function buildFileSuffixFilters(
  acceptTypes: Array<string> | undefined,
  excludeAcceptAll: boolean,
  acceptableFileTypes?: Array<Array<FileSelectorAcceptableType>>,
  descriptions?: Array<string>,
): string[] | undefined {
  const grouped = buildFileSuffixFiltersFromGroups(
    acceptableFileTypes,
    descriptions,
    excludeAcceptAll,
  );
  if (grouped !== undefined) {
    return grouped;
  }
  if (!acceptTypes || acceptTypes.length === 0) {
    return undefined;
  }
  const canAppendWildcard =
    (deviceInfo.deviceType === "2in1" || deviceInfo.sdkApiVersion >= 17) && !excludeAcceptAll;
  const seen: Set<string> = new Set();
  const suffixes: string[] = [];
  for (const raw of acceptTypes) {
    if (typeof raw !== "string") {
      continue;
    }
    const item = raw.trim().toLowerCase();
    if (item.length === 0) {
      continue;
    }
    if (item === "*" || item === "*/*" || item === ".*") {
      return undefined;
    }
    if (!item.startsWith(".") && item.includes("/")) {
      // Unexpanded MIME token: without a trailing ".*" wildcard option, a suffix-only
      // filter would exclude files matching this MIME type.
      if (!canAppendWildcard) {
        return undefined;
      }
      continue;
    }
    if (isValidFileSuffix(item) && !seen.has(item)) {
      seen.add(item);
      suffixes.push(item);
    }
  }
  if (suffixes.length === 0) {
    return undefined;
  }
  const filters: string[] = [suffixes.join(",")];
  if (canAppendWildcard) {
    filters.push(".*");
  }
  return filters;
}

export function handleWebviewFileSelector(
  uiContext: UIContext,
  fallbackAbilityContext: common.UIAbilityContext,
  getHostWindow: () => window.Window,
  windowId: number,
  pending: WebviewPendingHandlers,
  event: OnShowFileSelectorEvent,
): boolean {
  if (!event || !event.fileSelector || !event.result) {
    return false;
  }
  const param = event.fileSelector;
  const result = event.result;
  if (pending.isClosed()) {
    try {
      result.handleFileList([]);
    } catch {}
    return true;
  }

  const wm = getWindowManagerOrUndefined();
  let hostWindow: window.Window | undefined = undefined;
  try {
    hostWindow = getHostWindow();
  } catch {
    hostWindow = undefined;
  }

  const hostContext = resolveWindowHostContext(hostWindow, uiContext);
  const isSubWindow =
    hostWindow !== undefined ? isApplicationCreatedSubWindow(wm, hostWindow, windowId) : false;
  const requiresOwnedWindow = windowId > 0 || isSubWindow;

  if (
    hostWindow === undefined ||
    isTargetWindowDestroying(wm, hostWindow, windowId) ||
    (requiresOwnedWindow && hostContext === undefined)
  ) {
    hilog.warn(DOMAIN, TAG, "Skipping file selector for retiring window %{public}d", windowId);
    try {
      result.handleFileList([]);
    } catch {}
    return true;
  }
  const abilityContext: common.UIAbilityContext = requiresOwnedWindow
    ? hostContext!
    : (hostContext ?? fallbackAbilityContext);

  try {
    if (param.isCapture()) {
      return false;
    }
  } catch {
    return false;
  }

  let mode: FileSelectorMode;
  try {
    mode = param.getMode();
  } catch {
    return false;
  }

  if (
    mode !== FileSelectorMode.FileOpenMode &&
    mode !== FileSelectorMode.FileOpenMultipleMode &&
    mode !== FileSelectorMode.FileOpenFolderMode
  ) {
    return false;
  }
  if (mode === FileSelectorMode.FileOpenFolderMode && !canIUse(FOLDER_SELECTION_SYSCAP)) {
    return false;
  }

  const options = new picker.DocumentSelectOptions();
  if (mode === FileSelectorMode.FileOpenFolderMode) {
    options.selectMode = picker.DocumentSelectMode.FOLDER;
    if (deviceInfo.sdkApiVersion < 26) {
      options.maxSelectNumber = 1;
    }
  } else {
    if (canIUse(FOLDER_SELECTION_SYSCAP)) {
      options.selectMode = picker.DocumentSelectMode.FILE;
    }
    options.maxSelectNumber = mode === FileSelectorMode.FileOpenMultipleMode ? 500 : 1;
    let acceptableFileTypes: Array<Array<FileSelectorAcceptableType>> | undefined = undefined;
    let descriptions: Array<string> | undefined = undefined;
    if (deviceInfo.sdkApiVersion >= 23) {
      try {
        acceptableFileTypes = param.getAcceptableFileTypes();
      } catch {
        acceptableFileTypes = undefined;
      }
      try {
        descriptions = param.getDescriptions();
      } catch {
        descriptions = undefined;
      }
    }
    let acceptTypes: Array<string> | undefined = undefined;
    try {
      acceptTypes = param.getAcceptType();
    } catch {
      acceptTypes = undefined;
    }
    const excludeAcceptAll = isAcceptAllExcluded(param);
    const suffixFilters = buildFileSuffixFilters(
      acceptTypes,
      excludeAcceptAll,
      acceptableFileTypes,
      descriptions,
    );
    if (
      excludeAcceptAll &&
      suffixFilters === undefined &&
      hasNonWildcardFilterConstraint(acceptTypes, acceptableFileTypes)
    ) {
      // DocumentViewPicker only filters by suffix; defer unmapped MIME-only
      // requests with excludeAcceptAllOption to ArkWeb's built-in selector.
      return false;
    }
    options.fileSuffixFilters = suffixFilters;
  }

  let settled = false;
  let untrack: () => void = (): void => {};
  const settle = (uris: Array<string>): void => {
    if (settled) {
      return;
    }
    settled = true;
    untrack();
    try {
      result.handleFileList(uris);
    } catch {}
  };
  untrack = pending.trackFileSelector((): void => {
    settle([]);
  });

  const canRetryOnHostWindow = (): boolean => {
    let liveWindow: window.Window | undefined = undefined;
    try {
      liveWindow = getHostWindow();
    } catch {
      liveWindow = undefined;
    }
    if (liveWindow === undefined || liveWindow !== hostWindow) {
      return false;
    }
    const liveWm = getWindowManagerOrUndefined();
    if (isTargetWindowDestroying(liveWm, liveWindow, windowId)) {
      return false;
    }
    if (requiresOwnedWindow && resolveWindowHostContext(liveWindow, uiContext) === undefined) {
      return false;
    }
    return true;
  };

  const runSelect = (
    targetPicker: picker.DocumentViewPicker,
    allowFallbackRetry: boolean,
  ): void => {
    const fallbackOrSettle = (reason: string, errorText: string): void => {
      hilog.warn(DOMAIN, TAG, "%{public}s: %{public}s", reason, errorText);
      if (allowFallbackRetry && !settled && !pending.isClosed() && canRetryOnHostWindow()) {
        try {
          runSelect(new picker.DocumentViewPicker(abilityContext), false);
          return;
        } catch (retryError) {
          hilog.warn(
            DOMAIN,
            TAG,
            "Fallback DocumentViewPicker.select threw synchronously: %{public}s",
            String(retryError),
          );
        }
      }
      settle([]);
    };

    try {
      targetPicker
        .select(options)
        .then((uris: Array<string>): void => {
          settle(Array.isArray(uris) ? uris : []);
        })
        .catch((error: Error): void => {
          fallbackOrSettle("DocumentViewPicker.select failed", String(error));
        });
    } catch (error) {
      fallbackOrSettle("DocumentViewPicker.select threw synchronously", String(error));
    }
  };

  let usedWindowScoped = false;
  let documentPicker: picker.DocumentViewPicker | null = null;
  if (
    hostWindow !== undefined &&
    deviceInfo.sdkApiVersion >= 13 &&
    ((deviceInfo.deviceType === "phone" && isSubWindow) ||
      (deviceInfo.deviceType !== "phone" && deviceInfo.sdkApiVersion >= 19))
  ) {
    try {
      documentPicker = new picker.DocumentViewPicker(abilityContext, hostWindow);
      usedWindowScoped = true;
    } catch {
      documentPicker = null;
    }
  }
  if (documentPicker === null) {
    try {
      documentPicker = new picker.DocumentViewPicker(abilityContext);
    } catch (error) {
      hilog.warn(
        DOMAIN,
        TAG,
        "DocumentViewPicker constructor threw synchronously: %{public}s",
        String(error),
      );
      settle([]);
      return true;
    }
  }
  runSelect(documentPicker, usedWindowScoped);
  return true;
}
