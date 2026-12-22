import { describe, expect, it } from "@ohos/hypium";
import { image } from "@kit.ImageKit";
import { resolveStatusBarIcons } from "../main/ets/StatusBarUtils";

class StubPixelMap {
  readonly id: string;

  constructor(id: string) {
    this.id = id;
  }
}

function stubPixelMap(id: string): image.PixelMap {
  return new StubPixelMap(id) as object as image.PixelMap;
}

export default function statusbarIconsTest() {
  describe("statusbarIcons", () => {
    it("keepsDistinctVariantsWhenBothProvided", 0, () => {
      const white = stubPixelMap("white");
      const black = stubPixelMap("black");
      const icons = resolveStatusBarIcons(white, black);
      expect(icons !== undefined).assertTrue();
      expect(icons!.white === white).assertTrue();
      expect(icons!.black === black).assertTrue();
    });

    it("fillsBlackFromWhiteWhenOnlyWhiteProvided", 0, () => {
      const white = stubPixelMap("white");
      const icons = resolveStatusBarIcons(white, undefined);
      expect(icons !== undefined).assertTrue();
      expect(icons!.white === white).assertTrue();
      expect(icons!.black === white).assertTrue();
    });

    it("fillsWhiteFromBlackWhenOnlyBlackProvided", 0, () => {
      const black = stubPixelMap("black");
      const icons = resolveStatusBarIcons(undefined, black);
      expect(icons !== undefined).assertTrue();
      expect(icons!.white === black).assertTrue();
      expect(icons!.black === black).assertTrue();
    });

    it("returnsUndefinedWhenNeitherVariantProvided", 0, () => {
      expect(resolveStatusBarIcons(undefined, undefined)).assertUndefined();
    });
  });
}
