import { describe, expect, it } from "@ohos/hypium";
import { DemoCheckState, permissionCheckState } from "../main/ets/model/DemoState";

export default function testsuite() {
  describe("PermissionLifecycle", () => {
    it("distinguishesGrantFromDenialAndUnexpectedStatus", 0, () => {
      expect(permissionCheckState(0)).assertEqual(DemoCheckState.Granted);
      expect(permissionCheckState(-1)).assertEqual(DemoCheckState.NotGranted);
      expect(permissionCheckState(1)).assertEqual(DemoCheckState.Failed);
    });
  });
}
