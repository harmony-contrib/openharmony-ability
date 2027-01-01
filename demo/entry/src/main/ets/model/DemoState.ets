import { abilityAccessCtrl } from "@kit.AbilityKit";
import { NodeContent } from "@kit.ArkUI";

export enum DemoCheckState {
  Idle = "idle",
  Running = "running",
  Passed = "passed",
  Failed = "failed",
  Granted = "granted",
  NotGranted = "not-granted",
}

export function permissionCheckState(status: number): DemoCheckState {
  if (status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
    return DemoCheckState.Granted;
  }
  if (status === abilityAccessCtrl.GrantStatus.PERMISSION_DENIED) {
    return DemoCheckState.NotGranted;
  }
  return DemoCheckState.Failed;
}

export function demoCheckStateOf(busyKey: string, key: string, result: string): DemoCheckState {
  if (busyKey === key) {
    return DemoCheckState.Running;
  }
  if (result === "") {
    return DemoCheckState.Idle;
  }
  if (result.startsWith("✗")) {
    return DemoCheckState.Failed;
  }
  return DemoCheckState.Passed;
}

// GridCol orders are non-negative. Reverse the numeric suffix without tracking a tab's last ID.
const MAX_GRID_ORDER = 0x7fffffff;

export function demoCardOrder(checkId: string, descending: boolean): number {
  const ordinal = Number(checkId.slice(checkId.lastIndexOf("-") + 1));
  if (!Number.isInteger(ordinal) || ordinal < 1 || ordinal > MAX_GRID_ORDER) {
    return MAX_GRID_ORDER;
  }
  return descending ? MAX_GRID_ORDER - ordinal : ordinal;
}

@Observed
export class BridgeDemoState {
  busyKey: string = "";
  loginResult: string = "";
  mainThreadResult: string = "";
  syncFromWorkerResult: string = "";
  faultInjectionResult: string = "";
  rawPayloadResult: string = "";
  profileResult: string = "";
  interceptEnabled: boolean = true;
  interceptResult: string = "";
  suiteRunning: boolean = false;
  suiteResult: string = "";

  stateOf(key: string, result: string): DemoCheckState {
    return demoCheckStateOf(this.busyKey, key, result);
  }

  clearResults(): void {
    this.busyKey = "";
    this.loginResult = "";
    this.mainThreadResult = "";
    this.syncFromWorkerResult = "";
    this.faultInjectionResult = "";
    this.rawPayloadResult = "";
    this.profileResult = "";
    this.interceptResult = "";
    this.suiteRunning = false;
    this.suiteResult = "";
  }
}

@Observed
export class WebViewDemoState {
  busyKey: string = "";
  activeTag: string = "demo_webview";
  visible: boolean = true;
  mounted: boolean = false;
  lifecycleResult: string = "";
  runtimeResult: string = "";
  nativeResult: string = "";
  subWindowResult: string = "";
  nativeWebviewContent: NodeContent | undefined = undefined;

  stateOf(key: string, result: string): DemoCheckState {
    return demoCheckStateOf(this.busyKey, key, result);
  }
}

@Observed
export class PlatformDemoState {
  busyKey: string = "";
  statusBarResult: string = "";
  permissionResult: string = "";
  permissionLifecycleState: DemoCheckState = DemoCheckState.Idle;
  permissionLifecycleResult: string = "";
  accessibilityResult: string = "";
  accessibilityStateResult: string = "";
  urlResult: string = "";
  audioResult: string = "";
  fileDialogResult: string = "";
  deepLinkResult: string = "";
  autostartResult: string = "";
  windowAvoidAreaResult: string = "";
  systemStateResult: string = "";
  batteryResult: string = "";
  huksResult: string = "";
  locationResult: string = "";
  locationSubscriptionResult: string = "";
  locationLifecycleResult: string = "";
  toastResult: string = "";
  certificateManagerResult: string = "";
  clipboardResult: string = "";
  notificationResult: string = "";
  windowGeometryResult: string = "";
  capabilityResult: string = "";
  navigationResult: string = "";
  promptResult: string = "";
  urlSchemeResult: string = "";
  colorModeResult: string = "";
  previousColorMode: number = -1;
  previousColorModeCaptured: boolean = false;

  stateOf(key: string, result: string): DemoCheckState {
    return demoCheckStateOf(this.busyKey, key, result);
  }
}

@Observed
export class ResourceDemoState {
  busyKey: string = "";
  resourceResult: string = "";

  stateOf(key: string, result: string): DemoCheckState {
    return demoCheckStateOf(this.busyKey, key, result);
  }
}
