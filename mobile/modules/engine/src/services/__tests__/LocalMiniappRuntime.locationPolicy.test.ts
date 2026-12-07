import {afterEach, expect, mock, test} from "bun:test"
import {readFileSync} from "node:fs"

import {MiniappErrorCode} from "@mentra/miniapp"
import {configure, isFeatureEnabled, resetForTests} from "../../runtime/bootstrap"
import {
  addStreamProcessing,
  transcriptionRegistrations,
  TranscriptionSubscriptions,
} from "../TranscriptionSubscriptions"
import {translationRegistrations} from "../TranslationSubscriptions"

// Execute the shipped subscription boundary without the runtime's native imports.
const source = readFileSync(new URL("../LocalMiniappRuntime.ts", import.meta.url), "utf8")
const begin = source.indexOf("  private handleSubscribe(")
const end = source.indexOf("\n  private async handleCalendarListEvents(", begin)
const helpers = source.slice(source.indexOf("const LOCATION_RATE_PRIORITY ="), source.indexOf("const LOG_TAG ="))
const code = new Bun.Transpiler({loader: "ts"}).transformSync(`${helpers}; class Host { ${source.slice(begin, end)} }`)
const Host = new Function(
  "isFeatureEnabled",
  "MiniappErrorCode",
  "addStreamProcessing",
  "transcriptionRegistrations",
  "translationRegistrations",
  "cloudClientService",
  "MiniappStreamType",
  "LOG_TAG",
  `${code}; return Host`,
)(
  isFeatureEnabled,
  MiniappErrorCode,
  addStreamProcessing,
  transcriptionRegistrations,
  translationRegistrations,
  {getAudioPosition: () => null},
  {TRANSCRIPTION_MODEL_STATUS: "transcription_model_status"},
  "TEST",
)

function host() {
  const runtime = new Host()
  const results: Array<{success: boolean; error?: {code: string}}> = []
  runtime.connectedApps = new Map([
    [
      "map",
      {
        subscriptions: new Set(["button_press"]),
        installedManifest: {permissions: [{type: "LOCATION"}]},
        transcriptionListeners: new TranscriptionSubscriptions(),
        translationListeners: [],
      },
    ],
  ])
  runtime.sendResult = (_owner: string, _id: string, success: boolean, _data: unknown, error?: {code: string}) =>
    results.push({success, error})
  runtime.replaceStreamSubscribers = () => {}
  runtime.recomputeMicRequirements = () => {}
  runtime.updateCloudSubscriptions = () => {}
  runtime.recomputeHeadingSubscription = () => {}
  runtime.recomputeImuSubscription = () => {}
  runtime.emitInitialSnapshots = () => {}
  runtime.recomputeLocationTier = mock(() => {})
  return {runtime, results}
}

afterEach(resetForTests)

for (const subscriptions of [["location_update"], [{stream: "location_stream", rate: "high"}]]) {
  for (const backgroundLocation of [undefined, true, false]) {
    test(`location subscription ${JSON.stringify(subscriptions)} respects backgroundLocation=${backgroundLocation}`, () => {
      configure({
        auth: {},
        config: {
          features: backgroundLocation === undefined ? {} : {backgroundLocation},
        },
      })
      const {runtime, results} = host()

      runtime.handleSubscribe("map", {subscriptions}, "request")

      if (backgroundLocation === false) {
        expect(results).toEqual([
          {
            success: false,
            error: expect.objectContaining({
              code: MiniappErrorCode.NOT_IMPLEMENTED,
            }),
          },
        ])
        expect(runtime.recomputeLocationTier).not.toHaveBeenCalled()
        expect([...runtime.connectedApps.get("map").subscriptions]).toEqual(["button_press"])
      } else {
        expect(results).toEqual([{success: true, error: undefined}])
        expect(runtime.recomputeLocationTier).toHaveBeenCalledTimes(1)
      }
    })
  }
}

test("disabling background location preserves unrelated miniapp subscriptions", () => {
  configure({auth: {}, config: {features: {backgroundLocation: false}}})
  const {runtime, results} = host()

  runtime.handleSubscribe("map", {subscriptions: ["button_press"]}, "request")

  expect(results).toEqual([{success: true, error: undefined}])
})
