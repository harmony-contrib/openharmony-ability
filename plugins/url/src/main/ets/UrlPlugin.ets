import {
  BridgeCallContext,
  BridgeTypedValue,
  AsyncPluginBase,
  BridgeContextRequirement,
} from "@ohos-rs/ability";
import { BusinessError } from "@kit.BasicServicesKit";
import Want from "@ohos.app.ability.Want";
import { bundleManager, wantConstant } from "@kit.AbilityKit";

const OPEN_REQUEST_TYPE = "ohos.url.OpenRequest";
const REVEAL_REQUEST_TYPE = "ohos.url.RevealRequest";
const OPEN_FILE_REQUEST_TYPE = "ohos.url.OpenFileRequest";
const OPEN_RESPONSE_TYPE = "ohos.url.OpenResponse";
const SCHEME_REQUEST_TYPE = "ohos.url.SchemeRequest";
const SCHEME_RESPONSE_TYPE = "ohos.url.SchemeResponse";

interface UrlOpenRequest {
  url: string;
}

interface UrlSchemeRequest {
  scheme: string;
}

class UrlSchemeResponse {
  readonly declared: boolean;

  constructor(declared: boolean) {
    this.declared = declared;
  }
}

interface UrlRevealRequest {
  path: string;
}

interface UrlOpenFileRequest {
  uri: string;
}

// Public-directory path forms an app may hold, all mapping into the
// file-manager virtual uri `file://docs/storage/Users/currentUser/<Virtual>`:
//  - /storage/media/100/local/files/<top>   (global real path, shell view)
//  - /storage/Users/currentUser/files/<top> (per-account hmdfs mount view)
//  - /storage/Users/currentUser/<Virtual>   (file-manager virtual form)
// None of these are stat-able from a normal app sandbox (not mounted /
// hmmac-restricted), so paths may arrive unvalidated from the Rust side —
// the file manager is the final arbiter of what it opens.
const PUBLIC_BASE_PREFIXES: ReadonlyArray<string> = [
  "/storage/media/100/local/files/",
  "/storage/users/currentuser/files/",
  "/storage/users/currentuser/",
];

// Real top-level directory name (lowercase) → file-manager virtual name.
// All 6 virtual names verified on 2in1 desktop (2026-08-28 device experiment via
// `aa start` + hilog setCurrentUri): FM accepts EXACTLY {Documents, Download,
// Desktop, Images, Videos, Music} — a fixed internal set unrelated to the real
// filesystem dir names. "Images" (not "Pictures") is the picture virtual name;
// "Music" (not "Audio") is the audio virtual name. Real dirs with no matching
// virtual name (Photo, Camera, Audios) fall through to the documented
// "no mapping" error below (honest rejection, never a silent wrong-folder open).
interface PublicDirEntry {
  realName: string;
  virtualName: string;
  verified: boolean;
}

const TOP_DIR_TO_VIRTUAL: ReadonlyArray<PublicDirEntry> = [
  { realName: "docs", virtualName: "Documents", verified: true },
  // "documents" is not a real fs dir (real name is "Docs"), but a user may type
  // it in the reveal path input; Documents is a valid virtual name, so accept it.
  { realName: "documents", virtualName: "Documents", verified: true },
  { realName: "desktop", virtualName: "Desktop", verified: true },
  { realName: "download", virtualName: "Download", verified: true },
  { realName: "pictures", virtualName: "Images", verified: true },
  { realName: "music", virtualName: "Music", verified: true },
  // Real "Audio"/"Audios" dirs map to the "Music" virtual name (Audio virtual
  // name is rejected by FM; "Music" opens the 音频 folder which holds audio).
  { realName: "audio", virtualName: "Music", verified: true },
  { realName: "audios", virtualName: "Music", verified: true },
  { realName: "videos", virtualName: "Videos", verified: true },
];

// App-sandbox path markers: the file manager can never open these (platform
// limitation), so they are rejected with a documented error instead of a
// silent fallback to the notepad handler.
const SANDBOX_MARKERS: ReadonlyArray<string> = ["/data/storage/", "/data/app/"];

class UrlOpenResponse {
  readonly accepted: boolean;

  constructor(accepted: boolean) {
    this.accepted = accepted;
  }
}

function parseOpenRequest(payload: BridgeTypedValue): UrlOpenRequest {
  if (payload.typeName !== OPEN_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.url.open-url requires bridge type ${OPEN_REQUEST_TYPE}`);
  }
  const request = payload.value as UrlOpenRequest;
  if (typeof request.url !== "string" || !/^[A-Za-z][A-Za-z0-9+.-]*:\S+$/.test(request.url)) {
    throw new Error("open-url.url must be an absolute URL with a scheme");
  }
  return request;
}

function parseRevealRequest(payload: BridgeTypedValue): UrlRevealRequest {
  if (payload.typeName !== REVEAL_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.url.reveal-in-dir requires bridge type ${REVEAL_REQUEST_TYPE}`);
  }
  const request = payload.value as UrlRevealRequest;
  if (typeof request.path !== "string" || !request.path.trim()) {
    throw new Error("reveal-in-dir.path must be a non-empty string");
  }
  return request;
}

