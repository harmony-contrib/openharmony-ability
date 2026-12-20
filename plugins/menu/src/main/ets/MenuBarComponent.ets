import { FrameNode, window } from "@kit.ArkUI";
import { deviceInfo, systemDateTime } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { DOMAIN, menuKeyForWindow } from "@ohos-rs/ability";
import {
  AcceleratorMatcher,
  getAcceleratorMatcher,
  unregisterAcceleratorMatcher,
} from "./accelerator_matcher";
import {
  estimateMenuWidth,
  MenuIconCache,
  nativeIconColor,
  nativeIconResource,
} from "./MenuIconCache";
import { renderMenuItems } from "./MenuItemsView";
import { MenuItemData } from "./menu_types";
import { findMenubarItemByName, stripMnemonics } from "./mnemonic";
import {
  MenuDataCallback,
  notifyMenuWillOpen,
  registerMenuDataCallback,
  unregisterMenuDataCallback,
  menubarVisibilityTracker,
} from "./MenuWindowRegistry";
export {
  MenuDataCallback,
  getMenuClickHandler,
  setMenuClickHandler,
  unregisterMenuClickHandler,
  setMenuWillOpenHandler,
  getMenuBarRecoverFn,
  setMenuBarRecoverFn,
  unregisterMenuBarRecoverFn,
  registerMenuDataCallback,
  getMenuDataCallback,
  waitForMenuDataCallback,
  cancelMenuDataWaiters,
  unregisterMenuDataCallback,
  windowKeyForId,
  isMenubarVisible,
} from "./MenuWindowRegistry";
@Component
export struct MenuBarComponent {
  @Prop windowId: number = 0;
  @Prop menuKey: string = "";
  private menuCallback?: MenuDataCallback;
  private hostMenuKey: string = "";

  private registryKey(): string {
    return this.menuKey || this.hostMenuKey;
  }

  @Prop showMenuBar: boolean = true;
  /** Shared AcceleratorMatcher instance — the parent (this package's slot
   *  builder, see MenuPlugin.ets) passes the per-window registry instance from
   *  getAcceleratorMatcher(windowId), and this component rebuilds it in-place
   *  when menubar data changes. The key port (CoreMenuBarPort) reads matched
   *  items from the same instance.
   *  Regular property (not @Prop) to share the same reference with parent. */
  acceleratorMatcher: AcceleratorMatcher = new AcceleratorMatcher();

  // --- Callback-driven state (replaces @StorageProp, MW-5) ---
  @State menuShown: boolean = false;
  @State menuX: number = 0;
  @State menuY: number = 0;
  @State menubarVisible: boolean = true;

  // --- Local state ---
  @State private menuItems: MenuItemData[] = [];
  @State private menubarItems: MenuItemData[] = [];
  @State private activeDropdownId: string = "";
  @State private activeDropdownShown: boolean = false;
  @State private hoveredItemId: string = "";
  @State private popupRevision: number = 0;
  @State private menubarRevision: number = 0;
  @State private applicationMenu: boolean = false;
  @State private commandMenu: boolean = false;
  @State private applicationMenuName: string | undefined = undefined;

  private dismissedDropdownId: string = "";
  private dismissedDropdownAt: number = 0;
  private headingPressId: string = "";
  private headingPressAt: number = 0;
  private restoreFocusId: string | undefined = undefined;

  private readonly menubarIcons: MenuIconCache = new MenuIconCache();
  private readonly popupIcons: MenuIconCache = new MenuIconCache();
  private menubarItemAreas: Map<string, Area> = new Map();
  private dropdownMouseNodes: Map<string, FrameNode> = new Map();

  // --- Menu state updates ---

  private iconTempDir(): string | undefined {
    try {
      return this.getUIContext().getHostContext()?.tempDir;
    } catch {
      return undefined;
    }
  }

  private setPopupItems(items: MenuItemData[]): void {
    this.popupIcons.updateIcons(items, this.iconTempDir());
    this.menuItems = items;
    this.popupRevision++;
  }

  private setMenubarItems(items: MenuItemData[]): void {
    this.menubarIcons.updateIcons(items, this.iconTempDir());
    this.menubarItems = items.filter(
      (i: MenuItemData): boolean => i.type === "submenu" && !!i.text,
    );
    this.acceleratorMatcher.buildFromItems(items);
    this.menubarRevision++;
    const activeItem = this.getMenubarItem(this.activeDropdownId);
    if (!activeItem || activeItem.enabled === false) {
      this.activeDropdownShown = false;
      this.activeDropdownId = "";
    }
    // Revision keys rebuild popup contents while keeping its anchor mounted.
  }

