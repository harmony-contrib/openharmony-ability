import { FrameNode } from "@ohos.arkui.node";
import { UIContext } from "@ohos.arkui.UIContext";
import { hilog } from "@kit.PerformanceAnalysisKit";
import {
  BridgeAcknowledgement,
  BridgePluginContext,
  BridgeSurfaceRegion,
  WindowManager,
} from "@ohos-rs/ability";
import { ManagedWebview, WebviewEntry, wrapperViewportRegions } from "./WebviewBuilder";
import {
  NativeNodeReadyPayload,
  WebviewRegion,
  WebviewSetBoundsPayload,
  WebviewViewportRequest,
} from "./WebviewContracts";

export function resolveParentHandleWindowId(
  pluginContext: BridgePluginContext,
  parentHandle: number | null,
  requestedWindowId: number | null | undefined,
): number {
  const explicitWindowId =
    requestedWindowId !== undefined && requestedWindowId !== null ? requestedWindowId : undefined;
  if (parentHandle === null) {
    return explicitWindowId ?? 0;
  }
  const handleWindowId = pluginContext.getFrameNodeWindowId?.(parentHandle);
  if (handleWindowId !== undefined) {
    if (explicitWindowId !== undefined && explicitWindowId !== handleWindowId) {
      throw new Error(
        `WebView parentHandle '${parentHandle}' belongs to window ${handleWindowId}, not window ${explicitWindowId}`,
      );
    }
    return handleWindowId;
  }
  const targetWindowId = explicitWindowId ?? 0;
  pluginContext.getFrameNode(parentHandle, targetWindowId);
  return targetWindowId;
}

export function subscribeSubWindowRetirement(
  wm: WindowManager,
  windowId: number,
  onRetire: () => void,
): () => void {
  let retired = false;
  let unsubscribeWindow: () => void = (): void => {};
  let unsubscribeRoot: () => void = (): void => {};
  const disposeSubscription = (): void => {
    unsubscribeWindow();
    unsubscribeRoot();
    unsubscribeWindow = (): void => {};
    unsubscribeRoot = (): void => {};
  };
  const trigger = (): void => {
    if (retired) {
      return;
    }
    retired = true;
    disposeSubscription();
    onRetire();
  };
  unsubscribeWindow = wm.registerWindowCleanupCallback(windowId, trigger);
  unsubscribeRoot = wm.onRootDetached(windowId, trigger);
  return (): void => {
    retired = true;
    disposeSubscription();
  };
}

export function mountEntryNode(
  pluginContext: BridgePluginContext,
  entry: WebviewEntry,
  data: ManagedWebview,
  frameNode: FrameNode,
  nativeTarget: number | null,
  parentHandle: number | null,
  isSubWindow: boolean,
  windowId: number,
  wm: WindowManager | null,
  subRoot: FrameNode | undefined,
  builderUiCtx: UIContext,
): void {
  if (nativeTarget !== null) {
    data.nativeAttached = true;
    const receipt = pluginContext.invokeNativeSync(
      "native-node-ready",
      "ohos.node.NativeNodeReady",
      "ohos.node.Acknowledgement",
      new NativeNodeReadyPayload(nativeTarget, frameNode),
    ) as BridgeAcknowledgement;
    if (receipt?.accepted !== true) {
      throw new Error("Native attachment target rejected WebView");
    }
    entry.markNativeReady();
    return;
  }
  if (parentHandle !== null) {
    pluginContext.getFrameNode(parentHandle, windowId).appendChild(frameNode);
    return;
  }
  const containerNode = new FrameNode(builderUiCtx);
  containerNode.commonAttribute
    .width("100%")
    .height("100%")
    .hitTestBehavior(HitTestMode.None)
    .visibility(data.style.visible === false ? Visibility.Hidden : Visibility.Visible);
  containerNode.appendChild(frameNode);
  entry.containerNode = containerNode;
  data.containerPositioned = true;
  const disposeMounted = (): void => {
    try {
      containerNode.removeChild(frameNode);
    } catch {}
    try {
      frameNode.dispose();
    } catch {}
    try {
      containerNode.dispose();
    } catch {}
  };
  if (isSubWindow) {
    if (!subRoot) {
      throw new Error(`Component root is not registered for sub-window ${windowId}`);
    }
    const subUnderlay = data.underlay === true ? wm?.getUnderlayComponentRoot(windowId) : undefined;
    if (subUnderlay !== undefined) {
      subUnderlay.appendChild(containerNode);
      data.mountedUnderlay = true;
    } else {
      subRoot.appendChild(containerNode);
    }
  } else if (data.underlay === true) {
    pluginContext.appendUnderlayChild(data.mountKey, containerNode, disposeMounted);
    data.mountedUnderlay = true;
    data.mountedInPluginContext = true;
  } else {
    pluginContext.appendChild(data.mountKey, containerNode, disposeMounted);
    data.mountedInPluginContext = true;
  }
}

