import assert from "node:assert/strict"
import {mkdtemp, rm} from "node:fs/promises"
import {createRequire} from "node:module"
import {tmpdir} from "node:os"
import {join} from "node:path"
import test from "node:test"

const require = createRequire(import.meta.url)
require("tsx/cjs")
const withAndroid = require("../plugins/android.ts").default
const {AndroidConfig} = require("@expo/config-plugins")
const sdkManifest = new URL("../modules/bluetooth-sdk/android/src/main/AndroidManifest.xml", import.meta.url)
const serviceName = "com.mentra.bluetoothsdk.services.ForegroundService"
const removed = [
  "android.permission.QUERY_ALL_PACKAGES",
  "android.permission.FOREGROUND_SERVICE_DATA_SYNC",
  "android.permission.FOREGROUND_SERVICE_LOCATION",
  "android.permission.SYSTEM_ALERT_WINDOW",
  "android.permission.NFC",
]
const retained = [
  "android.permission.FOREGROUND_SERVICE_CONNECTED_DEVICE",
  "android.permission.FOREGROUND_SERVICE_MICROPHONE",
  "android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK",
  "android.permission.READ_PHONE_STATE",
  "android.permission.READ_CALENDAR",
  "android.permission.WRITE_CALENDAR",
  "android.permission.RECORD_AUDIO",
  "android.permission.CAMERA",
  "android.permission.ACCESS_FINE_LOCATION",
  "android.permission.ACCESS_COARSE_LOCATION",
]
const locationServices = [
  "expo.modules.location.services.LocationTaskService",
  "expo.modules.location.next.locationForegroundService.LocationForegroundService",
]

async function applyManifest(easy2see, manifest) {
  const projectRoot = await mkdtemp(join(tmpdir(), "e2s-permissions-"))
  const previous = process.env.EASY2SEE
  const region = process.env.EXPO_PUBLIC_DEPLOYMENT_REGION
  if (easy2see) process.env.EASY2SEE = "1"
  else delete process.env.EASY2SEE
  if (easy2see) delete process.env.EXPO_PUBLIC_DEPLOYMENT_REGION
  else process.env.EXPO_PUBLIC_DEPLOYMENT_REGION = "china"
  try {
    const config = withAndroid({name: "Test", slug: "test", android: {package: "org.example.test"}})
    const result = await config.mods.android.manifest({
      ...config,
      modRequest: {platform: "android", modName: "manifest", projectRoot},
      modResults: {manifest},
    })
    return result.modResults.manifest
  } finally {
    if (previous === undefined) delete process.env.EASY2SEE
    else process.env.EASY2SEE = previous
    if (region === undefined) delete process.env.EXPO_PUBLIC_DEPLOYMENT_REGION
    else process.env.EXPO_PUBLIC_DEPLOYMENT_REGION = region
    await rm(projectRoot, {recursive: true, force: true})
  }
}

async function fixture() {
  const sdk = await AndroidConfig.Manifest.readAndroidManifestAsync(sdkManifest.pathname)
  return {
    "$": {"xmlns:android": "http://schemas.android.com/apk/res/android"},
    "uses-permission": [...removed, ...retained].map((name) => ({$: {"android:name": name}})),
    "queries": [{package: [{$: {"android:name": "org.example.visible"}}]}],
    "application": [
      {
        $: {},
        service: [
          ...structuredClone(sdk.manifest.application[0].service),
          ...locationServices.map((name) => ({
            $: {"android:name": name, "android:foregroundServiceType": "location", "android:enabled": "true"},
          })),
        ],
      },
    ],
  }
}

for (const easy2see of [true, false]) {
  test(`${easy2see ? "Easy2See removes unused candidates" : "Mentra retains every candidate"} without changing required permissions`, async () => {
    const manifest = await applyManifest(easy2see, await fixture())
    for (const name of removed) {
      const entries = manifest["uses-permission"].filter((entry) => entry.$["android:name"] === name)
      assert.equal(entries.length, 1, name)
      assert.equal(entries[0].$["tools:node"], easy2see ? "remove" : undefined, name)
    }
    for (const name of retained) {
      assert.ok(
        manifest["uses-permission"].some(
          (entry) => entry.$["android:name"] === name && entry.$["tools:node"] !== "remove",
        ),
        name,
      )
    }
    const service = manifest.application[0].service.find((entry) => entry.$["android:name"] === serviceName)
    assert.equal(
      service.$["android:foregroundServiceType"],
      easy2see
        ? "connectedDevice|mediaPlayback|microphone"
        : "dataSync|connectedDevice|location|mediaPlayback|microphone",
    )
    assert.equal(service.$["tools:replace"], easy2see ? "android:foregroundServiceType" : undefined)
    for (const name of locationServices) {
      const locationService = manifest.application[0].service.find((entry) => entry.$["android:name"] === name)
      assert.equal(locationService.$["android:enabled"], easy2see ? "false" : "true", name)
      assert.equal(locationService.$["tools:replace"], easy2see ? "android:enabled" : undefined, name)
    }
    assert.deepEqual(manifest.queries[0].package, [{$: {"android:name": "org.example.visible"}}])
    const intents = manifest.queries.flatMap((query) => query.intent ?? [])
    assert.deepEqual(
      intents,
      easy2see
        ? [
            {
              action: [{$: {"android:name": "android.intent.action.MAIN"}}],
              category: [{$: {"android:name": "android.intent.category.LAUNCHER"}}],
            },
          ]
        : [],
    )
  })
}

test("Easy2See drops stale navigation metadata when regenerating a production manifest", async () => {
  const input = await fixture()
  input.application[0]["meta-data"] = [
    {$: {"android:name": "com.mapbox.token", "android:value": "old"}},
    {$: {"android:name": "org.example.preserve", "android:value": "yes"}},
  ]
  const result = await applyManifest(true, input)
  const names = result.application[0]["meta-data"].map((entry) => entry.$["android:name"])
  assert.ok(!names.includes("com.mapbox.token"))
  assert.ok(names.includes("org.example.preserve"))
})

test("Easy2See manifest trimming is idempotent after prebuild regeneration", async () => {
  const once = await applyManifest(true, await fixture())
  const twice = await applyManifest(true, structuredClone(once))
  // The existing plugin reorders its removal markers; XML permission order is irrelevant.
  const normalize = (manifest) => ({
    ...manifest,
    "uses-permission": manifest["uses-permission"].toSorted((a, b) =>
      a.$["android:name"].localeCompare(b.$["android:name"]),
    ),
  })
  assert.deepEqual(normalize(twice), normalize(once))
})
