/**
 * TranslationController — the always-on translation logic for this local miniapp.
 *
 * Lives inside the per-miniapp JSContext (NOT the WebView). It is a faithful
 * port of the cloud app's four session managers, fused into one controller:
 *
 *   UserSession        -> start() lifecycle + translation subscription
 *   SettingsManager    -> storage-backed settings (load on start, persist on change)
 *   TranslationsManager -> translation list bookkeeping + UI broadcast
 *   DisplayManager     -> CaptionsFormatter-driven glasses rendering
 *
 * The source language is intentionally not a setting. The app subscribes to
 * any-source -> target-language translation so it can translate whatever the
 * user hears into one chosen language.
 *
 * Subscriptions are bound to the session lifetime, not any React component.
 * Closing the WebView does NOT stop translation — the controller survives
 * open/close cycles because the JSContext does, and re-hydrates the UI with a
 * full snapshot on every session.ui.onOpen.
 */

import type {
  CloudClientStatus,
  MiniappSession,
  RenderElement,
  TranslationData,
  TranscriptionLanguage,
  UnsubscribeFn,
} from "@mentra/miniapp/background"

import {fileStamp, mmss, SessionRecorder, type RecordingFileNames} from "../recording/SessionRecorder"

import {CaptionsFormatter} from "../../core/CaptionsFormatter"
import type {Channels} from "../../shared/channels"
import type {
  TranslationEngine,
  TranslationEntry,
  TranslationSettings,
  TranslationsSnapshot,
  DisplayPreview,
} from "../../shared/types"
import {chineseScript} from "../../shared/languages"
import {
  OFFLINE_DEFAULT_TARGET_CODE,
  normalizeOfflineTarget,
  resolveOfflineTarget,
} from "../../shared/offlineLanguages"
import {sottoOnly} from "../../shared/release"

/** Primary language subtag, lowercased ("fr-FR" -> "fr", "FR" -> "fr"). */
function primarySubtag(code: string | undefined): string {
  return (code ?? "").split("-")[0].toLowerCase()
}

const TIBETAN_SCRIPT_RE = /[\u0F00-\u0FFF]/

/** Glasses scene element ids. Keep them stable: a changed id rebuilds the G2 page. */
const TRANSLATION_ELEMENT_ID = "translation"
const ORIGINAL_BAND_ID = "original"
const BILINGUAL_DIVIDER_ID = "bilingual-divider"

/**
 * Even G2 firmware text container minimum height (hardware-calibrated 40px:
 * shorter containers trigger the firmware's overflow-indicator tick).
 */
const BILINGUAL_DIVIDER_HEIGHT = 40

/**
 * U+2500 BOX DRAWINGS LIGHT HORIZONTAL draws as a seamless 1px hairline in the
 * Even G2 firmware font at 20px advance (measured via @evenrealities/pretext
 * and evenhub-simulator 0.9.5). Both G2 drivers currently route `rect` through
 * text containers with borderColor=0 (invisible) and minTextContainerHeight=40,
 * so a 40px `text` container of U+2500 glyphs gives a crisp separator on both
 * iOS and Android without driver changes.
 */
const BILINGUAL_DIVIDER_CHAR = "\u2500"
const BILINGUAL_DIVIDER_ADVANCE_PX = 20
const G2_TEXT_HORIZONTAL_PADDING_PX = 8 // 4px padding per side in both G2 drivers

/**
 * Single tile-row height for mixed Tibetan+firmware bilingual mode (400x100 =
 * 2 image tiles, 3 unclipped Tibetan lines — matches the original split_bilingual
 * band height and avoids clipping a 4th line into a 24px second tile row).
 */
const MIXED_BILINGUAL_BITMAP_MAX_H = 100

/**
 * Box for a phone-rasterized (rich_text) element, centred in `area`. The native
 * G2 bitmap renderer caps rich_text at 400x200 (four 200x100 image tiles).
 */
function centeredBitmapBox(
  area: {x: number; y: number; w: number; h: number},
  canvasW: number,
  canvasH: number,
  maxH = 200,
): {x: number; y: number; w: number; h: number} {
  const w = Math.min(400, area.w, canvasW)
  const h = Math.min(maxH, area.h, canvasH)
  return {
    x: Math.max(0, area.x + Math.floor((area.w - w) / 2)),
    y: Math.max(0, area.y + Math.floor((area.h - h) / 2)),
    w,
    h,
  }
}

function isTibetanLanguage(code: string | undefined): boolean {
  return primarySubtag(code) === "bo"
}

function isValidTranslationEngine(value: unknown): value is TranslationEngine {
  return value === "auto" || value === "tibetan_in" || value === "local"
}

/**
 * Is this event a same-language passthrough (speech already in the target
 * language, emitted by the cloud as a transcription) rather than a real
 * translation?
 *
 * When the detected source is known, compare it to the target. But on early
 * INTERIMS Soniox often has not identified the language yet, so the source
 * arrives as "auto"/absent — comparing that against the target says
 * "different language" and lets passthrough interims leak onto the glasses in
 * "Translation only" mode. Fall back to the structural tell for Soniox: a
 * cross-language translation always carries `originalText`, a passthrough
 * never does.
 *
 * For Gemini Live (`provider: "gemini-live"` / `"gemini-tibetan-in"`),
 * `outputTranscription` can arrive before `inputTranscription`, so an empty
 * `originalText` is NOT a same-language passthrough and must not be dropped.
 */
function isSameLanguagePassthrough(
  sourceLanguage: string | undefined,
  targetLanguage: string,
  originalText: string | undefined,
  provider?: string,
): boolean {
  const src = primarySubtag(sourceLanguage)
  if (src && src !== "auto") {
    if (src !== primarySubtag(targetLanguage)) return false
    // Primary subtags match. For Chinese that is not enough: the registry
    // keys zh by region (zh-CN / zh-TW / zh-HK), so Simplified speech into a
    // Traditional target (or vice versa) is a REAL translation, not a
    // passthrough — compare the written form, not just "zh".
    const srcScript = chineseScript(sourceLanguage)
    if (srcScript) return srcScript === chineseScript(targetLanguage)
    return true
  }
  if (provider === "gemini-live" || provider === "gemini-tibetan-in") return false
  return !originalText
}

type Send = <C extends keyof Channels & string>(channel: C, payload: Channels[C]) => void
type On = <C extends keyof Channels & string>(channel: C, cb: (payload: Channels[C]) => void) => () => void

