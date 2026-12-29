import common from "@ohos.app.ability.common";
import { BusinessError } from "@ohos.base";
import deviceInfo from "@ohos.deviceInfo";
import { fileManagerService } from "@kit.FileManagerServiceKit";
import type { FileIconSource, FilesPlatformProvider } from "@ohos-rs/ability-plugin-files";

const FILE_MANAGER_SERVICE_SYSCAP = "SystemCapability.FileManagement.FileManagerService.Core";
const SANDBOX_MARKERS: ReadonlyArray<string> = ["/data/storage/", "/data/app/"];

function isSandboxPath(path: string): boolean {
  const lower = path.toLowerCase();
  for (const marker of SANDBOX_MARKERS) {
    if (lower.startsWith(marker) || lower.includes(marker)) {
      return true;
    }
  }
  return false;
}

export class HmsFilesProvider implements FilesPlatformProvider {
  async moveToTrash(
    _context: common.UIAbilityContext,
    targetUri: string,
    rawPath: string,
  ): Promise<string> {
    if (!canIUse(FILE_MANAGER_SERVICE_SYSCAP) || deviceInfo.sdkApiVersion < 17) {
      throw new Error("Unsupported: FileManagerService trash is unavailable on this device");
    }
    try {
      return await fileManagerService.deleteToTrash(targetUri);
    } catch (error) {
      const err = error as BusinessError;
      const detail =
        err && typeof err.code === "number" ? `${err.code}:${err.message ?? ""}` : String(error);
      if (isSandboxPath(rawPath) || isSandboxPath(targetUri)) {
        throw new Error(
          `FileManagerService deleteToTrash cannot move app-sandbox path (${rawPath}) to trash; ` +
            `only user-accessible public files are supported (${detail})`,
        );
      }
      if (error instanceof Error) {
        throw error;
      }
      throw new Error(detail);
    }
  }

  async getFileIcon(_context: common.UIAbilityContext, utd: string): Promise<FileIconSource> {
    if (!canIUse(FILE_MANAGER_SERVICE_SYSCAP) || deviceInfo.sdkApiVersion < 17) {
      throw new Error("Unsupported: FileManagerService file icon is unavailable on this device");
    }
    return await fileManagerService.getFileIcon(utd);
  }
}
