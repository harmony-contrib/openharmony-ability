import { describe, expect, it } from "@ohos/hypium";
import { demoCardOrder, DemoCheckState, permissionCheckState } from "../main/ets/model/DemoState";

export default function testsuite() {
  describe("PermissionLifecycle", () => {
    it("distinguishesGrantFromDenialAndUnexpectedStatus", 0, () => {
      expect(permissionCheckState(0)).assertEqual(DemoCheckState.Granted);
      expect(permissionCheckState(-1)).assertEqual(DemoCheckState.NotGranted);
      expect(permissionCheckState(1)).assertEqual(DemoCheckState.Failed);
    });
  });

  describe("DemoCardOrder", () => {
    it("usesTheNumericSuffixAcrossDigitBoundaries", 0, () => {
      expect(demoCardOrder("PLATFORM-09", false)).assertEqual(9);
      expect(
        demoCardOrder("PLATFORM-99", false) < demoCardOrder("PLATFORM-100", false),
      ).assertTrue();
      expect(demoCardOrder("PLATFORM-99", true) > demoCardOrder("PLATFORM-100", true)).assertTrue();
    });

    it("reversesNonAdjacentCardsWithoutNegativeGridOrders", 0, () => {
      const first = demoCardOrder("WEBVIEW-01", true);
      const last = demoCardOrder("WEBVIEW-04", true);
      expect(last >= 0 && last < first).assertTrue();
      expect(demoCardOrder("BRIDGE-07", true) < demoCardOrder("BRIDGE-02", true)).assertTrue();
    });

    it("keepsUnnumberedCardsLastInBothDirections", 0, () => {
      expect(demoCardOrder("OTHER", false) > demoCardOrder("PLATFORM-21", false)).assertTrue();
      expect(demoCardOrder("OTHER", true) > demoCardOrder("PLATFORM-01", true)).assertTrue();
    });
  });
}