export function detachEntryNode(
  pluginContext: BridgePluginContext,
  entry: WebviewEntry,
  wid: number,
): void {
  const parentHandle = entry.data.mountParentHandle;
  const frameNode = entry.node.getFrameNode();
  const containerNode = entry.containerNode;
  entry.containerNode = null;
  const mountedNode = containerNode ?? frameNode;
  const disposeNodes = (): void => {
    if (containerNode !== null && frameNode !== null) {
      try {
        containerNode.removeChild(frameNode);
      } catch {}
    }
    try {
      frameNode?.dispose();
    } catch {}
    try {
      containerNode?.dispose();
    } catch {}
  };
  if (parentHandle !== null) {
    if (frameNode !== null) {
      try {
        pluginContext.getFrameNode(parentHandle, wid).removeChild(frameNode);
      } catch {}
      disposeNodes();
    }
  } else if (wid > 0) {
    if (mountedNode !== null) {
      const subParent = entry.data.mountedUnderlay
        ? WindowManager.getInstance().getUnderlayComponentRoot(wid)
        : WindowManager.getInstance().getComponentRoot(wid);
      try {
        subParent?.removeChild(mountedNode);
      } catch {}
      disposeNodes();
    }
  } else if (entry.data.mountedInPluginContext) {
    entry.data.mountedInPluginContext = false;
    if (entry.data.mountedUnderlay) {
      pluginContext.removeUnderlayChild(entry.data.mountKey);
    } else {
      pluginContext.removeChild(entry.data.mountKey);
    }
  } else {
    disposeNodes();
  }
}

function computeUnderlayExclusions(data: ManagedWebview): BridgeSurfaceRegion[] {
  if (
    data.mountedUnderlay !== true ||
    data.nativeTarget !== null ||
    data.mountParentHandle !== null ||
    data.style.visible === false
  ) {
    return [];
  }
  if (data.viewport !== undefined) {
    if (data.viewport.frame.width <= 0 || data.viewport.frame.height <= 0) {
      return [];
    }
    const fx = data.viewport.frame.x;
    const fy = data.viewport.frame.y;
    return data.viewport.inputRegions.map(
      (r: WebviewRegion): BridgeSurfaceRegion => ({
        x: fx + r.x,
        y: fy + r.y,
        width: r.width,
        height: r.height,
      }),
    );
  }
  const hasNonNumericStyle =
    typeof data.style.x === "string" ||
    typeof data.style.y === "string" ||
    typeof data.style.width !== "number" ||
    typeof data.style.height !== "number";
  if (!hasNonNumericStyle) {
    const x = (data.style.x as number | null | undefined) ?? 0;
    const y = (data.style.y as number | null | undefined) ?? 0;
    const width = data.style.width as number;
    const height = data.style.height as number;
    return width > 0 && height > 0 ? [{ x, y, width, height }] : [];
  }
  if (
    data.measuredBounds !== undefined &&
    data.measuredBounds.width > 0 &&
    data.measuredBounds.height > 0
  ) {
    return [
      {
        x: data.measuredBounds.x,
        y: data.measuredBounds.y,
        width: data.measuredBounds.width,
        height: data.measuredBounds.height,
      },
    ];
  }
  return [];
}

export function syncSurfaceHitExclusions(
  pluginContext: BridgePluginContext,
  entry: WebviewEntry,
): void {
  if (entry.data.mountedUnderlay !== true) {
    return;
  }
  const regions = computeUnderlayExclusions(entry.data);
  const wid = entry.data.windowId ?? 0;
  try {
    if (wid > 0) {
      WindowManager.getInstance().setWindowSurfaceHitExclusions(wid, entry.data.mountKey, regions);
    } else {
      pluginContext.setSurfaceHitExclusions(entry.data.mountKey, regions);
    }
  } catch {}
}