interface RichTranslationData extends TranslationData {
  utteranceId?: string
  speakerId?: string
  originalText?: string
  transcribeLanguage?: string
  translateLanguage?: string
  provider?: "gemini-live" | "gemini-tibetan-in" | "apple-local" | "android-local"
  startTime?: number
  endTime?: number
  /** Host notice that this listener cannot run; carries no speech. */
  unavailable?: boolean
  unavailableReason?: string
}

/**
 * Android on-device translation covers English <-> Traditional Chinese only;
 * for other targets it reports this reason for `engine: "local"` so the
 * controller can switch to Gemini Live instead of leaving the mic off.
 */
const ANDROID_LOCAL_UNAVAILABLE = "android-local-translation-unavailable"

interface InternalTranslationEntry {
  id: string
  utteranceId: string | null
  speaker: string
  text: string
  originalText?: string
  sourceLanguage?: string
  targetLanguage: string
  provider?: "gemini-live" | "gemini-tibetan-in" | "apple-local" | "android-local"
  timestamp: number | null
  isFinal: boolean
  receivedAt: number
}

// ── Settings defaults (mirror SettingsManager) ─────────────────────────────
const DEFAULT_SETTINGS: TranslationSettings = {
  targetLanguage: sottoOnly ? "zh-TW" : "en",
  translationEngine: "local",
  displayLines: 3,
  displayWidth: 1, // 0=Narrow, 1=Medium, 2=Wide
  wordBreaking: false,
  showOriginalText: true,
  glassesDisplayMode: sottoOnly ? "both" : "translation",
  saveRecording: false,
}

function defaultSettingsFor(offlineOnly: boolean): TranslationSettings {
  return {
    ...DEFAULT_SETTINGS,
    targetLanguage: offlineOnly ? OFFLINE_DEFAULT_TARGET_CODE : DEFAULT_SETTINGS.targetLanguage,
    glassesDisplayMode: offlineOnly ? "both" : DEFAULT_SETTINGS.glassesDisplayMode,
  }
}

const STORAGE_KEYS = {
  targetLanguage: "targetLanguage",
  translationEngine: "translationEngine",
  displayLines: "displayLines",
  displayWidth: "displayWidth",
  wordBreaking: "wordBreaking",
  showOriginalText: "showOriginalText",
  glassesDisplayMode: "glassesDisplayMode",
  saveRecording: "saveRecording",
  recordingSeq: "recordingSeq",
} as const

/** Folder under the app's Documents dir recordings are exported into. */
const RECORDING_EXPORT_FOLDER = "Recordings/Translation"
const RECORDING_APP_NAME = "Translation"

export class TranslationController {
  private subscribed = false
  private readonly unsubs: Array<() => void> = []

  private translationCleanup: UnsubscribeFn | null = null
  private translationTarget: string | null = null
  private translationEngine: TranslationEngine | null = null

  // session.ui, retyped against this miniapp's channel registry. The SDK types
  // `session.ui` as UIModule<default-channels>; cast through unknown to bind it
  // to our Channels (mirrors the example-miniapp's approach).
  private ui!: {
    send: Send
    on: On
    onOpen: (cb: () => void) => () => void
  }
  private formatter = new CaptionsFormatter()
  private originalFormatter = new CaptionsFormatter()
  private translationFormatter = new CaptionsFormatter()
  private renderRevision = 0
  private currentIsFinal = true
  private lastSpeakerId: string | undefined = undefined
  private currentDisplayText = ""
  private currentOriginalDisplayText = ""
  private currentTranslationDisplayText = ""
  private lastDisplayPreview: DisplayPreview | null = null
  private cloudStatus: CloudClientStatus = {status: "disconnected", audioTransport: "none"}
  /** Why translation cannot run right now (host reason), or null while it can. */
  private unavailableReason: string | null = null

  // ── Session recording (opt-in; audio + transcript to Files on session end) ──
  private readonly recorder: SessionRecorder
  private recordingSeq = 0
  private recordingStartedAt = 0

  private readonly offlineOnly: boolean

  // ── Settings state (SettingsManager) ─────────────────────────────────────
  private settings: TranslationSettings

  // ── Translation list state ───────────────────────────────────────────────
  private translations: InternalTranslationEntry[] = []
  private readonly maxTranslations = 100

  // ── Display state (DisplayManager) ───────────────────────────────────────

  constructor(
    private readonly session: MiniappSession,
    options?: {sottoOnly?: boolean},
  ) {
    this.offlineOnly = options?.sottoOnly ?? sottoOnly
    this.settings = defaultSettingsFor(this.offlineOnly)
    // Field initializers run before the `session` param property is assigned
    // under Bun's emit — build the recorder here, not inline above.
    this.recorder = new SessionRecorder(session, RECORDING_EXPORT_FOLDER)
  }

  /** Idempotent — safe to call multiple times. */
  async start(): Promise<void> {
    if (this.subscribed) return
    this.subscribed = true

    this.ui = this.session.ui as unknown as {
      send: Send
      on: On
      onOpen: (cb: () => void) => () => void
    }

    const refresh = () => this.refreshDisplay()
    this.unsubs.push(this.session.onCapabilitiesChange(refresh))
    // Initial capabilities arrive on ready, not capabilities-change.
    this.unsubs.push(this.session.on("ready", refresh))

    // Load persisted settings, then subscribe to translation accordingly.
    await this.loadSettings()
    this.applySettingsToDisplay()
    this.subscribeTranslation()
    this.subscribeCloudStatus()

    // A hard disconnect ends the session — finalize the recording. Async
    // finalize can't complete inside the ~50ms grace window, but the host
    // still commits the in-flight blobs (header kept current per flush).
    try {
      this.unsubs.push(this.session.onBeforeDisconnect(() => this.stop()))
    } catch {
      /* before-disconnect hook not available in this runtime — ignore */
    }

    this.registerUiHandlers()
    this.registerActions()
    console.log(`LocalTranslation: started (target=${this.settings.targetLanguage})`)
  }

  stop(): void {
    this.renderRevision++
    if (this.translationCleanup) {
      try {
        this.translationCleanup()
      } catch {
        /* ignore */
      }
      this.translationCleanup = null
      this.translationTarget = null
      this.translationEngine = null
    }
    void this.endRecording("session ended")
    for (const u of this.unsubs) {
      try {
        u()
      } catch {
        /* ignore */
      }
    }
    this.unsubs.length = 0
    this.subscribed = false
  }

  // ───────────────────────────────────────────────────────────────────────
  // UI bus
  // ───────────────────────────────────────────────────────────────────────