  /**
   * Resolves a surface-matched 0x1a-alpha background color for PasteButton so it
   * blends into the active light/dark Menu card surface while satisfying
   * SecurityComponent's minimum alpha (>= 0x1a) and text contrast checks.
   */
  private pasteButtonBackgroundColor(): ResourceColor {
    try {
      const hostContext = this.getUIContext().getHostContext();
      if (hostContext) {
        const cardBg = hostContext.resourceManager.getColorSync(
          $r("sys.color.comp_background_primary").id,
        );
        return ((cardBg & 0x00ffffff) | 0x1a000000) >>> 0;
      }
    } catch (error) {
      hilog.warn(DOMAIN, "MenuBar", "Cannot resolve menu surface color: %{public}s", String(error));
    }
    return $r("sys.color.comp_background_tertiary");
  }

  private readonly handlePasteDismiss = (): void => {
    this.menuShown = false;
    this.activeDropdownShown = false;
  };

  private readonly handlePasteDenied = (): void => {
    try {
      this.getUIContext().getPromptAction().showToast({ message: "Clipboard access was denied" });
    } catch (error) {
      hilog.warn(DOMAIN, "MenuBar", "Cannot show paste error: %{public}s", String(error));
    }
  };

  private readonly handleKeyPreIme = (id?: string): boolean => this.isMenuClosing(id);

  private readonly renderNestedSubmenu = (pathIds: string[], menubarId?: string): void => {
    this.SubmenuContent(pathIds, menubarId);
  };

  private resolveSubmenuItems(pathIds: string[], menubarId?: string): MenuItemData[] {
    let current: MenuItemData[] =
      menubarId !== undefined
        ? (this.getMenubarItem(menubarId)?.submenuItems ?? [])
        : this.activeMenuContentItems();
    for (const id of pathIds) {
      current = current.find((item: MenuItemData): boolean => item.id === id)?.submenuItems ?? [];
    }
    return current;
  }

  private activeMenuContentItems(): MenuItemData[] {
    if (!this.applicationMenu) {
      return this.menuItems;
    }
    if (this.applicationMenuName === undefined) {
      return this.menubarItems;
    }
    return findMenubarItemByName(this.menubarItems, this.applicationMenuName)?.submenuItems ?? [];
  }

  @Builder
  SubmenuContent(pathIds: string[], menubarId?: string) {
    Menu() {
      renderMenuItems({
        items: this.resolveSubmenuItems(pathIds, menubarId),
        revision:
          menubarId !== undefined || this.applicationMenu
            ? this.menubarRevision
            : this.popupRevision,
        menubarId,
        parentPath: pathIds,
        windowId: this.windowId,
        registryKey: this.registryKey(),
        icons:
          menubarId !== undefined || this.applicationMenu ? this.menubarIcons : this.popupIcons,
        pasteBgColor: this.pasteButtonBackgroundColor(),
        onPasteDismiss: this.handlePasteDismiss,
        onPasteDenied: this.handlePasteDenied,
        onKeyPreIme: this.handleKeyPreIme,
        buildSubmenu: this.renderNestedSubmenu,
      })
    }
    .width(estimateMenuWidth(this.resolveSubmenuItems(pathIds, menubarId)))
    .onKeyPreIme((): boolean => this.handleKeyPreIme(menubarId));
  }

  @Builder
  MenuContent() {
    Menu() {
      // Object-literal reference passing keeps an already-open popup reactive.
      renderMenuItems({
        items: this.activeMenuContentItems(),
        revision: this.applicationMenu ? this.menubarRevision : this.popupRevision,
        parentPath: [],
        windowId: this.windowId,
        registryKey: this.registryKey(),
        icons: this.applicationMenu ? this.menubarIcons : this.popupIcons,
        pasteBgColor: this.pasteButtonBackgroundColor(),
        onPasteDismiss: this.handlePasteDismiss,
        onPasteDenied: this.handlePasteDenied,
        onKeyPreIme: this.handleKeyPreIme,
        buildSubmenu: this.renderNestedSubmenu,
      })
    }
    .width(estimateMenuWidth(this.activeMenuContentItems()))
    .id(`native-application-menu-${this.windowId}`)
    .focusable(true)
    .onKeyPreIme((): boolean => this.isMenuClosing());
  }

