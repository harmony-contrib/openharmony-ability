import { demoWindowStage } from "../entryability/EntryAbility";
import { common, ConfigurationConstant } from "@kit.AbilityKit";
import { deviceInfo } from "@kit.BasicServicesKit";
import accessibility from "@ohos.accessibility";
import audio from "@ohos.multimedia.audio";
import {
  demoAnnounce,
  demoObserveMotion,
  demoStopMotion,
  demoSetStatusBar,
  playAudioDemo,
  demoRequestPermissionFromMainThread,
  demoPermissionStatus,
  demoPermissionRequest,
  demoPermissionRequestInSettings,
  demoOpenUrl,
  demoFileDialogOpen,
  demoFileDialogSave,
  demoDeepLinkInitialUri,
  demoDeepLinkLatestUri,
  demoAutostartEnabled,
  demoSetColorMode,
  demoAccessibilityFontScale,
  demoAccessibilityScreenReaderEnabled,
  demoAccessibilityTouchExploreEnabled,
  demoWindowAvoidArea,
  pauseAudioDemo,
  resumeAudioDemo,
  releaseAudioDemo,
  demoSystemThermalLevel,
  demoSystemDisplays,
  demoSystemAvailableArea,
  demoSystemBundleCodeDir,
  demoSystemNetworkStatus,
  demoSystemPowerStatus,
  demoBatteryStatus,
  demoHuksKeyLifecycle,
  demoShowToast,
  demoLocationSwitchStatus,
  demoLocationPermissionStatus,
  demoLocationRequestPermission,
  demoLocationStartSubscription,
  demoLocationLatestSnapshot,
  demoLocationStopSubscription,
  demoLocationLifecycleProbe,
  demoUserTrustedCertificates,
  demoClipboardWrite,
  demoClipboardRead,
  demoClipboardClear,
  demoNotificationShow,
  demoNotificationDismiss,
  demoWindowRects,
  demoNavigationShowTabs,
  demoNavigationSelectTab,
  demoNavigationCloseTabs,
  demoWindowPrompt,
  demoUrlCheckScheme,
} from "libdemo_native.so";
import { DemoButton } from "../components/DemoCard";
import { DemoGridItem as DemoCard } from "../components/DemoGridItem";
import { SectionIntro } from "../components/SectionIntro";
import { DemoSearchBar } from "../components/DemoSearchBar";
import { DemoCheckState, permissionCheckState, PlatformDemoState } from "../model/DemoState";
import { demoConditionalCapability } from "../model/DemoCapabilities";
@Component
export struct PlatformTab {
  @ObjectLink state: PlatformDemoState;

  async handleStatusBar(enabled: boolean, lightContent: boolean, background?: number) {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "status-bar";
    this.state.statusBarResult = "";
    try {
      if (demoWindowStage === null) {
        throw new Error("WindowStage is not ready");
      }
      const win = demoWindowStage.getMainWindowSync();
      const before = win.getWindowSystemBarProperties();
      await demoSetStatusBar({ windowId: 0, enabled, lightContent, background, animated: false });
      const after = win.getWindowSystemBarProperties();
      if (
        before.navigationBarColor !== after.navigationBarColor ||
        before.navigationBarContentColor !== after.navigationBarContentColor ||
        before.isNavigationBarLightIcon !== after.isNavigationBarLightIcon ||
        before.enableNavigationBarAnimation !== after.enableNavigationBarAnimation
      ) {
        throw new Error("Navigation-bar properties changed");
      }
      const expectedContent = lightContent ? "#ffffffff" : "#ff000000";
      if (after.statusBarContentColor?.toLowerCase() !== expectedContent) {
        throw new Error(`Unexpected status content: ${after.statusBarContentColor}`);
      }
      const expectedBackground =
        background === undefined
          ? before.statusBarColor?.toLowerCase()
          : `#${background.toString(16).padStart(8, "0")}`;
      if (after.statusBarColor?.toLowerCase() !== expectedBackground) {
        throw new Error(`Unexpected status background: ${after.statusBarColor}`);
      }
      this.state.statusBarResult = `✓ enabled=${enabled}, ${after.statusBarContentColor}, ${after.statusBarColor}; navigation preserved`;
      console.info(`[status-bar-acceptance] ${this.state.statusBarResult}`);
    } catch (error) {
      this.state.statusBarResult = `✗ ${String(error)}`;
      console.error(`[status-bar-acceptance] ${this.state.statusBarResult}`);
    } finally {
      this.state.busyKey = "";
    }
  }