  private registerUiHandlers(): void {
    // Full snapshot on every WebView open (replaces SSE initial /api/translations
    // + /api/settings hydration).
    this.unsubs.push(
      this.ui.onOpen(() => {
        this.sendSnapshot()
      }),
    )

    this.unsubs.push(
      this.ui.on("translation:request-snapshot", () => {
        this.sendSnapshot()
      }),
    )

    this.unsubs.push(
      this.ui.on("translation:set-target-language", ({targetLanguage}) => {
        void this.setTargetLanguage(targetLanguage)
      }),
    )
    this.unsubs.push(
      this.ui.on("translation:set-translation-engine", ({engine}) => {
        void this.setTranslationEngine(engine)
      }),
    )
    this.unsubs.push(
      this.ui.on("translation:resubscribe", () => {
        this.subscribeTranslation(true)
      }),
    )
    this.unsubs.push(
      this.ui.on("translation:set-display-lines", ({lines}) => {
        void this.setDisplayLines(lines)
      }),
    )
    this.unsubs.push(
      this.ui.on("translation:set-display-width", ({width}) => {
        void this.setDisplayWidth(width)
      }),
    )
    this.unsubs.push(
      this.ui.on("translation:set-word-breaking", ({enabled}) => {
        void this.setWordBreaking(enabled)
      }),
    )
    this.unsubs.push(
      this.ui.on("translation:set-show-original-text", ({enabled}) => {
        void this.setShowOriginalText(enabled)
      }),
    )
    this.unsubs.push(
      this.ui.on("translation:set-glasses-display-mode", ({mode}) => {
        void this.setGlassesDisplayMode(mode)
      }),
    )
    this.unsubs.push(
      this.ui.on("translation:clear", () => {
        this.clearTranscripts()
      }),
    )
    this.unsubs.push(
      this.ui.on("translation:set-save-recording", ({enabled}) => {
        void this.setSaveRecording(enabled)
      }),
    )
  }

  // ───────────────────────────────────────────────────────────────────────
  // Actions (cross-miniapp / AI)
  // ───────────────────────────────────────────────────────────────────────

  /**
   * Declared in miniapp.json. A system miniapp (e.g. Mentra AI) invokes this to
   * start live translation — the host headless-wakes us if we're stopped, and
   * by the time this runs start() has already subscribed to any-source → the
   * saved target. We then apply any caller-requested target/source and confirm.
   */
  private registerActions(): void {
    try {
      this.unsubs.push(this.session.actions.handle("start_translation", (params) => this.startTranslation(params)))
    } catch (err) {
      // actions module unavailable on this host, or already registered — the
      // miniapp still runs, it just can't be started via the action.
      console.log("LocalTranslation: failed to register actions", err)
    }
  }

  private async startTranslation(params: Record<string, unknown>): Promise<{targetLanguage: string; status: string}> {
    const target =
      typeof params.targetLanguage === "string" && params.targetLanguage.trim() ? params.targetLanguage.trim() : null

    if (target && target !== this.settings.targetLanguage) {
      // setTargetLanguage persists, re-subscribes, and broadcasts to the UI.
      await this.setTargetLanguage(target)
    } else {
      // Target unchanged — re-subscribe to ensure translation is live (e.g. a
      // fresh start on a just-woken session).
      this.subscribeTranslation()
    }

    // subscribeTranslation swallows subscribe failures (it logs and leaves
    // translationCleanup null). Don't claim "translating" if nothing attached —
    // surface it as an action error so the caller (e.g. Mentra AI) knows.
    if (!this.translationCleanup) {
      throw new Error("Failed to start translation — no active subscription")
    }

    return {targetLanguage: this.settings.targetLanguage, status: "translating"}
  }

  private sendSnapshot(): void {
    const snapshot: TranslationsSnapshot = {
      settings: {...this.settings},
      translations: this.publicTranslations(),
      displayPreview: this.lastDisplayPreview,
      cloudStatus: {...this.cloudStatus},
      availability: {unavailableReason: this.unavailableReason},
    }
    this.ui.send("translation:snapshot", snapshot)
  }

  // ───────────────────────────────────────────────────────────────────────
  // Settings (SettingsManager port)
  // ───────────────────────────────────────────────────────────────────────

  private async loadSettings(): Promise<void> {
    try {
      const [
        targetLanguage,
        engineRaw,
        linesRaw,
        widthRaw,
        wbRaw,
        showOrigRaw,
        glassesModeRaw,
        saveRecRaw,
        recSeqRaw,
      ] = await Promise.all([
        this.session.storage.get(STORAGE_KEYS.targetLanguage),
        this.session.storage.get(STORAGE_KEYS.translationEngine),
        this.session.storage.get(STORAGE_KEYS.displayLines),
        this.session.storage.get(STORAGE_KEYS.displayWidth),
        this.session.storage.get(STORAGE_KEYS.wordBreaking),
        this.session.storage.get(STORAGE_KEYS.showOriginalText),
        this.session.storage.get(STORAGE_KEYS.glassesDisplayMode),
        this.session.storage.get(STORAGE_KEYS.saveRecording),
        this.session.storage.get(STORAGE_KEYS.recordingSeq),
      ])

      this.settings.targetLanguage = this.offlineOnly
        ? resolveOfflineTarget(typeof targetLanguage === "string" ? targetLanguage : undefined)
        : targetLanguage || DEFAULT_SETTINGS.targetLanguage
      this.settings.translationEngine = !this.offlineOnly && isValidTranslationEngine(engineRaw)
        ? engineRaw
        : DEFAULT_SETTINGS.translationEngine
      // Guardrail: never boot into a bo -> bo loop.
      if (this.settings.translationEngine === "tibetan_in" && isTibetanLanguage(this.settings.targetLanguage)) {
        this.settings.targetLanguage = "zh-TW"
      }

      this.settings.displayLines = (() => {
        if (!linesRaw) return 3
        const p = parseInt(linesRaw, 10)
        return isNaN(p) ? 3 : p
      })()

      this.settings.displayWidth = (() => {
        if (!widthRaw) return 1
        const p = parseInt(widthRaw, 10)
        if (isNaN(p) || p < 0 || p > 2) return 1
        return p
      })()

      this.settings.wordBreaking = wbRaw == null ? DEFAULT_SETTINGS.wordBreaking : wbRaw === "true"
      this.settings.showOriginalText = showOrigRaw == null ? DEFAULT_SETTINGS.showOriginalText : showOrigRaw === "true"
      this.settings.glassesDisplayMode =
        glassesModeRaw === "both" || glassesModeRaw === "translation"
          ? glassesModeRaw
          : DEFAULT_SETTINGS.glassesDisplayMode
      this.settings.saveRecording = saveRecRaw === "true"
      this.recordingSeq = (() => {
        const p = parseInt(recSeqRaw ?? "", 10)
        return Number.isNaN(p) || p < 0 ? 0 : p
      })()
    } catch (err) {
      console.log("LocalTranslation: failed to load settings, using defaults", err)
      this.settings = defaultSettingsFor(this.offlineOnly)
    }
  }

