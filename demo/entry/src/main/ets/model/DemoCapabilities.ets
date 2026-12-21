import { deviceInfo } from "@kit.BasicServicesKit";

export interface DemoCapabilityProbe {
  supported: boolean;
  basis: string;
}

/**
 * Side-effect-free gates for plugins whose platform surfaces are conditional.
 * These probes describe device and service prerequisites without invoking
 * unregistered plugins or opening external account, updater, menu, or tray UI.
 */
export function demoConditionalCapability(kind: string): DemoCapabilityProbe {
  const api = deviceInfo.sdkApiVersion;
  if (kind === "menu") {
    const supported =
      deviceInfo.deviceType === "2in1" && canIUse("SystemCapability.Window.SessionManager");
    return {
      supported,
      basis: `deviceType=${deviceInfo.deviceType}; SystemCapability.Window.SessionManager; API ${api}`,
    };
  }
  if (kind === "navigation") {
    const supported =
      deviceInfo.deviceType !== "2in1" && canIUse("SystemCapability.ArkUI.ArkUI.Full");
    return {
      supported,
      basis: `deviceType=${deviceInfo.deviceType}; SystemCapability.ArkUI.ArkUI.Full; API ${api}`,
    };
  }
  if (kind === "statusbar") {
    const syscap = "SystemCapability.PCService.StatusBarManager";
    return {
      supported: api >= 14 && canIUse(syscap),
      basis: `${syscap}; API ${api}`,
    };
  }
  if (kind === "account") {
    const syscap = "SystemCapability.AuthenticationServices.HuaweiID.Auth";
    return {
      supported: canIUse(syscap),
      basis: `${syscap}; Account Kit service must also be configured`,
    };
  }
  if (kind === "updater") {
    const syscap = "SystemCapability.AppGalleryService.Distribution.Update";
    return {
      supported: canIUse(syscap),
      basis: `${syscap}; AppGallery update service must also be configured`,
    };
  }
  return {
    supported: false,
    basis: `unknown capability probe '${kind}'; API ${api}`,
  };
}
