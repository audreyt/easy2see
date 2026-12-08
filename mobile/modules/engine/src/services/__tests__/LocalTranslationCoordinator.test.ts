/// <reference types="bun-types" />
import {beforeEach, expect, mock, test} from "bun:test"
import {bluetoothSdk} from "./bluetoothSdkTestMock"
import {reactNativePlatform as platform} from "./reactNativeTestMock"
import type {LocalTranslationState} from "../LocalTranslationCoordinator"
import type {TranslationEngine} from "../TranslationSubscriptions"
import type {TranslationPair} from "../TranscriptionRouting"

const features: Record<string, boolean> = {}
mock.module("../../runtime/bootstrap", () => ({
  isFeatureEnabled: (name: string) => features[name] !== false,
}))
const {default: coordinator} = await import("../LocalTranslationCoordinator")
let states: LocalTranslationState[] = []
let calls: {active: boolean; engine?: TranslationEngine; pairs: TranslationPair[]}[] = []
let probes: TranslationEngine[] = []
let sequence = 0
const pairs = () => [{source: "en-US", target: `zh-TW-${++sequence}`}]

beforeEach(async () => {
  bluetoothSdk.setLocalTranslation = async () => {}
  await coordinator.onSubscriptionChange([])
  calls = []
  states = []
  probes = []
  platform.OS = "ios"
  for (const key of Object.keys(features)) delete features[key]
  bluetoothSdk.getLocalSpeechCapabilities = () => ({translationEngineSelection: true})
  bluetoothSdk.getGeminiApiKeyStatus = async () => ({configured: false, source: "none"})
  bluetoothSdk.probeLocalTranslation = async (_pairs: TranslationPair[], engine: TranslationEngine) => {
    probes.push(engine)
    return {available: true, reason: "ok"}
  }
  bluetoothSdk.setLocalTranslation = async (active: boolean, requested: TranslationPair[], _reason?: string | null, engine?: TranslationEngine) => {
    calls.push({active, engine, pairs: requested})
  }
  coordinator.setStateHandler((state) => states.push(state))
})

test("strict default selects Apple locally even when native auto would use either Gemini provider", async () => {
  // Simulate both installed network providers. Native chooses them only when
  // JS passes auto/tibetan_in, so this guards the actual cross-language input.
  const network: string[] = []
  bluetoothSdk.setLocalTranslation = async (active: boolean, _pairs: TranslationPair[], _reason: unknown, engine: TranslationEngine) => {
    if (active && engine !== "local") network.push(engine === "auto" ? "gemini-live" : "gemini-tibetan-in")
  }
  await coordinator.onSubscriptionChange(pairs())
  expect(coordinator.isActive()).toBe(true)
  expect(probes).toEqual(["local"])
  expect(network).toEqual([])
})

for (const capability of ["false", "missing"] as const) {
  test(`older native capability ${capability} fails closed without probing or activating`, async () => {
    bluetoothSdk.getLocalSpeechCapabilities = capability === "false" ? () => ({translationEngineSelection: false}) : undefined
    await coordinator.onSubscriptionChange(pairs())
    expect(coordinator.isActive()).toBe(false)
    expect(probes).toEqual([])
    expect(calls.map(({active, engine}) => ({active, engine}))).toEqual([{active: false, engine: "local"}])
    expect(states.at(-1)?.reason).toBe("native-upgrade-required")
  })
}

test("unavailable probe never activates a network fallback", async () => {
  bluetoothSdk.probeLocalTranslation = async () => ({available: false, reason: "speech-denied"})
  await coordinator.onSubscriptionChange(pairs())
  expect(calls.map(({active, engine}) => ({active, engine}))).toEqual([{active: false, engine: "local"}])
  expect(states.at(-1)).toEqual({active: false, engine: "local", reason: "speech-denied"})
})

test("an activation failure is unavailable rather than active", async () => {
  bluetoothSdk.setLocalTranslation = async () => { throw new Error("old native") }
  await coordinator.onSubscriptionChange(pairs())
  expect(coordinator.isActive()).toBe(false)
  expect(states.at(-1)?.reason).toBe("activation-failed")
})

test("network modes are explicit and denied when cloud speech is disabled without local fallback", async () => {
  await coordinator.onSubscriptionChange(pairs(), "tibetan_in")
  expect(calls.at(-1)?.engine).toBe("tibetan_in")
  expect(coordinator.isActive()).toBe(true)
  features.cloudSpeech = false
  // Tibetan output has no on-device fallback on any platform.
  await coordinator.onSubscriptionChange([{source: "*", target: "bo-IN"}], "auto")
  expect(calls.at(-1)?.active).toBe(false)
  expect(probes).toEqual(["tibetan_in"])
})

