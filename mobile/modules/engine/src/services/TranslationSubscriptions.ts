import {readSpeechProcessing, translationRoutePatterns, type SpeechProcessing} from "./TranscriptionRouting"

export type TranslationEngine = "local" | "auto" | "tibetan_in"
export type TranslationProvider = "apple-local" | "android-local" | "gemini-live" | "gemini-tibetan-in"

export function isLocalTranslationProvider(provider: unknown): boolean {
  return provider === "apple-local" || provider === "android-local"
}

export interface TranslationListener {
  readonly id: string
  readonly stream: string
  readonly processing: SpeechProcessing
  readonly engine: TranslationEngine
  readonly legacy?: boolean
}

/** Parse the bridge once; privacy-sensitive unknown engines are rejected. */
export function translationRegistrations(
  registered: unknown,
  entries: readonly (string | {stream: string; processing?: unknown; forceLocal?: unknown; includeCloud?: unknown; engine?: unknown})[],
): TranslationListener[] {
  const streams = new Set(entries.map((entry) => typeof entry === "string" ? entry : entry.stream))
  const listeners: TranslationListener[] = []
  const parse = (value: {id: string; stream: string; processing?: unknown; forceLocal?: unknown; engine?: unknown}, legacy = false) => {
    const processing = readSpeechProcessing(value)
    const engine = value.engine ?? "local"
    if (engine !== "local" && engine !== "auto" && engine !== "tibetan_in") {
      throw new Error("Unknown translation engine")
    }
    if (processing === "localOnly" && engine !== "local") {
      throw new Error("localOnly translation requires engine local; Gemini processes audio over the network")
    }
    listeners.push({...value, processing, engine, ...(legacy ? {legacy: true} : {})})
  }
  for (const value of Array.isArray(registered) ? registered : []) {
    if (typeof value !== "object" || value === null) continue
    if (typeof value.id !== "string" || typeof value.stream !== "string") continue
    if (!streams.has(value.stream) || !value.stream.startsWith("translation:")) continue
    parse(value)
  }
  const covered = new Set(listeners.map(({stream}) => stream))
  for (const entry of entries) {
    const value = typeof entry === "string" ? {stream: entry} : entry
    if (!value.stream.startsWith("translation:") || covered.has(value.stream)) continue
    const processing = readSpeechProcessing(value)
    parse({...value, id: `legacy:${processing}:${value.stream}`}, true)
    if (value.processing === undefined && value.forceLocal === true && value.includeCloud === true) {
      parse({id: `legacy:preferCloud:${value.stream}`, stream: value.stream}, true)
    }
  }
  return listeners
}

/** One native translation pipeline: a strict listener always excludes network engines. */
export function translationEngineFor(listeners: readonly TranslationListener[]): TranslationEngine {
  if (listeners.some(({processing}) => processing === "localOnly")) return "local"
  if (listeners.some(({engine}) => engine === "tibetan_in")) return "tibetan_in"
  return listeners.some(({engine}) => engine === "auto") ? "auto" : "local"
}

export function translationUsesNative(listener: TranslationListener, engine: TranslationEngine): boolean {
  return listener.processing !== "preferCloud" && listener.engine === engine
}

export function translationNeedsCloud(listener: TranslationListener, nativeReady: boolean, engine: TranslationEngine): boolean {
  if (listener.processing === "localOnly") return false
  // An explicit native network mode must not silently switch providers while
  // another listener owns the single native pipeline.
  if (listener.processing === "preferLocal" && listener.engine !== "local" && listener.engine !== engine) return false
  return listener.processing === "preferCloud" || !nativeReady || listener.engine !== engine
}

/** Provider, not native event name, establishes the processing boundary. */
export function translationDelivery(
  listener: TranslationListener,
  event: {stream: string; native: boolean; provider?: unknown},
  state: {ready: boolean; engine: TranslationEngine},
): boolean {
  if (!translationRoutePatterns(event.stream).includes(listener.stream)) return false
  if (!event.native) return translationNeedsCloud(listener, state.ready, state.engine)
  if (!state.ready || !translationUsesNative(listener, state.engine)) return false
  switch (listener.engine) {
    case "local": return isLocalTranslationProvider(event.provider)
    case "auto": return isLocalTranslationProvider(event.provider) || event.provider === "gemini-live"
    case "tibetan_in": return event.provider === "gemini-tibetan-in"
  }
}
