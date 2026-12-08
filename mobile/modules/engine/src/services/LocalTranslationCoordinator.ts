import BluetoothSdk from "@mentra/bluetooth-sdk/internal"
import {Platform} from "react-native"
import {isFeatureEnabled} from "../runtime/bootstrap"
import type {TranslationPair} from "./TranscriptionRouting"
import type {TranslationEngine} from "./TranslationSubscriptions"

export interface LocalTranslationState {
  readonly active: boolean
  readonly engine: TranslationEngine
  readonly reason: string | null
}

function primarySubtag(tag: string | undefined): string {
  return (tag ?? "").trim().replace(/_/g, "-").split("-")[0].toLowerCase()
}

const TRADITIONAL_CHINESE_MARKERS = new Set(["hant", "tw", "hk", "mo"])

/** Android's on-device EN <-> zh-TW pipeline supports English and Traditional Chinese targets. */
export function isAndroidLocalTranslationTarget(target: string | undefined): boolean {
  const clean = (target ?? "").trim().replace(/_/g, "-").toLowerCase()
  if (!clean) return false
  const parts = clean.split("-")
  if (parts[0] === "en") return true
  return parts[0] === "zh" && parts.slice(1).some((part) => TRADITIONAL_CHINESE_MARKERS.has(part))
}

/**
 * True when `engine: "auto"` can run strictly on-device without a Gemini key or cloud speech:
 * iOS Apple Translation handles non-Tibetan targets; Android local AI handles EN <-> zh-TW.
 */
export function supportsLocalAutoFallback(pairs: readonly TranslationPair[], os: string): boolean {
  if (pairs.length === 0) return false
  if (pairs.some(({target}) => primarySubtag(target) === "bo")) return false
  if (os === "ios") return true
  if (os === "android") return pairs.some(({target}) => isAndroidLocalTranslationTarget(target))
  return false
}

/**
 * `cloudSpeech` is the deployment's own cloud speech service. A Gemini key the person stored on this phone is their
 * own provider, so the network engines may run on it where the deployment has cloud speech off. Native that cannot
 * report a key keeps them off.
 */
async function ownGeminiKeyStored(): Promise<boolean> {
  try {
    return (await BluetoothSdk.getGeminiApiKeyStatus()).configured === true
  } catch (error) {
    console.warn("[LocalTranslation] Native Gemini key status failed", error)
    return false
  }
}

/** Owns the single native pipeline. Routing and fallback remain per listener. */
class LocalTranslationCoordinator {
  private desired = {pairs: [] as TranslationPair[], engine: "local" as TranslationEngine}
  private revision = 0
  private running: Promise<void> | null = null
  private applied: string | null = null
  private failed: {key: string; reason: string} | null = null
  private state: LocalTranslationState = {active: false, engine: "local", reason: null}
  private appliedState: LocalTranslationState = this.state
  private onState: ((state: LocalTranslationState) => void) | null = null

  isActive(): boolean {
    return this.state.active
  }

  getActiveTarget(): string | null {
    return this.desired.pairs[0]?.target ?? null
  }

  setStateHandler(handler: (state: LocalTranslationState) => void): void {
    this.onState = handler
  }

  onSubscriptionChange(pairs: TranslationPair[], engine: TranslationEngine = "local"): Promise<void> {
    const next = {pairs, engine}
    if (JSON.stringify(next) !== JSON.stringify(this.desired)) {
      this.desired = next
      // Stopping all listeners (e.g. closing the miniapp) ends the failed
      // session so reopening gets a fresh probe and activation attempt.
      if (pairs.length === 0) this.failed = null
      this.revision++
      this.publish({active: false, engine, reason: null})
    }
    return this.run()
  }

  onNativeUnavailable(reason: string): void {
    if (!this.state.active) return
    this.failed = {key: JSON.stringify(this.desired), reason}
    this.applied = null
    this.revision++
    this.publish({active: false, engine: this.desired.engine, reason})
    void this.run()
  }

  /** Re-probe the requested network engine after its secure platform credential changes. */
  onCredentialChange(): Promise<void> {
    if (this.desired.engine === "local" || this.desired.pairs.length === 0) return Promise.resolve()
    this.failed = null
    this.applied = null
    this.revision++
    return this.run()
  }

  /** Re-probe after a required on-device Sherpa speech model finishes downloading on Android. */
  onLocalModelReady(): Promise<void> {
    if (this.desired.pairs.length === 0 || this.state.active) return Promise.resolve()
    if (this.state.reason !== "local-stt-model-missing") return Promise.resolve()
    this.failed = null
    this.applied = null
    this.revision++
    return this.run()
  }

  private publish(state: LocalTranslationState): void {
    if (JSON.stringify(state) === JSON.stringify(this.state)) return
    this.state = state
    this.onState?.(state)
  }

  private run(): Promise<void> {
    if (this.running) return this.running
    this.running = this.reconcile().finally(() => { this.running = null })
    return this.running
  }

  private async reconcile(): Promise<void> {
    for (;;) {
      const revision = this.revision
      const {pairs, engine} = this.desired
      const key = JSON.stringify(this.desired)
      if (this.applied === key) {
        this.publish(this.appliedState)
        return
      }
      let available = false
      let reason: string | null = null
      if (pairs.length > 0) {
        if (!isFeatureEnabled("onDeviceSpeech")) reason = "on-device-speech-disabled"
        else if (
          engine !== "local" &&
          !isFeatureEnabled("cloudSpeech") &&
          !(await ownGeminiKeyStored()) &&
          !(engine === "auto" && supportsLocalAutoFallback(pairs, Platform.OS))
        ) {
          reason = "cloud-speech-disabled"
        }
        else if (this.failed?.key === key) reason = this.failed.reason
        else {
          try {
            // Old native builds may silently ignore the engine argument. An
            // explicit capability is required before sending them any audio.
            const capabilities = await BluetoothSdk.getLocalSpeechCapabilities()
            if (capabilities.translationEngineSelection !== true) reason = "native-upgrade-required"
            else {
              const verdict = await BluetoothSdk.probeLocalTranslation(pairs, engine)
              available = verdict.available
              reason = verdict.reason
            }
          } catch (error) {
            reason = "native-upgrade-required"
            console.warn("[LocalTranslation] Native speech capability/probe failed", error)
          }
        }
      }
      if (revision !== this.revision) continue
      try {
        // Explicit local prevents both Gemini variants even when a key exists.
        await BluetoothSdk.setLocalTranslation(available, pairs, reason, engine)
      } catch (error) {
        available = false
        reason = "activation-failed"
        console.warn("[LocalTranslation] Native activation failed", error)
      }
      this.applied = key
      this.appliedState = {active: available, engine, reason}
      if (revision !== this.revision) continue
      this.publish(this.appliedState)
      return
    }
  }
}

export default new LocalTranslationCoordinator()