test("subscription removal during a probe cannot activate stale audio", async () => {
  const probe = Promise.withResolvers<{available: boolean; reason: string}>()
  const entered = Promise.withResolvers<void>()
  bluetoothSdk.probeLocalTranslation = () => { entered.resolve(); return probe.promise }
  const running = coordinator.onSubscriptionChange(pairs())
  await entered.promise
  const stopped = coordinator.onSubscriptionChange([])
  probe.resolve({available: true, reason: "ok"})
  await Promise.all([running, stopped])
  // The pipeline was already stopped before the pending probe; no native
  // call is needed to keep it stopped.
  expect(calls).toEqual([])
  expect(coordinator.isActive()).toBe(false)
})

test("resubscribe during shutdown serializes reactivation after teardown", async () => {
  const requested = pairs()
  await coordinator.onSubscriptionChange(requested)
  const shutdown = Promise.withResolvers<void>()
  const entered = Promise.withResolvers<void>()
  bluetoothSdk.setLocalTranslation = async (active: boolean, requested: TranslationPair[], _reason: unknown, engine: TranslationEngine) => {
    calls.push({active, pairs: requested, engine})
    if (!active) { entered.resolve(); await shutdown.promise }
  }
  const stopping = coordinator.onSubscriptionChange([])
  await entered.promise
  const restarting = coordinator.onSubscriptionChange(requested)
  shutdown.resolve()
  await Promise.all([stopping, restarting])
  expect(calls.map(({active}) => active)).toEqual([true, false, true])
  expect(coordinator.isActive()).toBe(true)
})

test("returning to the applied pair during another probe restores its active status", async () => {
  const original = pairs()
  await coordinator.onSubscriptionChange(original)
  const probe = Promise.withResolvers<{available: boolean; reason: string}>()
  const entered = Promise.withResolvers<void>()
  bluetoothSdk.probeLocalTranslation = () => { entered.resolve(); return probe.promise }
  const pending = coordinator.onSubscriptionChange(pairs())
  await entered.promise
  const restored = coordinator.onSubscriptionChange(original)
  probe.resolve({available: true, reason: "ok"})
  await Promise.all([pending, restored])
  expect(coordinator.isActive()).toBe(true)
  expect(calls).toEqual([{active: true, engine: "local", pairs: original}])
})

test("a runtime credential change retries the same unavailable Gemini pair", async () => {
  const requested = pairs()
  let configured = false
  bluetoothSdk.probeLocalTranslation = async () => ({
    available: configured,
    reason: configured ? "gemini-live" : "gemini-no-key",
  })
  await coordinator.onSubscriptionChange(requested, "auto")
  expect(coordinator.isActive()).toBe(false)
  configured = true

  await coordinator.onCredentialChange()

  expect(coordinator.isActive()).toBe(true)
  expect(calls.at(-1)).toEqual({active: true, engine: "auto", pairs: requested})
  expect(states.at(-1)).toEqual({active: true, engine: "auto", reason: "gemini-live"})
})

test("a runtime credential change preserves strict on-device selection", async () => {
  const requested = pairs()
  await coordinator.onSubscriptionChange(requested, "local")
  calls = []
  probes = []

  await coordinator.onCredentialChange()

  expect(coordinator.isActive()).toBe(true)
  expect(calls).toEqual([])
  expect(probes).toEqual([])
})

test("a credential change clears a previous native failure without changing its engine", async () => {
  const requested = pairs()
  await coordinator.onSubscriptionChange(requested, "tibetan_in")
  coordinator.onNativeUnavailable("gemini-no-key")
  await coordinator.onSubscriptionChange(requested, "tibetan_in")
  expect(coordinator.isActive()).toBe(false)
  probes = []

  await coordinator.onCredentialChange()

  expect(probes).toEqual(["tibetan_in"])
  expect(coordinator.isActive()).toBe(true)
  expect(calls.at(-1)).toEqual({active: true, engine: "tibetan_in", pairs: requested})
})

for (const engine of ["auto", "tibetan_in", "local"] as const) {
  for (const configured of [true, false]) {
    test(`Android ${engine} with key=${configured} follows native availability`, async () => {
      platform.OS = "android"
      const requested = pairs()
      const available = configured && engine !== "local"
      const reason = engine === "local" ? "android-local-translation-unavailable"
        : configured ? "gemini-live" : "gemini-no-key"
      bluetoothSdk.probeLocalTranslation = async (_pairs: TranslationPair[], mode: TranslationEngine) => {
        probes.push(mode)
        return {available, reason}
      }

      await coordinator.onSubscriptionChange(requested, engine)

      expect(probes).toEqual([engine])
      expect(calls).toEqual([{active: available, engine, pairs: requested}])
      expect(states.at(-1)).toEqual({active: available, engine, reason})
    })
  }
}