  private async setTargetLanguage(targetLanguage: string): Promise<void> {
    if (this.offlineOnly) {
      const normalized = normalizeOfflineTarget(targetLanguage)
      if (!normalized) return
      targetLanguage = normalized
    }
    let engineChanged = false
    // Guardrail: selecting Tibetan target while Tibetan-input mode is active
    // switches engine back to auto (Gemini Live) so you never get bo -> bo.
    if (!this.offlineOnly && isTibetanLanguage(targetLanguage) && this.settings.translationEngine === "tibetan_in") {
      this.settings.translationEngine = "auto"
      engineChanged = true
    }
    if (targetLanguage === this.settings.targetLanguage && !engineChanged) {
      this.subscribeTranslation()
      this.broadcastSettings()
      return
    }
    this.settings.targetLanguage = targetLanguage
    const writes: Array<Promise<void>> = [this.persist(STORAGE_KEYS.targetLanguage, targetLanguage)]
    if (engineChanged) {
      writes.push(this.persist(STORAGE_KEYS.translationEngine, this.settings.translationEngine))
    }
    await Promise.all(writes)
    this.resetActiveDisplayFormatters()
    this.subscribeTranslation()
    this.broadcastSettings()
  }

  private async setTranslationEngine(engine: TranslationEngine): Promise<void> {
    if (this.offlineOnly && engine !== "local") return
    if (!isValidTranslationEngine(engine)) return
    let targetChanged = false
    // Guardrail: enabling Tibetan-input mode while target is Tibetan switches
    // target to Traditional Chinese (zh-TW) so you never get bo -> bo.
    if (engine === "tibetan_in" && isTibetanLanguage(this.settings.targetLanguage)) {
      this.settings.targetLanguage = "zh-TW"
      targetChanged = true
    }
    if (engine === this.settings.translationEngine && !targetChanged) {
      this.subscribeTranslation()
      this.broadcastSettings()
      return
    }
    this.settings.translationEngine = engine
    const writes: Array<Promise<void>> = [this.persist(STORAGE_KEYS.translationEngine, engine)]
    if (targetChanged) {
      writes.push(this.persist(STORAGE_KEYS.targetLanguage, this.settings.targetLanguage))
    }
    await Promise.all(writes)
    this.resetActiveDisplayFormatters()
    this.subscribeTranslation()
    this.broadcastSettings()
  }

  private async setDisplayLines(lines: number): Promise<void> {
    if (lines < 2 || lines > 5) return
    this.settings.displayLines = lines
    await this.persist(STORAGE_KEYS.displayLines, lines.toString())
    this.applySettingsToDisplay()
    this.broadcastSettings()
  }

  private async setDisplayWidth(width: number): Promise<void> {
    if (width < 0 || width > 2) return
    this.settings.displayWidth = width
    await this.persist(STORAGE_KEYS.displayWidth, width.toString())
    this.applySettingsToDisplay()
    this.broadcastSettings()
  }

  private async setWordBreaking(enabled: boolean): Promise<void> {
    this.settings.wordBreaking = enabled
    await this.persist(STORAGE_KEYS.wordBreaking, enabled.toString())
    this.applySettingsToDisplay()
    this.broadcastSettings()
  }

  private async setShowOriginalText(enabled: boolean): Promise<void> {
    this.settings.showOriginalText = enabled
    await this.persist(STORAGE_KEYS.showOriginalText, enabled.toString())
    this.broadcastSettings()
  }

  private async setGlassesDisplayMode(mode: TranslationSettings["glassesDisplayMode"]): Promise<void> {
    if (mode !== "translation" && mode !== "both") return
    if (mode === this.settings.glassesDisplayMode) return
    this.settings.glassesDisplayMode = mode
    await this.persist(STORAGE_KEYS.glassesDisplayMode, mode)
    // Re-render the currently shown line in the new mode immediately. Without
    // this the toggle only takes effect on the NEXT spoken utterance, so
    // flipping "Translation + transcription" looks like it does nothing (the
    // reported no-op). The combined text is baked into the formatter history at
    // render time, so a plain refresh cannot recombine — rebuild from the
    // stored translations instead.
    this.rebuildGlassesDisplay()
    this.broadcastSettings()
  }

  // ───────────────────────────────────────────────────────────────────────
  // Session recording (opt-in)
  // ───────────────────────────────────────────────────────────────────────

  private async setSaveRecording(enabled: boolean): Promise<void> {
    if (enabled === this.settings.saveRecording) return
    this.settings.saveRecording = enabled
    await this.persist(STORAGE_KEYS.saveRecording, String(enabled))
    if (!enabled && this.recorder.active) {
      // Turning the setting off mid-session discards the in-progress capture —
      // the user's intent is clearly "do not save this".
      await this.recorder.abort()
      this.notifyRecording("idle")
    } else {
      this.syncRecording()
    }
    this.broadcastSettings()
  }

  /**
   * The translation session runs while the translation subscription is live —
   * effectively the miniapp's lifetime (start() → stop()/disconnect). The mic
   * subscription exists only inside that window and only while the setting is
   * on: raw audio_chunk forces device-wide PCM mode, so it must never leak.
   */
  private syncRecording(): void {
    if (this.recorder.active || !this.settings.saveRecording || !this.translationCleanup) return
    const caps = this.session.capabilities as Record<string, unknown> | null
    if (caps?.hasMicrophone === false) return
    this.recordingSeq += 1
    void this.persist(STORAGE_KEYS.recordingSeq, String(this.recordingSeq))
    this.recordingStartedAt = Date.now()
    const base = `${fileStamp(new Date(this.recordingStartedAt))} ${RECORDING_APP_NAME} ${this.recordingSeq}`
    const names: RecordingFileNames = {wav: `${base}.wav`, md: `${base}.md`}
    this.recorder
      .begin(names, this.transcriptHeader())
      .then(() => this.notifyRecording("recording"))
      .catch((err) => {
        console.log("LocalTranslation: recording could not start", err)
        this.notifyRecording("error", `Recording could not start: ${err instanceof Error ? err.message : String(err)}`)
      })
  }