  @Builder
  MenuBarRow() {
    Scroll() {
      Row({ space: 2 }) {
        ForEach(
          this.menubarItems.map((item: MenuItemData): string => item.id),
          (itemId: string) => {
            Row() {
              if (
                this.getMenubarItem(itemId)?.icon instanceof Uint8Array &&
                (this.getMenubarItem(itemId)?.icon?.byteLength ?? 0) > 0 &&
                this.menubarIcons.has(itemId)
              ) {
                Image(this.menubarIcons.get(itemId))
                  .width(16)
                  .height(16)
                  .objectFit(ImageFit.Contain)
                  .margin({ right: 4 });
              } else if (nativeIconResource(this.getMenubarItem(itemId)?.nativeIcon ?? "")) {
                // Top-level nativeIcon: render as a system symbol, mirroring the
                // Image branch above (submenu icon and nativeIcon are mutually exclusive)
                SymbolGlyph(
                  nativeIconResource(this.getMenubarItem(itemId)?.nativeIcon ?? "") as Resource,
                )
                  .fontSize(16)
                  .fontColor([nativeIconColor(this.getMenubarItem(itemId)?.nativeIcon ?? "")])
                  .margin({ right: 4 });
              }
              Text(stripMnemonics(this.getMenubarItem(itemId)?.text ?? ""))
                .fontSize($r("sys.float.Body_M"))
                .fontColor($r("sys.color.font_primary"))
                .maxLines(1)
            }
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius($r("sys.float.corner_radius_level2"))
            .enabled(this.getMenubarItem(itemId)?.enabled ?? true)
            .opacity(
              (this.getMenubarItem(itemId)?.enabled ?? true)
                ? 1.0
                : $r("sys.float.interactive_disable"),
            )
            .backgroundColor(
              this.activeDropdownId === itemId
                ? $r("sys.color.interactive_pressed")
                : this.hoveredItemId === itemId
                  ? $r("sys.color.interactive_hover")
                  : Color.Transparent,
            )
            .onAreaChange((_oldArea: Area, area: Area): void => {
              this.menubarItemAreas.set(itemId, area);
            })
            .onTouch((event: TouchEvent): void => {
              if (event.type === TouchType.Down) {
                this.headingPressId = itemId;
                this.headingPressAt = event.timestamp;
              } else if (event.type === TouchType.Cancel) {
                this.headingPressId = "";
              }
            })
            .onMouse((event: MouseEvent): void => {
              if (event.action === MouseAction.Press) {
                this.headingPressId = itemId;
                this.headingPressAt = event.timestamp;
              }
            })
            .onClick((event: ClickEvent): void => {
              // Native dismissal can finish before its triggering press reaches the anchor.
              // Compare that press with dismissal so a later, separate press can still reopen.
              const pressedDuringDismissal =
                this.headingPressId === itemId &&
                this.headingPressAt > 0 &&
                this.headingPressAt <= this.dismissedDropdownAt &&
                (event.source === SourceType.Mouse || event.source === SourceType.TouchScreen);
              const dismissedByPress =
                pressedDuringDismissal && this.dismissedDropdownId === itemId;
              this.headingPressId = "";
              hilog.info(
                DOMAIN,
                "MenuBar",
                "dropdown onClick id=%{public}s prevShown=%{public}s prevActive=%{public}s",
                itemId,
                this.activeDropdownShown,
                this.activeDropdownId,
              );
              if (
                (this.activeDropdownShown && this.activeDropdownId === itemId) ||
                dismissedByPress
              ) {
                this.activeDropdownShown = false;
                this.activeDropdownId = "";
                return;
              }
              // Validation covers the whole menubar and requires the application's focus.
              // Switching an open menu must retain that snapshot while ArkUI owns focus.
              if (!this.activeDropdownShown && !pressedDuringDismissal) {
                notifyMenuWillOpen(this.windowId, this.registryKey());
              }
              this.activeDropdownId = itemId;
              this.activeDropdownShown = true;
            })
            .onHover((isHover: boolean): void => {
              if (isHover) {
                this.hoveredItemId = itemId;
                this.switchMenubarOnHover(itemId);
              } else if (this.hoveredItemId === itemId) {
                this.hoveredItemId = "";
              }
            })
            .bindMenu(
              this.activeDropdownShown && this.activeDropdownId === itemId,
              this.MenubarDropdownContent(itemId),
              {
                // Keep title dropdowns in their owning window to retain native content focus.
                showInSubWindow: false,
                transition: TransitionEffect.IDENTITY.animation({ duration: 0 }),
                aboutToAppear: (): void => this.observeDropdownMouse(itemId),
                onAppear: (): void => {
                  this.observeDropdownMouse(itemId);
                  this.focusDropdown(itemId);
                },
                aboutToDisappear: (): void => {
                  this.releaseDropdownMouse(itemId);
                  hilog.info(
                    DOMAIN,
                    "MenuBar",
                    "aboutToDisappear activeId=%{public}s",
                    this.activeDropdownId,
                  );
                  if (this.activeDropdownId === itemId) {
                    this.dismissedDropdownId = itemId;
                    this.dismissedDropdownAt = systemDateTime.getUptime(
                      systemDateTime.TimeType.ACTIVE,
                      true,
                    );
                    this.activeDropdownShown = false;
                  }
                },
                onDisappear: (): void => {
                  if (!this.activeDropdownShown && this.activeDropdownId === itemId) {
                    this.activeDropdownId = "";
                  }
                },
              },
            )
            .focusable(false);
          },
          (itemId: string): string => itemId,
        )
      }
      .padding({ left: 8, right: 8, top: 4, bottom: 4 })
      .constraintSize({ minHeight: 36 })
      .alignItems(VerticalAlign.Center)
    }
    .width("100%")
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .align(Alignment.Start)
    .backgroundColor($r("sys.color.container_modal_background"))
    .border({ width: { bottom: "1px" }, color: $r("sys.color.comp_divider") })
    .focusable(false);
  }