  async handlePermissionDemo() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "permission";
    this.state.permissionResult = "";
    try {
      const result: number[] = await demoRequestPermissionFromMainThread();
      this.state.permissionResult =
        result.length === 0 ? "✓ already requested" : `✓ result codes=${result.join(",")}`;
    } catch (error) {
      this.state.permissionResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handlePermissionLifecycle(action: string) {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "permission-lifecycle";
    this.state.permissionLifecycleState = DemoCheckState.Running;
    this.state.permissionLifecycleResult = "";
    try {
      let status = await demoPermissionStatus();
      let state = permissionCheckState(status);
      let detail = "";
      if (action !== "status" && state === DemoCheckState.NotGranted) {
        const codes =
          action === "request"
            ? await demoPermissionRequest()
            : await demoPermissionRequestInSettings();
        detail = `${action} codes=${codes.join(",")} · `;
        status = await demoPermissionStatus();
        state = permissionCheckState(status);
      } else if (action !== "status" && state === DemoCheckState.Granted) {
        detail = `${action} skipped · `;
      }
      this.state.permissionLifecycleResult = `${detail}status=${status}`;
      this.state.permissionLifecycleState = state;
    } catch (error) {
      this.state.permissionLifecycleResult = error instanceof Error ? error.message : String(error);
      this.state.permissionLifecycleState = DemoCheckState.Failed;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleAccessibility(action: string) {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "accessibility";
    this.state.accessibilityResult = "";
    try {
      if (action === "announce") {
        await demoAnnounce("Native accessibility announcement");
        let serviceNote = "";
        try {
          if (!accessibility.isOpenAccessibilitySync()) {
            serviceNote =
              " (accessibility service is off; a screen reader must be active to speak it)";
          }
        } catch {
          // Accessibility state is advisory; keep the announcement result.
        }
        this.state.accessibilityResult = `✓ announcement sent${serviceNote}`;
      } else if (action === "observe") {
        await demoObserveMotion();
        this.state.accessibilityResult = "✓ reduced-motion observation started";
      } else {
        await demoStopMotion();
        this.state.accessibilityResult = "✓ reduced-motion observation stopped";
      }
    } catch (error) {
      this.state.accessibilityResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handlePlayAudio() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "audio";
    this.state.audioResult = "";
    try {
      await playAudioDemo();
      let ringerNote = "";
      try {
        const group = audio
          .getAudioManager()
          .getVolumeManager()
          .getVolumeGroupManagerSync(audio.DEFAULT_VOLUME_GROUP_ID);
        const ringerMode = group.getRingerModeSync();
        if (ringerMode === audio.AudioRingMode.RINGER_MODE_SILENT) {
          ringerNote = " (device ringer is silent; notification stream may be muted)";
        } else if (ringerMode === audio.AudioRingMode.RINGER_MODE_VIBRATE) {
          ringerNote = " (device ringer is on vibrate; notification volume may be suppressed)";
        }
      } catch {
        // Ringer state is advisory; the audio update result is still useful without it.
      }
      this.state.audioResult = `✓ audio update accepted; playback scheduled${ringerNote}`;
    } catch (error) {
      this.state.audioResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleAudioControl(action: string) {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "audio";
    this.state.audioResult = "";
    try {
      if (action === "pause") {
        await pauseAudioDemo();
        this.state.audioResult = "✓ audio pause update accepted";
      } else if (action === "resume") {
        await resumeAudioDemo();
        this.state.audioResult = "✓ audio replay update accepted";
      } else {
        await releaseAudioDemo();
        this.state.audioResult = "✓ audio release update accepted";
      }
    } catch (error) {
      this.state.audioResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleAccessibilityState(action: string) {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "accessibility-state";
    this.state.accessibilityStateResult = "";
    try {
      if (action === "font") {
        const scale = await demoAccessibilityFontScale();
        this.state.accessibilityStateResult = `✓ font scale=${scale}`;
      } else if (action === "screen-reader") {
        const enabled = await demoAccessibilityScreenReaderEnabled();
        this.state.accessibilityStateResult = `✓ screen reader enabled=${enabled}`;
      } else {
        const enabled = await demoAccessibilityTouchExploreEnabled();
        this.state.accessibilityStateResult = `✓ touch exploration enabled=${enabled}`;
      }
    } catch (error) {
      this.state.accessibilityStateResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleWindowAvoidArea(kind: number) {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "window-avoid-area";
    this.state.windowAvoidAreaResult = "";
    try {
      const area = await demoWindowAvoidArea(kind);
      const name = kind === 0 ? "system" : kind === 1 ? "keyboard" : "navigation";
      this.state.windowAvoidAreaResult = `✓ ${name} avoid-area: ${area}`;
    } catch (error) {
      this.state.windowAvoidAreaResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleSystemState(action: string) {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "system-state";
    this.state.systemStateResult = "";
    try {
      if (action === "thermal") {
        const level = await demoSystemThermalLevel();
        this.state.systemStateResult = `✓ thermal level=${level}`;
      } else if (action === "displays") {
        const displays = await demoSystemDisplays();
        this.state.systemStateResult = `✓ displays: ${displays}`;
      } else if (action === "area") {
        const area = await demoSystemAvailableArea();
        this.state.systemStateResult = `✓ available area: ${area}`;
      } else if (action === "code-dir") {
        const path = await demoSystemBundleCodeDir();
        this.state.systemStateResult = `✓ bundle code dir: ${path}`;
      } else if (action === "network") {
        const status = await demoSystemNetworkStatus();
        this.state.systemStateResult = `✓ network: ${status}`;
      } else {
        const status = await demoSystemPowerStatus();
        this.state.systemStateResult = `✓ power: ${status}`;
      }
    } catch (error) {
      this.state.systemStateResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleToast(withDuration: boolean) {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "toast";
    this.state.toastResult = "";
    try {
      if (withDuration) {
        await demoShowToast("Settings saved for 2 seconds", 2000);
      } else {
        await demoShowToast("Settings saved");
      }
      this.state.toastResult = "✓ call returned; check the screen";
    } catch (error) {
      this.state.toastResult = `✗ ${error instanceof Error ? error.message : String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleLocationSwitch() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "location-switch";
    this.state.locationResult = "";
    try {
      if (deviceInfo.sdkApiVersion < 13) {
        throw new Error(
          `LocationKit native binding requires API 13+ (current ${deviceInfo.sdkApiVersion})`,
        );
      }
      const result = await demoLocationSwitchStatus();
      this.state.locationResult = `✓ ${result}`;
    } catch (error) {
      this.state.locationResult = `✗ ${error instanceof Error ? error.message : String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleHuksKeyLifecycle() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "huks-lifecycle";
    this.state.huksResult = "";
    try {
      const result = await demoHuksKeyLifecycle();
      this.state.huksResult = `✓ ${result}`;
    } catch (error) {
      this.state.huksResult = `✗ ${error instanceof Error ? error.message : String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleLocationSubscription(action: string) {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "location-subscription";
    this.state.locationSubscriptionResult = "";
    try {
      if (deviceInfo.sdkApiVersion < 13) {
        throw new Error(
          `LocationKit subscription requires API 13+ (current ${deviceInfo.sdkApiVersion})`,
        );
      }
      if (action === "permission") {
        const codes = await demoLocationRequestPermission();
        const status = await demoLocationPermissionStatus();
        const detail = `permission codes=${codes.join(",")}; status=${status}`;
        this.state.locationSubscriptionResult = status === 0 ? `✓ ${detail}` : `✗ ${detail}`;
        return;
      }
      let result: string;
      if (action === "start") {
        result = await demoLocationStartSubscription();
      } else if (action === "snapshot") {
        result = await demoLocationLatestSnapshot();
      } else if (action === "stop") {
        result = await demoLocationStopSubscription();
      } else {
        throw new Error(`Unsupported location action '${action}'`);
      }
      this.state.locationSubscriptionResult = `✓ ${result}`;
    } catch (error) {
      this.state.locationSubscriptionResult = `✗ ${error instanceof Error ? error.message : String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleLocationLifecycleProbe() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "location-lifecycle";
    this.state.locationLifecycleResult = "";
    try {
      if (deviceInfo.sdkApiVersion < 13) {
        throw new Error(
          `LocationKit lifecycle probe requires API 13+ (current ${deviceInfo.sdkApiVersion})`,
        );
      }
      const result = await demoLocationLifecycleProbe();
      await new Promise<void>((resolve) => setTimeout(resolve, 2600));
      const afterStop = await demoLocationLatestSnapshot();
      if (afterStop !== "waiting for fix") {
        throw new Error(`post-stop snapshot was not cleared after 2.6s: ${afterStop}`);
      }
      this.state.locationLifecycleResult = `✓ ${result}; after_stop_wait=waiting`;
    } catch (error) {
      this.state.locationLifecycleResult = `✗ ${error instanceof Error ? error.message : String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleBatteryStatus() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "battery-status";
    this.state.batteryResult = "";
    try {
      const result = await demoBatteryStatus();
      this.state.batteryResult = `✓ ${result}`;
    } catch (error) {
      this.state.batteryResult = `✗ ${error instanceof Error ? error.message : String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleCertificateManager() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "certificate-manager";
    this.state.certificateManagerResult = "";
    try {
      const result = await demoUserTrustedCertificates();
      this.state.certificateManagerResult = `✓ list returned; ${result}`;
    } catch (error) {
      this.state.certificateManagerResult = `✗ ${error instanceof Error ? error.message : String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleClipboard(action: string) {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "clipboard";
    this.state.clipboardResult = "";
    try {
      if (action === "write") {
        await demoClipboardWrite();
        this.state.clipboardResult = "✓ clipboard write accepted";
      } else if (action === "read") {
        const text = await demoClipboardRead();
        this.state.clipboardResult =
          text === "" ? "✓ clipboard read: empty" : `✓ clipboard read: ${text}`;
      } else {
        await demoClipboardClear();
        this.state.clipboardResult = "✓ clipboard cleared";
      }
    } catch (error) {
      this.state.clipboardResult = `✗ clipboard ${action}: ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleNotification(action: string) {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "notification";
    this.state.notificationResult = "";
    try {
      if (action === "show") {
        const accepted = await demoNotificationShow();
        this.state.notificationResult = `✓ notification show accepted=${accepted}`;
      } else {
        const accepted = await demoNotificationDismiss();
        this.state.notificationResult = `✓ notification dismiss accepted=${accepted}`;
      }
    } catch (error) {
      this.state.notificationResult = `✗ notification ${action}: ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleWindowGeometry() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "window-geometry";
    this.state.windowGeometryResult = "";
    try {
      const rects = await demoWindowRects();
      this.state.windowGeometryResult = `✓ window rects: ${rects}`;
    } catch (error) {
      this.state.windowGeometryResult = `✗ window rects: ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  handleCapability(kind: string): void {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "capability";
    this.state.capabilityResult = "";
    const probe = demoConditionalCapability(kind);
    this.state.capabilityResult = `✓ capability ${kind}: supported=${probe.supported}; ${probe.basis}`;
    this.state.busyKey = "";
  }

  async handleNavigation(action: string) {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "navigation";
    this.state.navigationResult = "";
    try {
      if (action === "show") {
        await demoNavigationShowTabs();
        this.state.navigationResult = "✓ navigation tabs shown";
      } else if (action === "select") {
        await demoNavigationSelectTab();
        this.state.navigationResult = "✓ navigation tab selected";
      } else {
        await demoNavigationCloseTabs();
        this.state.navigationResult = "✓ navigation tabs closed";
      }
    } catch (error) {
      this.state.navigationResult = `✗ navigation ${action}: ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleWindowPrompt() {
    if (this.state.busyKey !== "") {
      return;
    }
    if (deviceInfo.sdkApiVersion < 19) {
      this.state.promptResult = `✗ show_prompt AlertDialog completion requires API 19+ (current ${deviceInfo.sdkApiVersion})`;
      return;
    }
    this.state.busyKey = "window-prompt";
    this.state.promptResult = "";
    try {
      const index = await demoWindowPrompt();
      this.state.promptResult = `✓ prompt button index=${index}`;
    } catch (error) {
      this.state.promptResult = `✗ prompt: ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleUrlScheme() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "url-scheme";
    this.state.urlSchemeResult = "";
    try {
      const scheme = await demoUrlCheckScheme();
      this.state.urlSchemeResult = `✓ URL scheme declared: ${scheme}`;
    } catch (error) {
      this.state.urlSchemeResult = `✗ URL scheme: ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleOpenUrl() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "url";
    this.state.urlResult = "";
    try {
      await demoOpenUrl();
      this.state.urlResult = "✓ opened via ohos.url / context.openLink";
    } catch (error) {
      this.state.urlResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleFileDialogOpen() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "files";
    this.state.fileDialogResult = "";
    try {
      const files = await demoFileDialogOpen();
      this.state.fileDialogResult =
        files.length > 0 ? `✓ selected ${files.length}: ${files[0]}` : "✓ cancelled";
    } catch (error) {
      this.state.fileDialogResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleFileDialogSave() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "files";
    this.state.fileDialogResult = "";
    try {
      const files = await demoFileDialogSave();
      this.state.fileDialogResult = files.length > 0 ? `✓ saved to ${files[0]}` : "✓ cancelled";
    } catch (error) {
      this.state.fileDialogResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleDeepLink(which: string) {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "deep-link";
    this.state.deepLinkResult = "";
    try {
      const uri =
        which === "initial" ? await demoDeepLinkInitialUri() : await demoDeepLinkLatestUri();
      this.state.deepLinkResult =
        uri === "" ? "✓ no URI delivered in this session" : `✓ ${which} URI: ${uri}`;
    } catch (error) {
      this.state.deepLinkResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleAutostartQuery() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "autostart";
    this.state.autostartResult = "";
    try {
      const enabled = await demoAutostartEnabled();
      this.state.autostartResult = enabled
        ? "✓ autostart reported enabled"
        : "✓ autostart reported false (disabled or unsupported on this device)";
    } catch (error) {
      this.state.autostartResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  private colorModeName(mode: number): string {
    if (mode === 0) {
      return "dark";
    }
    if (mode === 1) {
      return "light";
    }
    return "follow-system";
  }

  private currentColorMode(): number {
    if (demoWindowStage === null) {
      throw new Error("WindowStage is not ready");
    }
    const context = demoWindowStage.getMainWindowSync().getUIContext().getHostContext() as
      | common.UIAbilityContext
      | undefined;
    if (context === undefined) {
      throw new Error("Ability context is not ready");
    }
    const mode = context.config.colorMode;
    if (mode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK) {
      return 0;
    }
    if (mode === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT) {
      return 1;
    }
    return 2;
  }

  async handleColorMode(mode: number) {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "color-mode";
    this.state.colorModeResult = "";
    try {
      if (!this.state.previousColorModeCaptured) {
        this.state.previousColorMode = this.currentColorMode();
        this.state.previousColorModeCaptured = true;
      }
      await demoSetColorMode(mode);
      this.state.colorModeResult = `✓ color mode request: ${this.colorModeName(mode)}; restore target: ${this.colorModeName(this.state.previousColorMode)}`;
    } catch (error) {
      this.state.colorModeResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleRestoreColorMode() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "color-mode";
    this.state.colorModeResult = "";
    try {
      if (!this.state.previousColorModeCaptured) {
        this.state.colorModeResult = "✓ no color mode change to restore";
        return;
      }
      await demoSetColorMode(this.state.previousColorMode);
      this.state.colorModeResult = `✓ restored previous color mode: ${this.colorModeName(this.state.previousColorMode)}`;
      this.state.previousColorModeCaptured = false;
    } catch (error) {
      this.state.colorModeResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        DemoSearchBar()
        SectionIntro({
          kicker: "PLATFORM PLUGINS",
          title: $r("app.string.demo_platform_title"),
          description: $r("app.string.demo_platform_desc"),
        })
        GridRow({ columns: { sm: 1, md: 2, lg: 2 }, gutter: { x: 14, y: 14 } }) {
          DemoCard({
            checkId: "PLATFORM-01",
            reference:
              "Plugin: WindowBridgePlugin · Method: WindowClient::set_status_bar · API: ohos.window",
            eyebrow: "WINDOW · API 12",
            title: $r("app.string.demo_p1_title"),
            description: $r("app.string.demo_p1_desc"),
            verify: $r("app.string.demo_p1_verify"),
            statusText: this.state.statusBarResult,
            state: this.state.stateOf("status-bar", this.state.statusBarResult),
            buttons: [
              new DemoButton($r("app.string.demo_p1_action_dark"), (): void => {
                this.handleStatusBar(true, true, 0xff202020);
              }),
              new DemoButton($r("app.string.demo_p1_action_light"), (): void => {
                this.handleStatusBar(true, false, 0xffeeeeee);
              }),
              new DemoButton($r("app.string.demo_p1_action_hide"), (): void => {
                this.handleStatusBar(false, false);
              }),
              new DemoButton($r("app.string.demo_p1_action_transparent"), (): void => {
                this.handleStatusBar(true, true, 0x00000000);
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-02",
            reference:
              "Plugin: PermissionBridgePlugin · Method: request_permissions · API: ohos.permission.MICROPHONE",
            eyebrow: "PERMISSION",
            title: $r("app.string.demo_p2_title"),
            description: $r("app.string.demo_p2_desc"),
            verify: $r("app.string.demo_p2_verify"),
            statusText: this.state.permissionResult,
            state: this.state.stateOf("permission", this.state.permissionResult),
            buttons: [
              new DemoButton($r("app.string.demo_p2_action"), (): void => {
                this.handlePermissionDemo();
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-03",
            reference:
              "Plugin: AccessibilityBridgePlugin · Methods: send_event / observe_reduce_motion",
            eyebrow: "ACCESSIBILITY · API 23",
            title: $r("app.string.demo_p3_title"),
            description: $r("app.string.demo_p3_desc"),
            verify: $r("app.string.demo_p3_verify"),
            statusText: this.state.accessibilityResult,
            state: this.state.stateOf("accessibility", this.state.accessibilityResult),
            buttons: [
              new DemoButton($r("app.string.demo_p3_action_announce"), (): void => {
                this.handleAccessibility("announce");
              }),
              new DemoButton($r("app.string.demo_p3_action_observe"), (): void => {
                this.handleAccessibility("observe");
              }),
              new DemoButton($r("app.string.demo_p3_action_stop"), (): void => {
                this.handleAccessibility("stop");
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-04",
            reference: "Plugin: UrlBridgePlugin · Method: open-url · API: context.openLink",
            eyebrow: "URL",
            title: $r("app.string.demo_p4_title"),
            description: $r("app.string.demo_p4_desc"),
            verify: $r("app.string.demo_p4_verify"),
            statusText: this.state.urlResult,
            state: this.state.stateOf("url", this.state.urlResult),
            buttons: [
              new DemoButton($r("app.string.demo_p4_action"), (): void => {
                this.handleOpenUrl();
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-05",
            reference: "Plugin: AudioBridgePlugin · Method: AudioClient::update · API: AVPlayer",
            eyebrow: "AUDIO",
            title: $r("app.string.demo_p5_title"),
            description: $r("app.string.demo_p5_desc"),
            verify: $r("app.string.demo_p5_verify"),
            statusText: this.state.audioResult,
            state: this.state.stateOf("audio", this.state.audioResult),
            buttons: [
              new DemoButton($r("app.string.demo_p5_action"), (): void => {
                this.handlePlayAudio();
              }),
              new DemoButton($r("app.string.demo_p5_action_pause"), (): void => {
                this.handleAudioControl("pause");
              }),
              new DemoButton($r("app.string.demo_p5_action_resume"), (): void => {
                this.handleAudioControl("resume");
              }),
              new DemoButton($r("app.string.demo_p5_action_release"), (): void => {
                this.handleAudioControl("release");
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-06",
            reference: "Plugin: FilesBridgePlugin · Method: show_file_dialog · API: ohos.files",
            eyebrow: "FILES",
            title: $r("app.string.demo_p6_title"),
            description: $r("app.string.demo_p6_desc"),
            verify: $r("app.string.demo_p6_verify"),
            statusText: this.state.fileDialogResult,
            state: this.state.stateOf("files", this.state.fileDialogResult),
            buttons: [
              new DemoButton($r("app.string.demo_p6_action_open"), (): void => {
                this.handleFileDialogOpen();
              }),
              new DemoButton($r("app.string.demo_p6_action_save"), (): void => {
                this.handleFileDialogSave();
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-07",
            reference: "Plugin: DeepLinkBridgePlugin · Methods: get_initial_uri / get_latest_uri",
            eyebrow: "DEEP LINK",
            title: $r("app.string.demo_p7_title"),
            description: $r("app.string.demo_p7_desc"),
            verify: $r("app.string.demo_p7_verify"),
            statusText: this.state.deepLinkResult,
            state: this.state.stateOf("deep-link", this.state.deepLinkResult),
            buttons: [
              new DemoButton($r("app.string.demo_p7_action_initial"), (): void => {
                this.handleDeepLink("initial");
              }),
              new DemoButton($r("app.string.demo_p7_action_latest"), (): void => {
                this.handleDeepLink("latest");
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-08",
            reference: "Plugin: AutostartBridgePlugin · Method: AutostartClient::is_enabled",
            eyebrow: "AUTOSTART · API 21+",
            title: $r("app.string.demo_p8_title"),
            description: $r("app.string.demo_p8_desc"),
            verify: $r("app.string.demo_p8_verify"),
            statusText: this.state.autostartResult,
            state: this.state.stateOf("autostart", this.state.autostartResult),
            buttons: [
              new DemoButton($r("app.string.demo_p8_action"), (): void => {
                this.handleAutostartQuery();
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-09",
            reference:
              "Plugin: AppControlBridgePlugin · Method: AppControlClient::set_color_mode · API: applicationContext.setColorMode",
            eyebrow: "APP CONTROL · COLOR MODE",
            title: $r("app.string.demo_p9_title"),
            description: $r("app.string.demo_p9_desc"),
            verify: $r("app.string.demo_p9_verify"),
            statusText: this.state.colorModeResult,
            state: this.state.stateOf("color-mode", this.state.colorModeResult),
            buttons: [
              new DemoButton($r("app.string.demo_p9_action_dark"), (): void => {
                this.handleColorMode(0);
              }),
              new DemoButton($r("app.string.demo_p9_action_light"), (): void => {
                this.handleColorMode(1);
              }),
              new DemoButton($r("app.string.demo_p9_action_system"), (): void => {
                this.handleColorMode(2);
              }),
              new DemoButton($r("app.string.demo_p9_action_restore"), (): void => {
                this.handleRestoreColorMode();
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-10",
            reference:
              "Plugin: AccessibilityBridgePlugin · Methods: get_font_scale / is_open_accessibility / is_touch_explore_enabled",
            eyebrow: "ACCESSIBILITY STATE",
            title: $r("app.string.demo_p10_title"),
            description: $r("app.string.demo_p10_desc"),
            verify: $r("app.string.demo_p10_verify"),
            statusText: this.state.accessibilityStateResult,
            state: this.state.stateOf("accessibility-state", this.state.accessibilityStateResult),
            buttons: [
              new DemoButton($r("app.string.demo_p10_action_font"), (): void => {
                this.handleAccessibilityState("font");
              }),
              new DemoButton($r("app.string.demo_p10_action_screen_reader"), (): void => {
                this.handleAccessibilityState("screen-reader");
              }),
              new DemoButton($r("app.string.demo_p10_action_touch"), (): void => {
                this.handleAccessibilityState("touch");
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-11",
            reference:
              "Plugin: WindowBridgePlugin · Method: WindowClient::query_avoid_area · API: ohos.window",
            eyebrow: "AVOID AREA",
            title: $r("app.string.demo_p11_title"),
            description: $r("app.string.demo_p11_desc"),
            verify: $r("app.string.demo_p11_verify"),
            statusText: this.state.windowAvoidAreaResult,
            state: this.state.stateOf("window-avoid-area", this.state.windowAvoidAreaResult),
            buttons: [
              new DemoButton($r("app.string.demo_p11_action_system"), (): void => {
                this.handleWindowAvoidArea(0);
              }),
              new DemoButton($r("app.string.demo_p11_action_keyboard"), (): void => {
                this.handleWindowAvoidArea(1);
              }),
              new DemoButton($r("app.string.demo_p11_action_navigation"), (): void => {
                this.handleWindowAvoidArea(2);
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-12",
            reference:
              "Plugin: SystemStateBridgePlugin · Methods: thermal_level / displays / available_area / bundle_code_dir / network_status / power_status",
            eyebrow: "SYSTEM STATE",
            title: $r("app.string.demo_p12_title"),
            description: $r("app.string.demo_p12_desc"),
            verify: $r("app.string.demo_p12_verify"),
            statusText: this.state.systemStateResult,
            state: this.state.stateOf("system-state", this.state.systemStateResult),
            buttons: [
              new DemoButton($r("app.string.demo_p12_action_thermal"), (): void => {
                this.handleSystemState("thermal");
              }),
              new DemoButton($r("app.string.demo_p12_action_displays"), (): void => {
                this.handleSystemState("displays");
              }),
              new DemoButton($r("app.string.demo_p12_action_area"), (): void => {
                this.handleSystemState("area");
              }),
              new DemoButton($r("app.string.demo_p12_action_code_dir"), (): void => {
                this.handleSystemState("code-dir");
              }),
              new DemoButton($r("app.string.demo_p12_action_network"), (): void => {
                this.handleSystemState("network");
              }),
              new DemoButton($r("app.string.demo_p12_action_power"), (): void => {
                this.handleSystemState("power");
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-13",
            reference:
              "Plugin: ClipboardBridgePlugin · Methods: ClipboardClient::write_text / read_text / clear · API: OH_Pasteboard",
            eyebrow: "CLIPBOARD",
            title: $r("app.string.demo_p13_title"),
            description: $r("app.string.demo_p13_desc"),
            verify: $r("app.string.demo_p13_verify"),
            statusText: this.state.clipboardResult,
            state: this.state.stateOf("clipboard", this.state.clipboardResult),
            buttons: [
              new DemoButton($r("app.string.demo_p13_action_write"), (): void => {
                this.handleClipboard("write");
              }),
              new DemoButton($r("app.string.demo_p13_action_read"), (): void => {
                this.handleClipboard("read");
              }),
              new DemoButton($r("app.string.demo_p13_action_clear"), (): void => {
                this.handleClipboard("clear");
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-14",
            reference:
              "Plugin: NotificationBridgePlugin · Methods: NotificationClient::show / dismiss · API: ohos.notification",
            eyebrow: "NOTIFICATION",
            title: $r("app.string.demo_p14_title"),
            description: $r("app.string.demo_p14_desc"),
            verify: $r("app.string.demo_p14_verify"),
            statusText: this.state.notificationResult,
            state: this.state.stateOf("notification", this.state.notificationResult),
            buttons: [
              new DemoButton($r("app.string.demo_p14_action_show"), (): void => {
                this.handleNotification("show");
              }),
              new DemoButton($r("app.string.demo_p14_action_dismiss"), (): void => {
                this.handleNotification("dismiss");
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-15",
            reference:
              "Plugin: WindowBridgePlugin · Method: WindowClient::get_window_rects · API: ohos.window",
            eyebrow: "WINDOW · GEOMETRY",
            title: $r("app.string.demo_p15_title"),
            description: $r("app.string.demo_p15_desc"),
            verify: $r("app.string.demo_p15_verify"),
            statusText: this.state.windowGeometryResult,
            state: this.state.stateOf("window-geometry", this.state.windowGeometryResult),
            buttons: [
              new DemoButton($r("app.string.demo_p15_action"), (): void => {
                this.handleWindowGeometry();
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-16",
            reference:
              "Capability probe · canIUse / deviceInfo · gates for Menu / Navigation / Statusbar / Account / Updater",
            eyebrow: "CONDITIONAL CAPABILITIES",
            title: $r("app.string.demo_p16_title"),
            description: $r("app.string.demo_p16_desc"),
            verify: $r("app.string.demo_p16_verify"),
            statusText: this.state.capabilityResult,
            state: this.state.stateOf("capability", this.state.capabilityResult),
            buttons: [
              new DemoButton($r("app.string.demo_p16_action_menu"), (): void => {
                this.handleCapability("menu");
              }),
              new DemoButton($r("app.string.demo_p16_action_navigation"), (): void => {
                this.handleCapability("navigation");
              }),
              new DemoButton($r("app.string.demo_p16_action_statusbar"), (): void => {
                this.handleCapability("statusbar");
              }),
              new DemoButton($r("app.string.demo_p16_action_account"), (): void => {
                this.handleCapability("account");
              }),
              new DemoButton($r("app.string.demo_p16_action_updater"), (): void => {
                this.handleCapability("updater");
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-17",
            reference:
              "Plugin: NavigationBridgePlugin · Methods: set_tabs / select_tab / close_tabs · Window: 0",
            eyebrow: "NAVIGATION · TABS",
            title: $r("app.string.demo_p17_title"),
            description: $r("app.string.demo_p17_description"),
            verify: $r("app.string.demo_p17_verify"),
            statusText: this.state.navigationResult,
            state: this.state.stateOf("navigation", this.state.navigationResult),
            buttons: [
              new DemoButton($r("app.string.demo_p17_action_show"), (): void => {
                this.handleNavigation("show");
              }),
              new DemoButton($r("app.string.demo_p17_action_select"), (): void => {
                this.handleNavigation("select");
              }),
              new DemoButton($r("app.string.demo_p17_action_close"), (): void => {
                this.handleNavigation("close");
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-18",
            reference:
              "Plugin: WindowBridgePlugin · Method: WindowClient::show_prompt · Buttons: OK / Cancel · API 19+",
            eyebrow: "WINDOW · PROMPT · API 19+",
            title: $r("app.string.demo_p18_title"),
            description: $r("app.string.demo_p18_description"),
            verify: $r("app.string.demo_p18_verify"),
            statusText: this.state.promptResult,
            state: this.state.stateOf("window-prompt", this.state.promptResult),
            buttons: [
              new DemoButton($r("app.string.demo_p18_action_show"), (): void => {
                this.handleWindowPrompt();
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-19",
            reference:
              "Plugin: UrlBridgePlugin · Method: UrlClient::check_url_scheme · Scheme: ohos-ability-demo",
            eyebrow: "URL · CHECK SCHEME",
            title: $r("app.string.demo_p19_title"),
            description: $r("app.string.demo_p19_description"),
            verify: $r("app.string.demo_p19_verify"),
            statusText: this.state.urlSchemeResult,
            state: this.state.stateOf("url-scheme", this.state.urlSchemeResult),
            buttons: [
              new DemoButton($r("app.string.demo_p19_action_check"), (): void => {
                this.handleUrlScheme();
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-20",
            reference:
              "Plugin: PermissionBridgePlugin · Methods: check_status / request_permission / request_permission_in_settings · API: abilityAccessCtrl",
            eyebrow: "PERMISSION · LIFECYCLE",
            title: $r("app.string.demo_p20_title"),
            description: $r("app.string.demo_p20_description"),
            verify: $r("app.string.demo_p20_verify"),
            statusText: this.state.permissionLifecycleResult,
            state: this.state.permissionLifecycleState,
            buttons: [
              new DemoButton($r("app.string.demo_p20_action_status"), (): void => {
                this.handlePermissionLifecycle("status");
              }),
              new DemoButton($r("app.string.demo_p20_action_request"), (): void => {
                this.handlePermissionLifecycle("request");
              }),
              new DemoButton($r("app.string.demo_p20_action_settings"), (): void => {
                this.handlePermissionLifecycle("settings");
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-21",
            reference:
              "Plugin: SystemStateBridgePlugin · Method: SystemStateClient::battery_status · Source: batteryInfo",
            eyebrow: "SYSTEM STATE · BATTERY",
            title: $r("app.string.demo_p21_title"),
            description: $r("app.string.demo_p21_description"),
            verify: $r("app.string.demo_p21_verify"),
            statusText: this.state.batteryResult,
            state: this.state.stateOf("battery-status", this.state.batteryResult),
            buttons: [
              new DemoButton($r("app.string.demo_p21_action_refresh"), (): void => {
                this.handleBatteryStatus();
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-24",
            reference:
              "Plugin: CertificateManagerBridgePlugin · Method: CertificateManagerClient::list_user_trusted_certificates · API: certificateManager",
            eyebrow: "CERTIFICATE MANAGER · TRUSTED CA",
            title: $r("app.string.demo_p24_title"),
            description: $r("app.string.demo_p24_description"),
            verify: $r("app.string.demo_p24_verify"),
            statusText: this.state.certificateManagerResult,
            state: this.state.stateOf("certificate-manager", this.state.certificateManagerResult),
            buttons: [
              new DemoButton($r("app.string.demo_p24_action_list"), (): void => {
                this.handleCertificateManager();
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-23",
            reference:
              "Demo-local helper: show_toast → app.with_ui_context_for(0, …) → UIContext.getPromptAction().showToast",
            eyebrow: "TOAST · UICONTEXT",
            title: $r("app.string.demo_p23_title"),
            description: $r("app.string.demo_p23_description"),
            verify: $r("app.string.demo_p23_verify"),
            statusText: this.state.toastResult,
            state: this.state.stateOf("toast", this.state.toastResult),
            buttons: [
              new DemoButton($r("app.string.demo_p23_action_show"), (): void => {
                this.handleToast(false);
              }),
              new DemoButton($r("app.string.demo_p23_action_show_duration"), (): void => {
                this.handleToast(true);
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-26",
            reference:
              "Direct binding: ohos-location-binding 0.1.0 · is_locating_enabled · API 13+ · no permission",
            eyebrow: "LOCATION · SWITCH",
            title: $r("app.string.demo_p26_title"),
            description: $r("app.string.demo_p26_description"),
            verify: $r("app.string.demo_p26_verify"),
            statusText: this.state.locationResult,
            state: this.state.stateOf("location-switch", this.state.locationResult),
            buttons: [
              new DemoButton($r("app.string.demo_p26_action_check"), (): void => {
                this.handleLocationSwitch();
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-25",
            reference:
              "Direct binding: ohos-huks-binding 0.1.4 · HuksAlias / ParamSet · demo-local Rust, no bridge plugin",
            eyebrow: "HUKS · 原生密钥生命周期",
            title: $r("app.string.demo_p25_title"),
            description: $r("app.string.demo_p25_description"),
            verify: $r("app.string.demo_p25_verify"),
            statusText: this.state.huksResult,
            state: this.state.stateOf("huks-lifecycle", this.state.huksResult),
            buttons: [
              new DemoButton($r("app.string.demo_p25_action_run"), (): void => {
                this.handleHuksKeyLifecycle();
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-27",
            reference:
              "Direct binding: ohos-location-binding 0.1.0 · LocationRequestConfig / LocationSubscription · APPROXIMATELY_LOCATION user_grant",
            eyebrow: "LOCATION · SUBSCRIPTION",
            title: $r("app.string.demo_p27_title"),
            description: $r("app.string.demo_p27_description"),
            verify: $r("app.string.demo_p27_verify"),
            statusText: this.state.locationSubscriptionResult,
            state: this.state.stateOf(
              "location-subscription",
              this.state.locationSubscriptionResult,
            ),
            buttons: [
              new DemoButton($r("app.string.demo_p27_action_permission"), (): void => {
                this.handleLocationSubscription("permission");
              }),
              new DemoButton($r("app.string.demo_p27_action_start"), (): void => {
                this.handleLocationSubscription("start");
              }),
              new DemoButton($r("app.string.demo_p27_action_snapshot"), (): void => {
                this.handleLocationSubscription("snapshot");
              }),
              new DemoButton($r("app.string.demo_p27_action_stop"), (): void => {
                this.handleLocationSubscription("stop");
              }),
            ],
          })
          DemoCard({
            checkId: "PLATFORM-28",
            reference:
              "Direct binding: ohos-location-binding 0.1.0 · try_stop + snapshot generation · lifecycle state probe",
            eyebrow: "LOCATION · LIFECYCLE",
            title: $r("app.string.demo_p28_title"),
            description: $r("app.string.demo_p28_description"),
            verify: $r("app.string.demo_p28_verify"),
            statusText: this.state.locationLifecycleResult,
            state: this.state.stateOf("location-lifecycle", this.state.locationLifecycleResult),
            buttons: [
              new DemoButton($r("app.string.demo_p28_action_run"), (): void => {
                this.handleLocationLifecycleProbe();
              }),
            ],
          })
        }.width("100%")
      }
      .width("100%")
      .constraintSize({ minHeight: "100%" })
      .padding({ bottom: 20 })
    }
    .scrollable(ScrollDirection.Vertical)
    .scrollBar(BarState.Off)
    .width("100%")
    .height("100%");
  }
}