  private async endRecording(reason: string): Promise<void> {
    if (!this.recorder.active) return
    const result = await this.recorder.finish(this.transcriptFooter(reason))
    if (result.errors.length > 0) {
      this.notifyRecording("error", result.errors.join(" · "))
    } else if (result.exported.length > 0) {
      this.notifyRecording("saved", `Saved ${result.exported.length} files to Files › ${RECORDING_EXPORT_FOLDER}`)
    } else {
      this.notifyRecording("idle")
    }
  }

  private notifyRecording(state: "idle" | "recording" | "saved" | "error", message?: string): void {
    try {
      this.ui.send("translation:recording", {state, message})
    } catch {
      /* UI bus unavailable (e.g. mid-disconnect) — the log line still lands */
      if (state === "error") console.log(`LocalTranslation: recording error: ${message}`)
    }
  }

  private transcriptHeader(): string {
    const started = new Date(this.recordingStartedAt)
    return [
      `# ${RECORDING_APP_NAME} session recording`,
      "",
      `- App: ${RECORDING_APP_NAME}`,
      `- Started: ${started.toLocaleString()}`,
      `- Target language: ${this.settings.targetLanguage}`,
      "",
      "## Transcript",
      "",
    ].join("\n")
  }

  private transcriptFooter(reason: string): string {
    const ended = new Date()
    const durationMs = Math.max(0, ended.getTime() - this.recordingStartedAt)
    return ["", "## Session", "", `- Ended: ${ended.toLocaleString()} (${reason})`, `- Duration: ${mmss(durationMs)}`, ""].join(
      "\n",
    )
  }

  /**
   * Rebuild the glasses formatter from the stored final translations,
   * recombining each with its original transcription per the current
   * glassesDisplayMode, then refresh. Mirrors updateDisplaySettings' rebuild
   * but recomputes the per-line content for the new mode.
   */
  private rebuildGlassesDisplay(): void {
    this.currentDisplayText = ""
    this.currentOriginalDisplayText = ""
    this.currentTranslationDisplayText = ""
    this.lastSpeakerId = undefined
    const both = this.settings.glassesDisplayMode === "both"
    this.createFormatter()
    let lastSpeaker: string | undefined
    for (const entry of this.translations) {
      if (!entry.isFinal) continue
      // Same-language transcriptions (source === target) show on the glasses
      // only in "both" mode — matches the live path in
      // handleTranslation.
      const sameLanguage = isSameLanguagePassthrough(
        entry.sourceLanguage,
        entry.targetLanguage,
        entry.originalText,
        entry.provider,
      )
      if (sameLanguage && !both) continue
      const speakerChanged = entry.speaker !== lastSpeaker
      lastSpeaker = entry.speaker
      if (both) {
        const orig = sameLanguage ? "" : (entry.originalText ?? "")
        if (orig.trim()) {
          this.originalFormatter.processTranscription(orig, true, entry.speaker, speakerChanged)
        }
        if (entry.text.trim()) {
          this.translationFormatter.processTranscription(entry.text, true, entry.speaker, speakerChanged)
        }
      } else {
        this.formatter.processTranscription(entry.text, true, entry.speaker, speakerChanged)
      }
    }
    this.lastSpeakerId = lastSpeaker
    this.refreshDisplay()
  }

  private async persist(key: string, value: string): Promise<void> {
    try {
      await this.session.storage.set(key, value)
    } catch (err) {
      console.log(`LocalTranslation: failed to persist ${key}`, err)
    }
  }

  private broadcastSettings(): void {
    this.ui.send("translation:settings-update", {...this.settings})
  }

  // ───────────────────────────────────────────────────────────────────────
  // Translation subscription
  // ───────────────────────────────────────────────────────────────────────

  private subscribeTranslation(force = false): void {
    const targetLanguage = this.settings.targetLanguage
    const engine = this.settings.translationEngine
    if (
      !force &&
      this.translationCleanup &&
      this.translationTarget === targetLanguage &&
      this.translationEngine === engine
    ) {
      return
    }

    try {
      const handler = (data: TranslationData) => {
        void this.handleTranslation(data)
      }

      // Any source language -> selected target language. Translating whatever
      // is spoken into one chosen language is the app's whole model; the source
      // is intentionally not configurable (see the file header), except when
      // the user selects Tibetan input (`engine: "tibetan_in"`).
      //
      // Explicit processing and engine selection route through the phone-native pipeline
      // (Gemini Live Translate with automatic offline fallback to Apple
      // Speech + Translation, or Apple on-device only when `engine: "local"`).
      // Attach the replacement before releasing the old subscription so the
      // microphone/translation union stays live across setting changes.
      const previousCleanup = this.translationCleanup
      const nextCleanup = this.session.translation.to(targetLanguage as TranscriptionLanguage, handler, {
        processing: engine === "local" ? "localOnly" : "preferLocal",
        engine,
      })
      this.translationCleanup = nextCleanup
      this.translationTarget = targetLanguage
      this.translationEngine = engine
      // A new listener gets its own unavailable notice if it still cannot run.
      this.setUnavailableReason(null)
      this.syncRecording()
      if (previousCleanup) {
        try {
          previousCleanup()
        } catch {
          /* ignore */
        }
      }
    } catch (err) {
      console.log(`LocalTranslation: translation subscribe failed for target=${targetLanguage} engine=${engine}`, err)
    }
  }

  private subscribeCloudStatus(): void {
    try {
      this.unsubs.push(
        this.session.cloud.onStatusChanged((status) => {
          this.cloudStatus = {...status}
          this.ui.send("translation:cloud-status", {...this.cloudStatus})
        }),
      )
    } catch (err) {
      console.log("LocalTranslation: cloud status subscribe failed", err)
    }
  }

  // ───────────────────────────────────────────────────────────────────────
  // Translation handling
  // ───────────────────────────────────────────────────────────────────────

  private setUnavailableReason(reason: string | null): void {
    if (reason === this.unavailableReason) return
    this.unavailableReason = reason
    try {
      this.ui?.send("translation:availability", {unavailableReason: reason})
    } catch {
      /* UI bus unavailable — the snapshot carries it on next open */
    }
  }

  /**
   * The host could not start this listener. Without handling, nothing
   * happens at all: no microphone, no text, no message.
   */
  private handleUnavailable(reason: string): void {
    console.log(`LocalTranslation: unavailable (${reason}) engine=${this.settings.translationEngine}`)
    // Offline-only builds never fall back to a cloud engine: reasons surface as-is.
    if (!this.offlineOnly && reason === ANDROID_LOCAL_UNAVAILABLE && this.settings.translationEngine === "local") {
      // On-device translation does not exist on Android: use Gemini Live, which
      // either runs or reports its own reason (no key) for the banner.
      void this.setTranslationEngine("auto")
      return
    }
    this.setUnavailableReason(reason)
  }