  private switchMenubarOnHover(itemId: string): void {
    const item = this.getMenubarItem(itemId);
    if (
      this.activeDropdownShown &&
      this.activeDropdownId !== itemId &&
      item &&
      item.enabled !== false
    ) {
      // Opening already validated the full menubar before native menu focus took over.
      this.activeDropdownId = itemId;
    }
  }

  private observeDropdownMouse(itemId: string): void {
    if (
      !this.activeDropdownShown ||
      this.activeDropdownId !== itemId ||
      this.dropdownMouseNodes.has(itemId)
    ) {
      return;
    }
    // The in-window menu wrapper covers the titles and intercepts their hover
    // events. Listen on this dropdown's own wrapper using the public node API;
    // its normal outside-click and keyboard dismissal remain in control.
    let node = this.getUIContext().getFrameNodeById(this.dropdownNodeId(itemId));
    while (node && node.getNodeType() !== "MenuWrapper") {
      node = node.getParent();
    }
    if (node) {
      node.commonEvent.setOnMouse((event: MouseEvent): void => this.handleDropdownMouse(event));
      this.dropdownMouseNodes.set(itemId, node);
    }
  }

  private releaseDropdownMouse(itemId: string): void {
    try {
      this.dropdownMouseNodes.get(itemId)?.commonEvent.setOnMouse(undefined);
    } catch (error) {
      hilog.warn(DOMAIN, "MenuBar", "release dropdown mouse failed: %{public}s", String(error));
    }
    this.dropdownMouseNodes.delete(itemId);
  }

  private dropdownNodeId(itemId: string): string {
    return `ability-menubar-${this.windowId}-${itemId}`;
  }

  private handleDropdownMouse(event: MouseEvent): void {
    if (event.action !== MouseAction.Move) {
      return;
    }
    for (const item of this.menubarItems) {
      const area = this.menubarItemAreas.get(item.id);
      if (
        area &&
        event.windowX >= Number(area.globalPosition.x) &&
        event.windowX < Number(area.globalPosition.x) + Number(area.width) &&
        event.windowY >= Number(area.globalPosition.y) &&
        event.windowY < Number(area.globalPosition.y) + Number(area.height)
      ) {
        this.switchMenubarOnHover(item.id);
        return;
      }
    }
  }

