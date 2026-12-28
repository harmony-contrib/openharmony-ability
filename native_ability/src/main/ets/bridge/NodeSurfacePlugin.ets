import {
  AsyncBridgePlugin,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
} from "../ability/type";
import { NODE_SURFACE_PLUGIN_ID } from "./BridgeValidator";

export interface NodeSurfaceOperations {
  createContainerNode(windowId?: number): number;
  rootHandleFor(windowId: number): number;
  appendChildByHandle(parentHandle: number, childHandle: number): void;
  mountIntoRoot(handle: number): void;
  disposeNode(handle: number): void;
}

interface NodeWindowRequest {
  windowId: number;
}

interface NodeAppendChildPayload {
  parentHandle: number;
  childHandle: number;
}

interface NodeMountIntoRootPayload {
  handle: number;
}

interface NodeDisposePayload {
  handle: number;
}

class NodeHandleResponse {
  readonly handle: number;

  constructor(handle: number) {
    this.handle = handle;
  }
}

class NodeAcknowledgement {
  readonly accepted: boolean;

  constructor(accepted: boolean) {
    this.accepted = accepted;
  }
}

/**
 * Built-in session-surface plugin installed by every BridgeHost before business plugins.
 * Exposes opaque FrameNode handles to Rust (`create-container`, `append-child`,
 * `mount-into-root`, `dispose`) so node trees compose without FrameNode crossing N-API.
 */
interface NodeEmptyPayload {}

export class NodeSurfacePlugin implements AsyncBridgePlugin {
  readonly id = NODE_SURFACE_PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ui-context"];
  readonly execution: "async" = "async";
  private readonly ops: NodeSurfaceOperations;

  constructor(ops: NodeSurfaceOperations) {
    this.ops = ops;
  }

  async invokeAsync(
    action: string,
    request: BridgeTypedValue,
    _context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (action === "create-container") {
      this.expectRequest<NodeEmptyPayload>(request, "ohos.node.CreateContainerRequest", action);
      return {
        typeName: "ohos.node.HandleResponse",
        value: new NodeHandleResponse(this.ops.createContainerNode()),
      };
    }
    if (action === "get-root" || action === "create-container-for") {
      const target = this.expectRequest<NodeWindowRequest>(
        request,
        "ohos.node.WindowRequest",
        action,
      );
      if (!Number.isSafeInteger(target.windowId) || target.windowId < 0) {
        throw new Error("Invalid ohos.node window ID");
      }
      const handle =
        action === "get-root"
          ? this.ops.rootHandleFor(target.windowId)
          : this.ops.createContainerNode(target.windowId);
      return { typeName: "ohos.node.HandleResponse", value: new NodeHandleResponse(handle) };
    }
    if (action === "append-child") {
      const payload = this.expectRequest<NodeAppendChildPayload>(
        request,
        "ohos.node.AppendChildRequest",
        action,
      );
      this.ops.appendChildByHandle(payload.parentHandle, payload.childHandle);
      return {
        typeName: "ohos.node.Acknowledgement",
        value: new NodeAcknowledgement(true),
      };
    }
    if (action === "mount-into-root") {
      const payload = this.expectRequest<NodeMountIntoRootPayload>(
        request,
        "ohos.node.MountIntoRootRequest",
        action,
      );
      this.ops.mountIntoRoot(payload.handle);
      return {
        typeName: "ohos.node.Acknowledgement",
        value: new NodeAcknowledgement(true),
      };
    }
    if (action === "dispose") {
      const payload = this.expectRequest<NodeDisposePayload>(
        request,
        "ohos.node.DisposeRequest",
        action,
      );
      this.ops.disposeNode(payload.handle);
      return {
        typeName: "ohos.node.Acknowledgement",
        value: new NodeAcknowledgement(true),
      };
    }
    throw new Error(`Unsupported ohos.node action '${action}'`);
  }

  private expectRequest<T>(request: BridgeTypedValue, typeName: string, action: string): T {
    if (
      request.typeName !== typeName ||
      request.value === null ||
      typeof request.value !== "object"
    ) {
      throw new Error(`ohos.node.${action} requires bridge type ${typeName}`);
    }
    return request.value as T;
  }
}