  private async handleTranslation(data: TranslationData): Promise<void> {
    const rich = data as RichTranslationData
    if (rich.unavailable) {
      this.handleUnavailable(rich.unavailableReason ?? "unknown")
      return
    }
    this.setUnavailableReason(null)
    const utteranceId: string | null = rich.utteranceId ?? null
    const speakerId: string | undefined = rich.speakerId

    const entry = this.createEntry(data, utteranceId, speakerId)

    if (utteranceId) {
      this.updateByUtteranceId(entry)
    } else {
      if (data.isFinal) {
        this.legacyReplaceInterim(entry)
      } else {
        this.legacyUpdateInterim(entry)
      }
    }
    if (entry.isFinal) {
      // Transcript: one entry per FINAL utterance — heard line then the
      // translation line, both timestamped on the audio clock. Interims are
      // never written.
      const t = mmss(this.recorder.elapsedMs())
      const heard = entry.originalText ?? entry.text
      this.recorder.noteLine(
        `[${t}] heard (${entry.sourceLanguage ?? "?"}): ${heard}\n` +
          `[${t}] translation (${entry.targetLanguage}): ${entry.text}\n`,
      )
    }

    this.ui.send("translation:live-translation", {
      type: entry.isFinal ? "final" : "interim",
      id: entry.id,
      utteranceId: entry.utteranceId,
      speaker: entry.speaker,
      text: entry.text,
      originalText: entry.originalText,
      sourceLanguage: entry.sourceLanguage,
      targetLanguage: entry.targetLanguage,
      timestamp: entry.timestamp,
    })

    // Glasses display: translation only, or translation + transcription
    // combined — the translation leads (it's what the wearer reads), with the
    // source-language transcription under it.
    //
    // Same-language passthrough events (the cloud emits speech ALREADY in the
    // target language as a transcription; source == target) always land in the
    // UI history above, but reach the glasses only in "Translation +
    // transcription" mode — same-language on the display is opt-in.
    const sameLanguage = isSameLanguagePassthrough(
      entry.sourceLanguage,
      entry.targetLanguage,
      rich.originalText,
      rich.provider,
    )
    if (sameLanguage && this.settings.glassesDisplayMode !== "both") return
    if (this.settings.glassesDisplayMode === "both") {
      this.processAndDisplaySplitBilingual(data.text ?? "", rich.originalText ?? "", data.isFinal, speakerId, sameLanguage)
    } else {
      this.processAndDisplay(data.text, data.isFinal, speakerId)
    }
  }

  private createEntry(
    data: TranslationData,
    utteranceId: string | null,
    speakerId: string | undefined,
  ): InternalTranslationEntry {
    const rich = data as RichTranslationData
    const id = utteranceId || this.randomId()
    return {
      id,
      utteranceId,
      speaker: this.formatSpeakerId(speakerId),
      text: data.text,
      originalText: rich.originalText,
      sourceLanguage: rich.sourceLanguage ?? rich.transcribeLanguage,
      targetLanguage: rich.targetLanguage ?? rich.translateLanguage ?? this.settings.targetLanguage,
      provider: rich.provider,
      timestamp: data.isFinal ? Date.now() : null,
      isFinal: data.isFinal,
      receivedAt: Date.now(),
    }
  }

  private formatSpeakerId(speakerId: string | undefined): string {
    if (!speakerId) return "Speaker 1"
    return `Speaker ${speakerId}`
  }

  private updateByUtteranceId(entry: InternalTranslationEntry): void {
    const existingIndex = this.translations.findIndex((t) => t.utteranceId === entry.utteranceId)
    if (existingIndex >= 0) {
      this.translations[existingIndex] = entry
    } else {
      this.translations.push(entry)
    }
    if (this.translations.length > this.maxTranslations) {
      const finals = this.translations.filter((t) => t.isFinal)
      const interims = this.translations.filter((t) => !t.isFinal)
      const maxFinals = this.maxTranslations - interims.length
      const trimmedFinals = finals.slice(-maxFinals)
      this.translations = [...trimmedFinals, ...interims]
    }
  }

  private legacyUpdateInterim(entry: InternalTranslationEntry): void {
    this.translations = this.translations.filter((t) => t.isFinal)
    this.translations.push(entry)
  }

  private legacyReplaceInterim(entry: InternalTranslationEntry): void {
    this.translations = this.translations.filter((t) => t.isFinal)
    this.translations.push(entry)
    if (this.translations.length > this.maxTranslations) {
      this.translations = this.translations.slice(-this.maxTranslations)
    }
  }

  private clearTranscripts(): void {
    this.translations = []
    this.ui.send("translation:translations-update", {translations: []})
  }

  private publicTranslations(): TranslationEntry[] {
    return this.translations.map((t) => ({
      id: t.id,
      utteranceId: t.utteranceId,
      speaker: t.speaker,
      text: t.text,
      originalText: t.originalText,
      sourceLanguage: t.sourceLanguage,
      targetLanguage: t.targetLanguage,
      timestamp: t.timestamp,
      isFinal: t.isFinal,
    }))
  }

  private randomId(): string {
    // crypto.randomUUID may not exist in the JSContext; fall back to a cheap id.
    try {
      const c = (globalThis as {crypto?: {randomUUID?: () => string}}).crypto
      if (c && typeof c.randomUUID === "function") return c.randomUUID()
    } catch {
      /* ignore */
    }
    return `tx-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`
  }

  // ───────────────────────────────────────────────────────────────────────
  // Display (DisplayManager port)
  // ───────────────────────────────────────────────────────────────────────

  private createFormatter(): void {
    this.formatter = new CaptionsFormatter()
    this.originalFormatter = new CaptionsFormatter()
    this.translationFormatter = new CaptionsFormatter()
  }

  /**
   * Reset active glasses display formatters when switching translation engine
   * or target language so stale partials/bands from the previous speech
   * direction (e.g. zh-TW -> bo vs bo -> zh-TW) never linger in the wrong band.
   * Preserves the phone transcript list history.
   */
  private resetActiveDisplayFormatters(): void {
    this.renderRevision++
    this.currentDisplayText = ""
    this.currentOriginalDisplayText = ""
    this.currentTranslationDisplayText = ""
    this.currentIsFinal = true
    this.lastSpeakerId = undefined
    this.createFormatter()
    this.broadcastDisplayPreview("", [""], true)
  }

