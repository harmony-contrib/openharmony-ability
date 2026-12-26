import { BusinessError } from "@ohos.base";
import { certificateManager } from "@kit.DeviceCertificateKit";
import { deviceInfo } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import {
  AsyncPluginBase,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
  DOMAIN,
  expectBridgeRequestType,
} from "@ohos-rs/ability";

const TAG = "CertificateManagerBridgePlugin";
const PLUGIN_ID = "ohos.certificate-manager";
const LIST_REQUEST_TYPE = "ohos.certificate-manager.ListUserTrustedCertificatesRequest";
const LIST_RESPONSE_TYPE = "ohos.certificate-manager.ListUserTrustedCertificatesResponse";

class UserTrustedCertificate {
  readonly uri: string;
  readonly certAlias: string;
  readonly state: boolean;
  readonly subjectName: string;

  constructor(certificate: certificateManager.CertAbstract) {
    this.uri = certificate.uri;
    this.certAlias = certificate.certAlias;
    this.state = certificate.state;
    this.subjectName = certificate.subjectName;
  }
}

class ListUserTrustedCertificatesResponse {
  readonly certificates: UserTrustedCertificate[];

  constructor(certificates: certificateManager.CertAbstract[]) {
    this.certificates = certificates.map((certificate) => new UserTrustedCertificate(certificate));
  }
}

function formatPlatformError(error: ESObject): string {
  const platformError = error as BusinessError;
  if (platformError && typeof platformError.code === "number") {
    return `${platformError.code}: ${platformError.message ?? "Certificate manager request failed"}`;
  }
  if (error instanceof Error) {
    return error.message;
  }
  return String(error);
}

export class CertificateManagerPlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = [];

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (!context.isActive()) {
      throw new Error("Certificate manager bridge session is no longer active");
    }
    if (action !== "list-user-trusted-certificates") {
      throw new Error(`Unsupported ohos.certificate-manager action '${action}'`);
    }
    expectBridgeRequestType(payload, PLUGIN_ID, action, LIST_REQUEST_TYPE);
    if (deviceInfo.sdkApiVersion < 12) {
      throw new Error("Listing user trusted certificates requires API 12 or newer");
    }

    try {
      const result = await certificateManager.getAllUserTrustedCertificates();
      if (!context.isActive()) {
        throw new Error("Certificate manager bridge session became inactive while listing");
      }
      // The platform resolves undefined when there are zero user root CA certificates.
      const certList = result === undefined ? [] : result.certList;
      if (!Array.isArray(certList)) {
        throw new Error("Certificate manager did not return a certificate list");
      }
      return {
        typeName: LIST_RESPONSE_TYPE,
        value: new ListUserTrustedCertificatesResponse(certList),
      };
    } catch (error) {
      const message = formatPlatformError(error);
      hilog.error(DOMAIN, TAG, "list user trusted certificates failed: %{public}s", message);
      throw new Error(message);
    }
  }
}
