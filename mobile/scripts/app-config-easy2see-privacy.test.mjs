import assert from "node:assert/strict"
import {execFileSync} from "node:child_process"
import {fileURLToPath} from "node:url"
import test from "node:test"

const mobile = fileURLToPath(new URL("..", import.meta.url))

function appConfig(overrides = {}, extra = {}) {
  const env = {...process.env}
  for (const key of Object.keys(env)) {
    if (/^(EASY2SEE$|MENTRA_|MENTRAOS_|EXPO_PUBLIC_|GITHUB_|CI$|EAS_BUILD$|NODE_ENV$)/.test(key)) delete env[key]
  }
  Object.assign(env, {
    EASY2SEE: "1",
    NODE_ENV: "production",
    CI: "true",
    MENTRA_APP_TRACK: "staging",
    MENTRAOS_PINNED_BUILD_NUMBER: "303000123",
    EXPO_PUBLIC_MAPBOX_ACCESS_TOKEN: "",
    ...overrides,
  })
  const script = `
    const configure = require("./app.config.ts")
    let config = configure({config: {extra: ${JSON.stringify(extra)}}})
    for (const p of config.plugins) {
      if (p === "@mentra/engine") config = require("./modules/engine/app.plugin.js")(config)
    }
    const bluetooth = config.plugins.find(p => p[0] === "./modules/bluetooth-sdk/app.plugin.js")
    const {resolveAnalyticsProps} = require("./modules/bluetooth-sdk/plugin/src/analyticsProps.ts")
    const analytics = resolveAnalyticsProps(bluetooth[1])
    console.log(JSON.stringify({config, analytics}))
  `
  return JSON.parse(
    execFileSync(process.execPath, ["--require", "tsx/cjs", "--eval", script], {
      cwd: mobile,
      encoding: "utf8",
      env,
    }),
  )
}

for (const [name, env, androidPackage] of [
  ["staging", {}, "com.mentra.mentra"],
  ["dev", {MENTRA_APP_TRACK: "dev"}, "com.mentra.mentra.dev"],
  ["China", {EXPO_PUBLIC_DEPLOYMENT_REGION: "china"}, "com.mentra.mentra.cn"],
  ["named dev", {MENTRA_APP_TRACK: "dev", MENTRAOS_BUILD_NAME: "Local Test"}, "com.mentra.mentra.dev.localtest"],
]) {
  test(`Easy2See keeps its iOS identity and disables telemetry on ${name}`, () => {
    const {config, analytics} = appConfig(env)
    assert.equal(config.name, "Easy2See")
    assert.equal(config.ios.infoPlist.CFBundleDisplayName, "Easy2See")
    assert.equal(config.ios.bundleIdentifier, "org.audreyt.easy2see")
    assert.equal(config.android.package, androidPackage)
    assert.equal(config.scheme, "org.audreyt.easy2see")
    assert.deepEqual(config.ios.infoPlist.CFBundleURLTypes[0].CFBundleURLSchemes, ["org.audreyt.easy2see"])
    assert.equal(config.extra.easy2see, true)
    assert.equal(config.android.googleServicesFile, undefined)
    assert.equal(config.ios.googleServicesFile, undefined)
    assert.equal(analytics.disabled, true)
    assert.equal(config.ios.infoPlist.FIREBASE_ANALYTICS_COLLECTION_ENABLED, false)
    const plugins = config.plugins.map((p) => (Array.isArray(p) ? p[0] : p))
    assert.equal(
      plugins.some((p) => /firebase|sentry/i.test(p)),
      false,
    )
    const properties = config.plugins.find((p) => p[0] === "expo-build-properties")[1]
    assert.ok(plugins.includes("@mentra/acs-meeting"))
    assert.deepEqual(
      properties.ios.extraPods.map((p) => p.name),
      ["SDWebImage", "SDWebImageSVGCoder"],
    )
    assert.equal(config.ios.associatedDomains, undefined)
    assert.deepEqual(config.android.intentFilters, [])
  })
}

test("Easy2See retains local speech, recording access, branding and signing plugins", () => {
  const {config} = appConfig()
  assert.equal(config.icon, "./assets/easy2see/icon.png")
  assert.equal(config.ios.icon, config.icon)
  assert.equal(config.android.adaptiveIcon.foregroundImage, "./assets/easy2see/adaptive-foreground.png")
  const splash = config.plugins.find((p) => p[0] === "expo-splash-screen")[1]
  assert.equal(splash.image, "./assets/easy2see/splash-light.png")
  assert.equal(splash.dark.image, "./assets/easy2see/splash-dark.png")
  const plist = config.ios.infoPlist
  assert.equal(plist.UIFileSharingEnabled, true)
  assert.equal(plist.LSSupportsOpeningDocumentsInPlace, true)
  assert.match(plist.NSSpeechRecognitionUsageDescription, /Easy2See/)
  assert.match(plist.NSMicrophoneUsageDescription, /Easy2See/)
  assert.match(plist.NSLocalNetworkUsageDescription, /Mentra Live/)
  assert.deepEqual(config.ios.entitlements["keychain-access-groups"], ["$(AppIdentifierPrefix)org.audreyt.easy2see"])
  assert.equal(config.ios.entitlements["com.apple.developer.networking.HotspotConfiguration"], true)
  const plugins = config.plugins.filter((p) => typeof p === "string")
  for (const plugin of [
    "./plugins/ios-scene-lifecycle.ts",
    "./plugins/ios-easy2see-entitlements.ts",
    "./plugins/ios-easy2see-signing.ts",
  ])
    assert.equal(plugins.includes(plugin), true, plugin)
})

test("Easy2See local deployment metadata survives current CI build packaging", () => {
  const fingerprint = "f".repeat(64)
  const {config} = appConfig(
    {
      MENTRA_MOBILE_FINGERPRINT: fingerprint,
      MENTRA_MOBILE_SOURCE_COMMIT: "b".repeat(40),
      MENTRA_OTA_MANIFEST_URL: "https://updates.example/ota.json",
      MENTRA_APP_IDENTITY: "3.6.0-beta.1",
      EXPO_PUBLIC_CLOUD_CORE_URL: "https://core.example/workspace",
    },
    {unrelated: true, mentraBackendTarget: {schemaVersion: 1, coreUrl: "https://stale.example"}},
  )
  assert.equal(config.extra.easy2see, true)
  assert.equal(config.extra.unrelated, true)
  assert.equal(config.extra.MENTRA_APP_AGE_RATING, "12+")
  assert.deepEqual(config.extra.mentraBackendTarget, {schemaVersion: 1, coreUrl: "https://core.example/workspace"})
  assert.deepEqual(config.extra.mentraBuild, {
    schemaVersion: 2,
    mobileFingerprint: fingerprint,
    mobileSourceCommit: "b".repeat(40),
    otaManifestUrl: "https://updates.example/ota.json",
    identity: "3.6.0-beta.1",
    buildInfo: "",
    buildNumber: 303000123,
  })
  assert.equal(config.extra.mentraPrBuild, undefined)
})
