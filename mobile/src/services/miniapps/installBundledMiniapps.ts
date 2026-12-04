import {Asset} from "expo-asset"
import {appRegistry} from "@mentra/engine-host-internal"

import {BUNDLED_MINIAPPS} from "@/generated/bundledMiniapps"
import type {ActiveDeployment} from "@/services/deployment/types"
import {shouldSkipMiniappInstall} from "./miniappVisibility"

/** Install the account-free build's packaged releases before visibility and autostart. */
export async function installBundledMiniapps(
  deployment: ActiveDeployment,
  isCurrent: () => boolean,
): Promise<void> {
  if (deployment.manifest.auth.mode !== "local") return
  for (const entry of BUNDLED_MINIAPPS) {
    if (!isCurrent()) return
    if (shouldSkipMiniappInstall(entry.packageName) || appRegistry.isDevelopmentBuild(entry.packageName)) continue
    const identity = appRegistry.getReleaseIdentity(entry.packageName, entry.version)
    if (
      appRegistry.getActiveVersion(entry.packageName) === entry.version &&
      identity?.source === "bundled_asset" &&
      /^[a-f0-9]{64}$/i.test(identity.bundleSha256 ?? "")
    ) continue

    const asset = Asset.fromModule(entry.module)
    await asset.downloadAsync()
    if (!isCurrent()) return
    const uri = asset.localUri
    if (!uri?.startsWith("file://")) {
      throw new Error(`Packaged miniapp ${entry.packageName} has no local ZIP`)
    }
    const result = await appRegistry.installFromLocalZip(uri, {
      expectedPackageName: entry.packageName,
      expectedVersion: entry.version,
      releaseIdentity: {source: "bundled_asset"},
      installReason: "bundled",
      beforeActivate: () => {
        if (!isCurrent()) throw new Error("Packaged miniapp initialization superseded")
      },
    })
    if (!isCurrent()) return
    if (result.is_error()) throw result.error
  }
}