for (const os of ["ios", "android"]) {
  for (const feature of ["cloudSpeech", "onDeviceSpeech"]) {
    test(`${os} preserves the ${feature} deployment gate before native audio`, async () => {
      platform.OS = os
      features[feature] = false

      // Tibetan output has no on-device fallback so cloudSpeech:false still gates it.
      await coordinator.onSubscriptionChange([{source: "*", target: "bo-IN"}], "auto")

      expect(probes).toEqual([])
      expect(calls.at(-1)?.active).toBe(false)
      expect(states.at(-1)?.reason).toBe(feature === "cloudSpeech"
        ? "cloud-speech-disabled" : "on-device-speech-disabled")
    })
  }
}

test("cloudSpeech disabled without a Gemini key still allows auto on-device translation for supported targets", async () => {
  features.cloudSpeech = false

  // iOS allows non-Tibetan targets via Apple on-device even without a key.
  platform.OS = "ios"
  await coordinator.onSubscriptionChange([{source: "*", target: "zh-TW"}], "auto")
  expect(probes).toEqual(["auto"])
  expect(coordinator.isActive()).toBe(true)

  // Android allows EN and zh-TW via local AI, while refusing unsupported targets like Japanese.
  probes = []
  platform.OS = "android"
  await coordinator.onSubscriptionChange([{source: "*", target: "en"}], "auto")
  expect(probes).toEqual(["auto"])
  expect(coordinator.isActive()).toBe(true)

  probes = []
  await coordinator.onSubscriptionChange([{source: "*", target: "ja-JP"}], "auto")
  expect(probes).toEqual([])
  expect(coordinator.isActive()).toBe(false)
  expect(states.at(-1)?.reason).toBe("cloud-speech-disabled")
})

test("onLocalModelReady re-probes after a missing local Sherpa model finishes downloading", async () => {
  platform.OS = "android"
  const requested = [{source: "*", target: "en"}]
  let ready = false
  bluetoothSdk.probeLocalTranslation = async () => ({
    available: ready,
    reason: ready ? "android-local" : "local-stt-model-missing",
  })

  await coordinator.onSubscriptionChange(requested, "local")
  expect(coordinator.isActive()).toBe(false)
  expect(states.at(-1)?.reason).toBe("local-stt-model-missing")

  ready = true
  await coordinator.onLocalModelReady()
  expect(coordinator.isActive()).toBe(true)
  expect(calls.at(-1)).toEqual({active: true, engine: "local", pairs: requested})
})

for (const os of ["ios", "android"]) {
  for (const engine of ["auto", "tibetan_in"] as const) {
    test(`${os} ${engine} runs on the person's own Gemini key where cloud speech is off`, async () => {
      platform.OS = os
      features.cloudSpeech = false
      bluetoothSdk.getGeminiApiKeyStatus = async () => ({configured: true, source: "keychain"})
      const requested = pairs()

      await coordinator.onSubscriptionChange(requested, engine)

      expect(probes).toEqual([engine])
      expect(calls).toEqual([{active: true, engine, pairs: requested}])
    })
  }
}

test("saving a key re-probes a network engine that cloud speech had refused", async () => {
  features.cloudSpeech = false
  await coordinator.onSubscriptionChange([{source: "*", target: "bo-IN"}], "auto")
  expect(states.at(-1)?.reason).toBe("cloud-speech-disabled")

  bluetoothSdk.getGeminiApiKeyStatus = async () => ({configured: true, source: "keychain"})
  await coordinator.onCredentialChange()

  expect(probes).toEqual(["auto"])
  expect(coordinator.isActive()).toBe(true)
})

test("clearing all subscriptions forgets a previous native failure so reopening retries cleanly", async () => {
  const requested = pairs()
  await coordinator.onSubscriptionChange(requested, "auto")
  coordinator.onNativeUnavailable("gemini-unavailable")
  await coordinator.onSubscriptionChange(requested, "auto")
  expect(coordinator.isActive()).toBe(false)
  probes = []
  calls = []

  // Closing the miniapp removes all listeners; reopening should probe and activate again.
  await coordinator.onSubscriptionChange([])
  await coordinator.onSubscriptionChange(requested, "auto")

  expect(probes).toEqual(["auto"])
  expect(calls.at(-1)).toEqual({active: true, engine: "auto", pairs: requested})
  expect(coordinator.isActive()).toBe(true)
})

test("native that cannot report a key keeps cloud speech off", async () => {
  features.cloudSpeech = false
  bluetoothSdk.getGeminiApiKeyStatus = async () => {
    throw new Error("old native")
  }

  await coordinator.onSubscriptionChange([{source: "*", target: "bo-IN"}], "auto")

  expect(probes).toEqual([])
  expect(states.at(-1)?.reason).toBe("cloud-speech-disabled")
})