  @Builder
  MenubarDropdownContent(itemId: string) {
    Menu() {
      // Object-literal reference passing keeps an already-open popup reactive.
      renderMenuItems({
        items: this.getMenubarItem(itemId)?.submenuItems ?? [],
        revision: this.menubarRevision,
        menubarId: itemId,
        parentPath: [],
        windowId: this.windowId,
        registryKey: this.registryKey(),
        icons: this.menubarIcons,
        pasteBgColor: this.pasteButtonBackgroundColor(),
        onPasteDismiss: this.handlePasteDismiss,
        onPasteDenied: this.handlePasteDenied,
        onKeyPreIme: this.handleKeyPreIme,
        buildSubmenu: this.renderNestedSubmenu,
      })
    }
    .width(estimateMenuWidth(this.getMenubarItem(itemId)?.submenuItems ?? []))
    .id(this.dropdownNodeId(itemId))
    .focusable(true)
    .onKeyPreIme((): boolean => this.isMenuClosing(itemId));
  }

  private isMenuClosing(menubarId?: string): boolean {
    // ArkUI can deliver queued keys before removing a dismissed popup's focus.
    // Consume them before MenuItem handles Space/Enter; a click that initiated
    // dismissal must still reach its normal onClick callback.
    return menubarId === undefined
      ? !this.menuShown
      : !this.activeDropdownShown || this.activeDropdownId !== menubarId;
  }

  private restorePopupFocus(clearTarget: boolean): void {
    if (this.menuShown || this.restoreFocusId === undefined) {
      return;
    }
    const restoreFocusId = this.restoreFocusId;
    if (clearTarget) {
      this.restoreFocusId = undefined;
    }
    // Window activation arrives after queued keys. Restore the content's node
    // focus in the dismissal callback instead of waiting for that notification.
    try {
      this.getUIContext().getFocusController().requestFocus(restoreFocusId);
    } catch (error) {
      hilog.warn(DOMAIN, "MenuBar", "Cannot restore native menu focus: %{public}s", String(error));
    }
  }

  private focusDropdown(itemId: string): void {
    if (!this.activeDropdownShown || this.activeDropdownId !== itemId) {
      return;
    }
    // Wait for the native popup window to become focusable, including when
    // switching headings while the previous popup is still disappearing.
    try {
      this.getUIContext().getFocusController().requestFocus(this.dropdownNodeId(itemId));
    } catch (error) {
      hilog.warn(DOMAIN, "MenuBar", "Cannot focus native menu: %{public}s", String(error));
    }
  }

  private getMenubarItem(itemId: string): MenuItemData | null {
    for (const item of this.menubarItems) {
      if (item.id === itemId) {
        return item;
      }
    }
    return null;
  }

  // --- Lifecycle ---

  private showMenuPopup(x: number, y: number): void {
    this.restoreFocusId = undefined;
    this.applicationMenu = false;
    this.commandMenu = false;
    this.menuX = x;
    this.menuY = y;
    // Close first, then reopen to re-trigger bindMenu.
    this.menuShown = false;
    setTimeout((): void => {
      this.menuShown = true;
    }, 0);
  }

  aboutToAppear(): void {
    if (!this.menuKey) {
      // Direct embeddings and legacy builders still belong to their actual window.
      try {
        this.hostMenuKey = menuKeyForWindow(window.findWindow(this.getUIContext().getWindowName()));
      } catch {
        this.hostMenuKey = "";
      }
      if (this.hostMenuKey) {
        this.acceleratorMatcher = getAcceleratorMatcher(this.hostMenuKey);
      }
    }
    // Register callback for this window's menu data (MW-5)
    const windowKey = this.registryKey();
    if (!windowKey) {
      return;
    }
    menubarVisibilityTracker.set(windowKey, this.menubarVisible);
    this.menuCallback = {
      onMenubarItems: (items: MenuItemData[]): void => {
        this.setMenubarItems(items);
      },
      onMenubarVisible: (visible: boolean): void => {
        this.menubarVisible = visible;
        const currentKey = this.registryKey();
        if (currentKey) {
          menubarVisibilityTracker.set(currentKey, visible);
        }
      },
      onMenuPopupItems: (items: MenuItemData[], x: number, y: number): void => {
        this.setPopupItems(items);
        this.showMenuPopup(x, y);
      },
      onMenuShown: (shown: boolean): void => {
        this.menuShown = shown;
      },
      onMenuCommands: (
        items: MenuItemData[],
        x: number,
        y: number,
        restoreFocusId?: string,
      ): void => {
        this.restoreFocusId = restoreFocusId;
        this.applicationMenu = false;
        this.commandMenu = true;
        this.popupIcons.updateIcons(items, this.iconTempDir());
        this.menuItems = items;
        this.popupRevision++;
        this.menuX = x;
        this.menuY = y;
        this.menuShown = true;
      },
      onApplicationMenu: (
        menuName: string | undefined,
        x: number,
        y: number,
        restoreFocusId?: string,
      ): void => {
        if (
          this.menubarItems.length === 0 ||
          (menuName !== undefined &&
            findMenubarItemByName(this.menubarItems, menuName) === undefined)
        ) {
          throw new Error(`Application menu '${menuName ?? "all"}' is not available`);
        }
        notifyMenuWillOpen(this.windowId, this.registryKey());
        this.restoreFocusId = restoreFocusId;
        this.applicationMenu = true;
        this.commandMenu = false;
        this.applicationMenuName = menuName;
        this.menuX = x;
        this.menuY = y;
        this.menuShown = true;
      },
    };
    registerMenuDataCallback(windowKey, this.menuCallback);
  }

