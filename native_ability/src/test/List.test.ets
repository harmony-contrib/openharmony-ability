import localUnitTest from "./LocalUnit.test";
import keySynthesisTest from "./KeySynthesis.test";
import rectThrottleTest from "./RectThrottle.test";

export default function testsuite() {
  localUnitTest();
  keySynthesisTest();
  rectThrottleTest();
}
