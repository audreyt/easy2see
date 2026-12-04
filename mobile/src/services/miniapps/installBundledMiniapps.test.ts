import {Asset} from "expo-asset"
import {appRegistry} from "@mentra/engine-host-internal"

import {createConsumerDeployment} from "@/services/deployment/officialManifest"
import type {ActiveDeployment} from "@/services/deployment/types"
import {installBundledMiniapps} from "./installBundledMiniapps"

jest.mock("@/generated/bundledMiniapps", () => ({
  BUNDLED_MINIAPPS: [{packageName: "com.example.reader", version: "1.0.0", module: 123}],
}))
jest.mock("@mentra/engine-host-internal", () => ({
  appRegistry: {
    isDevelopmentBuild: jest.fn(() => false),
    getActiveVersion: jest.fn(),
    getReleaseIdentity: jest.fn(),
    installFromLocalZip: jest.fn(),
  },
}))
jest.mock("./miniappVisibility", () => ({shouldSkipMiniappInstall: () => false}))

const asset = {localUri: "file:///cache/reader.zip", downloadAsync: jest.fn(async () => undefined)}
const success = () => ({is_error: () => false})
const localDeployment = (): ActiveDeployment => {
  const deployment = createConsumerDeployment()
  return {...deployment, manifest: {...deployment.manifest, auth: {mode: "local"}}}
}

beforeEach(() => {
  jest.clearAllMocks()
  asset.localUri = "file:///cache/reader.zip"
  jest.spyOn(Asset, "fromModule").mockReturnValue(asset as never)
  jest.mocked(appRegistry.isDevelopmentBuild).mockReturnValue(false)
  jest.mocked(appRegistry.getActiveVersion).mockReturnValue(null)
  jest.mocked(appRegistry.getReleaseIdentity).mockReturnValue(null)
  jest.mocked(appRegistry.installFromLocalZip).mockResolvedValue(success() as never)
})
afterEach(() => jest.restoreAllMocks())

it("installs a clean account-free launch from local bytes with verified package and release identity", async () => {
  await installBundledMiniapps(localDeployment(), () => true)

  expect(Asset.fromModule).toHaveBeenCalledWith(123)
  expect(asset.downloadAsync).toHaveBeenCalledTimes(1)
  expect(appRegistry.installFromLocalZip).toHaveBeenCalledWith("file:///cache/reader.zip", {
    expectedPackageName: "com.example.reader",
    expectedVersion: "1.0.0",
    releaseIdentity: {source: "bundled_asset"},
    installReason: "bundled",
    beforeActivate: expect.any(Function),
  })
})

it("does not materialize or reinstall an active verified packaged release", async () => {
  jest.mocked(appRegistry.getActiveVersion).mockReturnValue("1.0.0")
  jest.mocked(appRegistry.getReleaseIdentity).mockReturnValue({
    source: "bundled_asset", bundleSha256: "a".repeat(64),
  })

  await installBundledMiniapps(localDeployment(), () => true)

  expect(Asset.fromModule).not.toHaveBeenCalled()
  expect(appRegistry.installFromLocalZip).not.toHaveBeenCalled()
})

it("revalidates a matching version whose installed provenance has no verified digest", async () => {
  jest.mocked(appRegistry.getActiveVersion).mockReturnValue("1.0.0")
  jest.mocked(appRegistry.getReleaseIdentity).mockReturnValue({source: "bundled_asset"})

  await installBundledMiniapps(localDeployment(), () => true)

  expect(appRegistry.installFromLocalZip).toHaveBeenCalledTimes(1)
})

it("leaves ordinary account builds on their upstream installation path", async () => {
  const deployment = createConsumerDeployment()
  await installBundledMiniapps(
    {...deployment, manifest: {...deployment.manifest, auth: {mode: "mentra-account"}}},
    () => true,
  )

  expect(Asset.fromModule).not.toHaveBeenCalled()
  expect(appRegistry.installFromLocalZip).not.toHaveBeenCalled()
})

it("preserves an explicitly installed development build", async () => {
  jest.mocked(appRegistry.isDevelopmentBuild).mockReturnValue(true)

  await installBundledMiniapps(localDeployment(), () => true)

  expect(appRegistry.installFromLocalZip).not.toHaveBeenCalled()
})

it("refuses a network URI even when the asset API returns one", async () => {
  asset.localUri = "https://example.invalid/reader.zip"

  await expect(installBundledMiniapps(localDeployment(), () => true)).rejects.toThrow("has no local ZIP")

  expect(appRegistry.installFromLocalZip).not.toHaveBeenCalled()
})

it("does not install after a deployment switch during asset materialization", async () => {
  let current = true
  asset.downloadAsync.mockImplementationOnce(async () => {current = false})

  await installBundledMiniapps(localDeployment(), () => current)

  expect(appRegistry.installFromLocalZip).not.toHaveBeenCalled()
})

it("guards the serialized activation against a deployment switch after extraction", async () => {
  let current = true
  jest.mocked(appRegistry.installFromLocalZip).mockImplementationOnce(async (_uri, options) => {
    current = false
    expect(() => options?.beforeActivate?.()).toThrow("initialization superseded")
    return success() as never
  })

  await installBundledMiniapps(localDeployment(), () => current)

  expect(appRegistry.installFromLocalZip).toHaveBeenCalledTimes(1)
})

it("propagates an installer's validation failure", async () => {
  const error = new Error("Bundle package name does not match")
  jest.mocked(appRegistry.installFromLocalZip).mockResolvedValueOnce({is_error: () => true, error} as never)

  await expect(installBundledMiniapps(localDeployment(), () => true)).rejects.toBe(error)
})