  aboutToDisappear(): void {
    this.restoreFocusId = undefined;
    for (const itemId of Array.from(this.dropdownMouseNodes.keys())) {
      this.releaseDropdownMouse(itemId);
    }
    this.menubarItemAreas.clear();
    // Unregister callback and handlers for this window
    const windowKey = this.registryKey();
    if (
      windowKey &&
      this.menuCallback &&
      unregisterMenuDataCallback(windowKey, this.menuCallback)
    ) {
      unregisterAcceleratorMatcher(windowKey);
      menubarVisibilityTracker.delete(windowKey);
    }
    this.menuCallback = undefined;
    this.menubarIcons.releaseAll();
    this.popupIcons.releaseAll();
  }

  private popupOptions(): ContextMenuOptions {
    return {
      // offset alone is adjusted by native placement and can snap to the origin after maximizing.
      anchorPosition: deviceInfo.sdkApiVersion >= 20 ? { x: this.menuX, y: this.menuY } : undefined,
      offset: deviceInfo.sdkApiVersion >= 20 ? undefined : { x: this.menuX, y: this.menuY },
      // Otherwise the dismissing press reaches the application's trigger and reopens the menu.
      modalMode:
        deviceInfo.sdkApiVersion >= 20
          ? this.applicationMenu || this.commandMenu
            ? ModalMode.TARGET_WINDOW
            : ModalMode.AUTO
          : undefined,
      transition: TransitionEffect.IDENTITY.animation({ duration: 0 }),
      onAppear: (): void => {
        if (!this.menuShown) {
          return;
        }
        try {
          this.getUIContext()
            .getFocusController()
            .requestFocus(`native-application-menu-${this.windowId}`);
        } catch (error) {
          hilog.warn(
            DOMAIN,
            "MenuBar",
            "Cannot focus native application menu: %{public}s",
            String(error),
          );
        }
      },
      aboutToDisappear: (): void => {
        this.menuShown = false;
        this.restorePopupFocus(false);
      },
      onDisappear: (): void => {
        this.restorePopupFocus(true);
      },
    };
  }

  private applicationPopupOptions(): MenuOptions {
    const options: MenuOptions = this.popupOptions();
    options.showInSubWindow = false;
    return options;
  }

  // --- Build ---

  build() {
    Column() {
      // Menubar row
      if (this.showMenuBar && this.menubarItems.length > 0 && this.menubarVisible) {
        this.MenuBarRow();
      }

      if (this.applicationMenu || this.commandMenu) {
        // These menus belong to the content window. A native context-menu
        // subwindow keeps receiving keys after its closing callback has run.
        Column()
          .width(1)
          .height(1)
          .position({ x: 0, y: 0 })
          .bindMenu(this.menuShown, this.MenuContent, this.applicationPopupOptions())
          .focusable(false);
      } else {
        // Cross-window context menus need bindContextMenu for reliable item clicks.
        Column()
          .width(1)
          .height(1)
          .position({ x: 0, y: 0 })
          .bindContextMenu(this.menuShown, this.MenuContent, this.popupOptions())
          .focusable(false);
      }
    }
    .width("100%")
    .height(this.showMenuBar && this.menubarVisible && this.menubarItems.length > 0 ? undefined : 0)
    .focusable(false);
  }
}