function isSandboxPath(p: string): boolean {
  const lower = p.toLowerCase();
  for (const marker of SANDBOX_MARKERS) {
    if (lower.startsWith(marker) || lower.includes(marker)) {
      return true;
    }
  }
  return false;
}

/**
 * Maps a real filesystem parent-directory path to the file-manager Want uri:
 *   file://docs/storage/Users/currentUser/<virtualName>[/<subPath>]
 * Accepts the shell-real, hmdfs-mount, and virtual path forms (see
 * PUBLIC_BASE_PREFIXES). Sandbox paths and unmappable prefixes throw a
 * documented error (never a silent fallback to the notepad default handler).
 */
function mapToVirtualUri(realPath: string): string {
  const trimmedPath = realPath.replace(/\/+$/, "");
  const lower = trimmedPath.toLowerCase();

  if (isSandboxPath(realPath)) {
    throw new Error(
      `[reveal-in-dir] OHOS file manager cannot open app-sandbox paths (${realPath}). ` +
        `Reveal only works for public directories (e.g. /storage/media/100/local/files/Docs/...). ` +
        `This is a platform limitation.`,
    );
  }

  let base: string | undefined;
  for (const candidate of PUBLIC_BASE_PREFIXES) {
    if (lower === candidate.slice(0, -1) || lower.startsWith(candidate)) {
      base = candidate;
      break;
    }
  }
  if (!base) {
    throw new Error(
      `[reveal-in-dir] path is not under a mappable public directory (${realPath}). ` +
        `Mappable bases: ${PUBLIC_BASE_PREFIXES.join(", ")} followed by a known top-level ` +
        `directory (docs, desktop, download, pictures, music, videos). ` +
        `Only Docs→Documents is verified on 2in1 desktop; others are unverified.`,
    );
  }

  const topSegment = lower.slice(base.length).split("/")[0];
  let matched: PublicDirEntry | undefined;
  for (const entry of TOP_DIR_TO_VIRTUAL) {
    if (entry.realName === topSegment) {
      matched = entry;
      break;
    }
  }
  if (!matched) {
    throw new Error(
      `[reveal-in-dir] top-level directory "${topSegment}" has no file-manager virtual ` +
        `name mapping (${realPath}). Known top-level names: docs, desktop, download, ` +
        `pictures, music, videos. Only Docs→Documents is verified on 2in1 desktop.`,
    );
  }

  // The sub-path keeps the original casing; slice indices align because `lower`
  // differs from `trimmedPath` only by case.
  const subPath = trimmedPath.slice(base.length + topSegment.length).replace(/^\/+/, "");
  return subPath.length > 0
    ? `file://docs/storage/Users/currentUser/${matched.virtualName}/${subPath}`
    : `file://docs/storage/Users/currentUser/${matched.virtualName}`;
}

export class UrlPlugin extends AsyncPluginBase {
  readonly id = "ohos.url";
  readonly requires: BridgeContextRequirement[] = ["ability"];

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (action === "check-scheme") {
      if (payload.typeName !== SCHEME_REQUEST_TYPE || typeof payload.value !== "object") {
        throw new Error(`ohos.url.check-scheme requires bridge type ${SCHEME_REQUEST_TYPE}`);
      }
      const request = payload.value as UrlSchemeRequest;
      if (typeof request.scheme !== "string" || !/^[A-Za-z][A-Za-z0-9+.-]*$/.test(request.scheme)) {
        throw new Error("check-scheme.scheme must be a URL scheme name");
      }
      const flags =
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_HAP_MODULE |
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_ABILITY |
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_SKILL;
      const bundle = await bundleManager.getBundleInfoForSelf(flags);
      if (!context.isActive()) {
        throw new Error("Ability was destroyed while checking its URL schemes");
      }
      const abilityName = context.abilityContext.abilityInfo.name;
      const scheme = request.scheme.toLowerCase();
      const declared = (bundle.hapModulesInfo ?? []).some((module) =>
        (module.abilitiesInfo ?? []).some(
          (ability) =>
            ability.name === abilityName &&
            (ability.skills ?? []).some(
              (skill) =>
                (skill.actions ?? []).includes("ohos.want.action.viewData") &&
                (skill.uris ?? []).some((uri) => (uri.scheme ?? "").toLowerCase() === scheme),
            ),
        ),
      );
      return { typeName: SCHEME_RESPONSE_TYPE, value: new UrlSchemeResponse(declared) };
    }