  private applySettingsToDisplay(): void {
    this.refreshDisplay()
  }

  private refreshDisplay(): void {
    if (this.settings.glassesDisplayMode === "both") {
      if (this.currentOriginalDisplayText || this.currentTranslationDisplayText) {
        this.showSplitBilingualWall(this.currentOriginalDisplayText, this.currentTranslationDisplayText)
        return
      }
      const hasOrig = this.originalFormatter.getFinalTranscriptHistory().length > 0
      const hasTrans = this.translationFormatter.getFinalTranscriptHistory().length > 0
      if (!hasOrig && !hasTrans) {
        this.broadcastDisplayPreview("", [""], true)
        return
      }
      const origResult = this.originalFormatter.processTranscription("", true, undefined, false)
      const transResult = this.translationFormatter.processTranscription("", true, undefined, false)
      const cleanedOrig = this.cleanTranscriptText(origResult.displayText)
      const cleanedTrans = this.cleanTranscriptText(transResult.displayText)
      if (cleanedOrig || cleanedTrans) {
        this.showSplitBilingualWall(cleanedOrig, cleanedTrans)
      }
      return
    }

    if (this.currentDisplayText) {
      this.showTextWall(this.currentDisplayText)
      return
    }
    const history = this.formatter.getFinalTranscriptHistory()
    if (history.length === 0) {
      this.broadcastDisplayPreview("", [""], true)
      return
    }
    const result = this.formatter.processTranscription("", true, undefined, false)
    if (result.displayText.trim()) {
      const cleaned = this.cleanTranscriptText(result.displayText)
      this.showTextWall(cleaned)
    }
  }

  private processAndDisplay(text: string, isFinal: boolean, speakerId?: string): void {
    const speakerChanged = speakerId !== undefined && speakerId !== this.lastSpeakerId
    if (speakerChanged) {
      this.lastSpeakerId = speakerId
    }
    const result = this.formatter.processTranscription(text, isFinal, speakerId, speakerChanged)
    this.showOnGlasses(result.displayText, isFinal)
  }

  /**
   * Fixed top/bottom split bilingual rendering ("both" mode):
   * - Top band (`secondary`): rolling heard source transcription, dimmer (7/15)
   * - Bottom band (`text`): rolling target translation, max brightness (15/15)
   * Same-language passthroughs feed only the bright bottom band without duplicating
   * into the dim top band. Early interims where `originalText` streams ahead of a
   * lagging translation still update the top band without blanking prior translations.
   */
  private processAndDisplaySplitBilingual(
    translationText: string,
    originalText: string,
    isFinal: boolean,
    speakerId: string | undefined,
    sameLanguage: boolean,
  ): void {
    const speakerChanged = speakerId !== undefined && speakerId !== this.lastSpeakerId
    if (speakerChanged) {
      this.lastSpeakerId = speakerId
    }
    const effectiveOriginal = sameLanguage ? "" : originalText
    const origResult = effectiveOriginal.trim()
      ? this.originalFormatter.processTranscription(effectiveOriginal, isFinal, speakerId, speakerChanged)
      : this.originalFormatter.processTranscription("", isFinal, undefined, false)
    const transResult = translationText.trim()
      ? this.translationFormatter.processTranscription(translationText, isFinal, speakerId, speakerChanged)
      : this.translationFormatter.processTranscription("", isFinal, undefined, false)

    this.currentIsFinal = isFinal
    const cleanedOrig = this.cleanTranscriptText(origResult.displayText)
    const cleanedTrans = this.cleanTranscriptText(transResult.displayText)
    this.showSplitBilingualWall(cleanedOrig, cleanedTrans)
  }

  private showOnGlasses(text: string, isFinal: boolean): void {
    this.currentIsFinal = isFinal
    const cleaned = this.cleanTranscriptText(text)
    this.showTextWall(cleaned)
  }

  /**
   * "both" mode: two stacked bands, source on top and translation below,
   * separated by a thin horizontal firmware-font rule (`bilingual-divider`).
   *
   * Each band is its own firmware `text` element (Even G2 TextContainer, drawn
   * in the glasses' own font) so CJK/Latin/Cyrillic captions stay crisp and cost
   * no phone-side rasterization or image-tile uploads. Only a band whose text is
   * Tibetan (or whose language is Tibetan) falls back to `rich_text`, because the
   * G2 firmware font has no Tibetan glyphs (they render as `?`/boxes). The other
   * band stays firmware text, so e.g. Tibetan-In -> zh-TW keeps Chinese on the
   * firmware font. Firmware text has a single brightness level, so the two bands
   * are separated by position and the horizontal rule rather than the old
   * dim/bright two-tone render.
   */
  private showSplitBilingualWall(originalText: string, translationText: string): void {
    this.currentOriginalDisplayText = originalText
    this.currentTranslationDisplayText = translationText
    this.currentDisplayText = [originalText, translationText].filter(Boolean).join("\n")
    const revision = ++this.renderRevision
    const isFinal = this.currentIsFinal
    const d = this.session.capabilities?.display
    const canvasW = d?.width ?? d?.resolution?.width ?? 576
    const canvasH = d?.height ?? d?.resolution?.height ?? 288
    const showDivider = d?.canPosition !== false && canvasH >= BILINGUAL_DIVIDER_HEIGHT * 3
    const topH = showDivider ? Math.floor((canvasH - BILINGUAL_DIVIDER_HEIGHT) / 2) : Math.floor(canvasH / 2)
    const bottomY = showDivider ? topH + BILINGUAL_DIVIDER_HEIGHT : topH
    const bands = [
      {
        id: ORIGINAL_BAND_ID,
        text: originalText,
        tibetan: TIBETAN_SCRIPT_RE.test(originalText),
        y: 0,
        h: topH,
      },
      {
        id: TRANSLATION_ELEMENT_ID,
        text: translationText,
        tibetan: isTibetanLanguage(this.settings.targetLanguage) || TIBETAN_SCRIPT_RE.test(translationText),
        y: bottomY,
        h: canvasH - bottomY,
      },
    ]
    // Each bitmap band needs image tiles, so two Tibetan bands cannot coexist
    // as separate inline bitmaps; that (rare) case keeps the single two-tone
    // split_bilingual bitmap (which already draws its own hairline at y=98).
    let elements: RenderElement[]
    if (bands.every((band) => band.tibetan)) {
      elements = [
        {
          type: "rich_text",
          id: TRANSLATION_ELEMENT_ID,
          box: centeredBitmapBox({x: 0, y: 0, w: canvasW, h: canvasH}, canvasW, canvasH),
          text: translationText,
          spokenChars: translationText.length,
          secondary: originalText,
          style: {layout: "split_bilingual", dimLevel: 7, fontSize: 24},
        },
      ]
    } else {
      const bitmapMaxH = showDivider ? MIXED_BILINGUAL_BITMAP_MAX_H : 200
      const renderedBands = bands.map((band) =>
        band.tibetan
          ? this.tibetanBitmapElement(
              band.id,
              band.text,
              {x: 0, y: band.y, w: canvasW, h: band.h},
              canvasW,
              canvasH,
              bitmapMaxH,
            )
          : this.firmwareTextElement(band.id, band.text, {y: band.y, h: band.h}, canvasW),
      )
      elements = showDivider
        ? [renderedBands[0], this.bilingualDividerElement(topH, canvasW), renderedBands[1]]
        : renderedBands
    }
    void this.session.display.render(elements, {includeTextLayout: true}).then((result) => {
      if (revision !== this.renderRevision) return
      const lines = bands.flatMap((band) => {
        const laidOut = band.tibetan ? undefined : result?.textLayout?.[band.id]?.lines.map((line) => line.text)
        return (laidOut ?? band.text.split("\n")).filter(Boolean)
      })
      this.broadcastDisplayPreview(lines.join("\n"), lines.length > 0 ? lines : [""], isFinal)
    })
  }