export function clearSurfaceHitExclusions(
  pluginContext: BridgePluginContext,
  entry: WebviewEntry,
): void {
  if (entry.data.mountedUnderlay !== true) {
    return;
  }
  const wid = entry.data.windowId ?? 0;
  try {
    if (wid > 0) {
      WindowManager.getInstance().clearWindowSurfaceHitExclusions(wid, entry.data.mountKey);
    } else {
      pluginContext.clearSurfaceHitExclusions(entry.data.mountKey);
    }
  } catch {}
}

export function applyViewportToEntry(
  pluginContext: BridgePluginContext,
  entry: WebviewEntry,
  request: WebviewViewportRequest,
): boolean {
  entry.data.viewport = request;
  if (entry.containerNode !== null) {
    entry.containerNode.commonAttribute
      .position({ x: request.frame.x, y: request.frame.y })
      .width(request.frame.width)
      .height(request.frame.height);
  }
  entry.node.update(entry.data);
  entry.data.geometryModifier.applyGeometry(0, 0, "100%", "100%");
  entry.data.geometryModifier.applyHitRegion(wrapperViewportRegions(entry.data));
  syncSurfaceHitExclusions(pluginContext, entry);
  return true;
}

export function applyBoundsToEntry(
  pluginContext: BridgePluginContext,
  entry: WebviewEntry,
  request: WebviewSetBoundsPayload,
): boolean {
  const applyX = typeof request.x === "number" && Number.isFinite(request.x);
  const applyY = typeof request.y === "number" && Number.isFinite(request.y);
  const applyWidth = typeof request.width === "number" && Number.isFinite(request.width);
  const applyHeight = typeof request.height === "number" && Number.isFinite(request.height);
  const xVal = applyX ? (request.x as number) : 0;
  const yVal = applyY ? (request.y as number) : 0;
  const widthVal = applyWidth ? (request.width as number) : 0;
  const heightVal = applyHeight ? (request.height as number) : 0;

  if (entry.data.viewport !== undefined) {
    const viewportContainer = entry.containerNode;
    if (viewportContainer === null) {
      hilog.warn(
        0x1999,
        "WebviewLayout",
        "setBounds ignored: webview %{public}s is viewport-managed on a foreign-tree mount",
        request.id,
      );
      return false;
    }
    const currentViewport = entry.data.viewport;
    const nextFrame: WebviewRegion = {
      x: applyX ? xVal : currentViewport.frame.x,
      y: applyY ? yVal : currentViewport.frame.y,
      width: applyWidth ? widthVal : currentViewport.frame.width,
      height: applyHeight ? heightVal : currentViewport.frame.height,
    };
    entry.data.viewport = {
      id: currentViewport.id,
      frame: nextFrame,
      clip: currentViewport.clip,
      inputRegions: currentViewport.inputRegions,
    };
    viewportContainer.commonAttribute
      .position({ x: nextFrame.x, y: nextFrame.y })
      .width(nextFrame.width)
      .height(nextFrame.height);
    entry.node.update(entry.data);
    entry.data.geometryModifier.applyHitRegion(wrapperViewportRegions(entry.data));
    syncSurfaceHitExclusions(pluginContext, entry);
    return true;
  }

  const style = entry.data.style;
  const effectiveX: number | string = applyX ? xVal : (style.x ?? 0);
  const effectiveY: number | string = applyY ? yVal : (style.y ?? 0);
  const effectiveWidth = applyWidth ? widthVal : (style.width ?? null);
  const effectiveHeight = applyHeight ? heightVal : (style.height ?? null);
  if (applyX) {
    style.x = xVal;
  }
  if (applyY) {
    style.y = yVal;
  }
  if (applyWidth) {
    style.width = widthVal;
  }
  if (applyHeight) {
    style.height = heightVal;
  }

  if (entry.data.measuredBounds !== undefined) {
    if (applyX) entry.data.measuredBounds.x = xVal;
    if (applyY) entry.data.measuredBounds.y = yVal;
    if (applyWidth) entry.data.measuredBounds.width = widthVal;
    if (applyHeight) entry.data.measuredBounds.height = heightVal;
  }
  entry.node.update(entry.data);
  syncSurfaceHitExclusions(pluginContext, entry);
  entry.data.geometryModifier.applyGeometry(
    applyX || applyY ? effectiveX : null,
    applyX || applyY ? effectiveY : null,
    effectiveWidth,
    effectiveHeight,
  );
  return true;
}