    if (action === "open-file") {
      if (payload.typeName !== OPEN_FILE_REQUEST_TYPE || typeof payload.value !== "object") {
        throw new Error(`ohos.url.open-file requires bridge type ${OPEN_FILE_REQUEST_TYPE}`);
      }
      const request = payload.value as UrlOpenFileRequest;
      if (typeof request.uri !== "string" || !request.uri.startsWith("file://")) {
        throw new Error("open-file.uri must be a file:// URI");
      }
      const want: Want = {
        action: "ohos.want.action.viewData",
        uri: request.uri,
        flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION,
      };
      await context.abilityContext.startAbility(want);
      if (!context.isActive()) {
        throw new Error("Ability was destroyed while the file was being opened");
      }
      return { typeName: OPEN_RESPONSE_TYPE, value: new UrlOpenResponse(true) };
    }

    if (action === "open-url") {
      const request = parseOpenRequest(payload);
      try {
        await context.abilityContext.openLink(request.url);
      } catch (error) {
        throw new Error(`openLink failed: ${String(error)}`);
      }
      if (!context.isActive()) {
        throw new Error("Ability was destroyed while the URL was being opened");
      }
      return { typeName: OPEN_RESPONSE_TYPE, value: new UrlOpenResponse(true) };
    }

    if (action === "reveal-in-dir") {
      const request = parseRevealRequest(payload);
      // Map the real filesystem parent path to the file-manager virtual uri and
      // start an IMPLICIT Want (issue Eulogizethesun/tauri#223). The pre-#223
      // form pinned the dispatch to one vendor package with an explicit triple
      // (com.huawei.hmos.filemanager / MainAbility / module "pc"), so any
      // non-Huawei environment or package rename failed outright — picking a
      // bundle by name was the implementer's choice, not a system contract. The
      // implicit form (action "ohos.want.action.viewData") lets whichever file
      // manager on the system declares matching skills handle the want, and an
      // unmatched system now fails LOUDLY: startAbility throws 16000019, which
      // the catch below rethrows as an explicit unsupported error.
      //
      // Honest history (2026-08-28 2in1 device experiment): a bare
      // viewData+file:// want WITHOUT the parameter contract matched only
      // archive utd types and silently fell back to the notepad handler — that
      // observation is why the explicit triple existed. #223 trades that risk
      // for vendor neutrality: the parameters contract below is retained (it is
      // what steers the FM to the target folder), the vendor triple is not.
      // Whether a given system's FM skills actually match this implicit want is
      // verified by bm dump in the device round (pending); until then the
      // fallback/unsupported behavior is disclosed, never silent.
      //
      // Sandbox/unmappable-prefix paths throw before startAbility, so they can
      // never fall through to a wrong handler. No fallback candidate list is
      // attempted (issue #223: 查不到系统通用 reveal 能力 → 明确报不支持).
      // The OHOS SDK (checked against 6.1.1 / API 24) exposes no system-generic
      // "reveal in folder" API — the HMS filePreview kit is content preview only.
      //
      // ⚠️ Want parameter placement (2026-08-28 device experiment): FM reads the
      // target from `want.parameters.fileUri` + `want.parameters.external_storage_uuid`,
      // NOT from `want.uri` (top-level `uri` is ignored → FM defaults to home).
      // `external_storage_uuid = "LOCAL"` is the local disk id (verified via FM
      // diskNameArray; cloud = "cloud").
      //
      // Action uses the raw string literal: the wantConstant.Action constants
      // are deprecated since API 9. FLAG_AUTH_READ_URI_PERMISSION (@since 9)
      // grants the receiving ability read access to the uri carried by
      // `want.uri`; this want has NO uri field (the FM reads the target from
      // `want.parameters.fileUri`, see above), so the flag is inert in the
      // current form and kept for a want.uri-bearing variant.
      const want: Want = {
        action: "ohos.want.action.viewData",
        flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION,
        parameters: {
          fileUri: mapToVirtualUri(request.path),
          external_storage_uuid: "LOCAL",
        },
      };
      try {
        await context.abilityContext.startAbility(want);
      } catch (error) {
        // 16000019 "No matching ability" (@since 12): no skill on this system
        // matches the implicit want — rethrow as an explicit unsupported error
        // (the issue #223 no-fallback policy: 明确报不支持, never a silent
        // wrong-handler open). Any other code keeps the generic translation.
        const err = error as BusinessError;
        if (err.code === 16000019) {
          throw new Error(
            "reveal-in-dir is unsupported on this system: no ability matches " +
              "the implicit viewData Want (16000019 No matching ability)",
          );
        }
        throw new Error(`reveal-in-dir startAbility failed: ${String(error)}`);
      }
      if (!context.isActive()) {
        throw new Error("Ability was destroyed while the directory was being revealed");
      }
      return { typeName: OPEN_RESPONSE_TYPE, value: new UrlOpenResponse(true) };
    }

    throw new Error(`Unsupported ohos.url action '${action}'`);
  }
}