  private textBandWidth(canvasW: number): number {
    const widthFraction = [0.7, 0.85, 1][this.settings.displayWidth] ?? 1
    return Math.round(canvasW * widthFraction)
  }

  /** Thin 1px horizontal rule separating top/bottom bilingual bands in firmware text. */
  private bilingualDividerElement(y: number, canvasW: number): RenderElement {
    const w = this.textBandWidth(canvasW)
    const usableW = Math.max(BILINGUAL_DIVIDER_ADVANCE_PX, w - G2_TEXT_HORIZONTAL_PADDING_PX)
    const count = Math.max(1, Math.floor(usableW / BILINGUAL_DIVIDER_ADVANCE_PX))
    return {
      type: "text",
      id: BILINGUAL_DIVIDER_ID,
      box: {x: 0, y, w, h: BILINGUAL_DIVIDER_HEIGHT},
      text: BILINGUAL_DIVIDER_CHAR.repeat(count),
      style: {
        maxLines: 1,
        breakMode: "character-no-hyphen",
      },
    }
  }

  /** A firmware-font text element: the default for every caption the G2 font can draw. */
  private firmwareTextElement(id: string, text: string, band: {y: number; h: number}, canvasW: number): RenderElement {
    return {
      type: "text",
      id,
      box: {x: 0, y: band.y, w: this.textBandWidth(canvasW), h: band.h},
      text,
      style: {
        maxLines: this.settings.displayLines,
        textWindow: "end",
        breakMode: this.settings.wordBreaking ? "character" : "word",
      },
    }
  }

  /**
   * Bitmap (`rich_text`) fallback, ONLY for Tibetan: the Even G2 firmware
   * TextContainer has no Tibetan glyphs, so Tibetan must be rasterized on the
   * phone. Full-bright inline mode (tail-anchored rolling captions). The native
   * renderer caps a rich_text box at 400x200, so the box is centred inside the
   * requested area.
   */
  private tibetanBitmapElement(
    id: string,
    text: string,
    area: {x: number; y: number; w: number; h: number},
    canvasW: number,
    canvasH: number,
    maxH = 200,
  ): RenderElement {
    return {
      type: "rich_text",
      id,
      box: centeredBitmapBox(area, canvasW, canvasH, maxH),
      text,
      spokenChars: text.length,
      upcoming: "",
      style: {
        layout: "inline",
        dimLevel: 7,
        fontSize: 22,
      },
    }
  }

  private showTextWall(text: string): void {
    this.currentDisplayText = text
    const revision = ++this.renderRevision
    const d = this.session.capabilities?.display
    const isFinal = this.currentIsFinal

    const canvasW = d?.width ?? d?.resolution?.width ?? 576
    const canvasH = d?.height ?? d?.resolution?.height ?? 288

    // Even G2 firmware TextContainer has no Tibetan glyphs (renders `?`/box mojibake).
    // Route any Tibetan target or Tibetan-script output through the 4-bit grayscale
    // BMP rich_text renderer (full-bright inline mode, 6 lines) instead of plain text.
    // Everything else (Latin, CJK, Cyrillic, ...) goes to the firmware font below.
    if (isTibetanLanguage(this.settings.targetLanguage) || TIBETAN_SCRIPT_RE.test(text)) {
      void this.session.display
        .render([
          this.tibetanBitmapElement(
            TRANSLATION_ELEMENT_ID,
            text,
            {x: 0, y: 0, w: canvasW, h: canvasH},
            canvasW,
            canvasH,
          ),
        ])
        .then(() => {
          if (revision !== this.renderRevision) return
          const lines = text.split("\n").filter(Boolean)
          this.broadcastDisplayPreview(lines.join("\n"), lines.length > 0 ? lines : [""], isFinal)
        })
      return
    }

    void this.session.display
      .render([this.firmwareTextElement(TRANSLATION_ELEMENT_ID, text, {y: 0, h: canvasH}, canvasW)], {
        includeTextLayout: true,
      })
      .then((result) => {
        if (revision !== this.renderRevision) return
        const lines = result.textLayout?.[TRANSLATION_ELEMENT_ID]?.lines.map((line) => line.text)
        if (lines) this.broadcastDisplayPreview(lines.join("\n"), lines, isFinal)
      })
  }

  private cleanTranscriptText(text: string): string {
    // Strip leading punctuation (Western + Chinese), preserving [N]: speaker labels.
    return text
      .split("\n")
      .map((line) => {
        const speakerLabelMatch = line.match(/^\[\d+\]:\s*/)
        if (speakerLabelMatch) {
          const label = speakerLabelMatch[0]
          const rest = line.substring(label.length)
          return label + rest.replace(/^[.,;:!?。，；：！？]+/, "").trim()
        }
        return line.replace(/^[.,;:!?。，；：！？]+/, "").trim()
      })
      .join("\n")
  }

  private broadcastDisplayPreview(text: string, lines: string[], isFinal: boolean): void {
    const preview: DisplayPreview = {text, lines, isFinal, timestamp: Date.now()}
    this.lastDisplayPreview = preview
    this.ui.send("translation:display-preview", preview)
  }
}
