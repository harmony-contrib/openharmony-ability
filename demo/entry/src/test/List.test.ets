import { describe, expect, it } from "@ohos/hypium";
import { DemoCheckState, orderCardIds, permissionCheckState } from "../main/ets/model/DemoState";

export default function testsuite() {
  describe("PermissionLifecycle", () => {
    it("distinguishesGrantFromDenialAndUnexpectedStatus", 0, () => {
      expect(permissionCheckState(0)).assertEqual(DemoCheckState.Granted);
      expect(permissionCheckState(-1)).assertEqual(DemoCheckState.NotGranted);
      expect(permissionCheckState(1)).assertEqual(DemoCheckState.Failed);
    });
  });

  describe("DemoCardOrder", () => {
    it("ordersCardIdsWithoutMutatingTheInput", 0, () => {
      const ids = ["PLATFORM-01", "PLATFORM-02", "PLATFORM-03"];
      expect(orderCardIds(ids, false).join(",")).assertEqual("PLATFORM-01,PLATFORM-02,PLATFORM-03");
      expect(orderCardIds(ids, true).join(",")).assertEqual("PLATFORM-03,PLATFORM-02,PLATFORM-01");
      expect(ids.join(",")).assertEqual("PLATFORM-01,PLATFORM-02,PLATFORM-03");
    });
  });
}
