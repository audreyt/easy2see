/**
 * Shared local-language table referenced by BOTH the background JSContext and
 * the UI WebView (same build-time inlining rule as shared/types.ts).
 *
 * Easy2See captions request processing: "localOnly", engine: "apple".
 * Apple Speech uses requiresOnDeviceRecognition; Traditional Chinese
 * locales retain their script instead of using Sherpa's Simplified model.
 * These entries do not require the separate Sherpa model download.
 *
 * Codes are the platform registry's subscription tags
 * (SUPPORTED_TRANSCRIPTION_LANGUAGES): bare codes canonicalize to the
 * registry default, so Chinese is split into zh-CN / zh-TW / zh-HK and
 * Portuguese/Norwegian/Arabic use the registry tags that match Apple's
 * recognizer ids (pt-BR, nb-NO, ar-SA).
 */

export type LocalSpeechEngine = "sherpa" | "apple"

export interface LocalLanguage {
  /** Registry subscription tag passed to transcription.forLanguage. */
  code: string
  name: string
  nativeName?: string
  flag: string
  /** The on-device engine requested by Easy2See captions. */
  engine: LocalSpeechEngine
  /** True when the engine needs a one-time model download before it can run. */
  needsDownload: boolean
}

const apple = (code: string, name: string, nativeName: string, flag: string): LocalLanguage => ({
  code,
  name,
  nativeName,
  flag,
  engine: "apple",
  needsDownload: false,
})

/**
 * Every language that can run on-device, sorted by English name. Anything not
 * listed here has no local route and must not be offered — a picker entry
 * that silently produces no transcript is worse than no entry.
 */
export const LOCAL_LANGUAGES: LocalLanguage[] = [
  apple("ar-SA", "Arabic", "العربية", "🇸🇦"),
  apple("ca-ES", "Catalan", "Català", "🇪🇸"),
  apple("zh-CN", "Chinese (Simplified)", "简体中文", "🇨🇳"),
  apple("zh-TW", "Chinese (Traditional)", "繁體中文", "🇹🇼"),
  apple("zh-HK", "Chinese (Traditional, Hong Kong)", "繁體中文", "🇭🇰"),
  apple("hr-HR", "Croatian", "Hrvatski", "🇭🇷"),
  apple("cs-CZ", "Czech", "Čeština", "🇨🇿"),
  apple("da-DK", "Danish", "Dansk", "🇩🇰"),
  apple("nl-NL", "Dutch", "Nederlands", "🇳🇱"),
  apple("en-US", "English", "English", "🇺🇸"),
  apple("fi-FI", "Finnish", "Suomi", "🇫🇮"),
  apple("fr-FR", "French", "Français", "🇫🇷"),
  apple("de-DE", "German", "Deutsch", "🇩🇪"),
  apple("el-GR", "Greek", "Ελληνικά", "🇬🇷"),
  apple("he-IL", "Hebrew", "עברית", "🇮🇱"),
  apple("hi-IN", "Hindi", "हिन्दी", "🇮🇳"),
  apple("hu-HU", "Hungarian", "Magyar", "🇭🇺"),
  apple("id-ID", "Indonesian", "Bahasa Indonesia", "🇮🇩"),
  apple("it-IT", "Italian", "Italiano", "🇮🇹"),
  apple("ja-JP", "Japanese", "日本語", "🇯🇵"),
  apple("ko-KR", "Korean", "한국어", "🇰🇷"),
  apple("ms-MY", "Malay", "Bahasa Melayu", "🇲🇾"),
  apple("nb-NO", "Norwegian", "Norsk", "🇳🇴"),
  apple("pl-PL", "Polish", "Polski", "🇵🇱"),
  apple("pt-BR", "Portuguese", "Português", "🇧🇷"),
  apple("ro-RO", "Romanian", "Română", "🇷🇴"),
  apple("ru-RU", "Russian", "Русский", "🇷🇺"),
  apple("sk-SK", "Slovak", "Slovenčina", "🇸🇰"),
  apple("es-ES", "Spanish", "Español", "🇪🇸"),
  apple("sv-SE", "Swedish", "Svenska", "🇸🇪"),
  apple("th-TH", "Thai", "ไทย", "🇹🇭"),
  apple("tr-TR", "Turkish", "Türkçe", "🇹🇷"),
  apple("uk-UA", "Ukrainian", "Українська", "🇺🇦"),
  apple("vi-VN", "Vietnamese", "Tiếng Việt", "🇻🇳"),
]

/**
 * Languages with a Sherpa model on Android (STTModelManager: en, fr, de, es, zh, ko, ru). The
 * host resolves Captions' "apple" request to Sherpa there. Sherpa's zh model is Simplified only:
 * Android has no zh-TW or zh-HK, and nothing here converts Simplified output to Traditional.
 */
const ANDROID_SHERPA_CODES = ["en-US", "fr-FR", "de-DE", "es-ES", "zh-CN", "ko-KR", "ru-RU"]

const ANDROID_LANGUAGES: LocalLanguage[] = LOCAL_LANGUAGES.filter((l) => ANDROID_SHERPA_CODES.includes(l.code)).map(
  (l) => ({...l, engine: "sherpa", needsDownload: true}),
)

/** The languages the picker offers on a host platform (`window.MentraOS.platform`). */
export function languagesFor(platform: string | undefined): LocalLanguage[] {
  return platform === "android" ? ANDROID_LANGUAGES : LOCAL_LANGUAGES
}

/** Stored language and hints that have no on-device model on this platform ("auto" is never listed). */
export function unsupportedLanguages(platform: string | undefined, codes: string[]): string[] {
  const offered = languagesFor(platform)
  return codes.filter((code) => {
    if (code === "auto") return false
    const tag = toLocalLanguageTag(code)
    return !offered.some((l) => l.code === tag)
  })
}

/** Traditional-script markers: explicit Hant, or a Traditional-script region. */
const TRADITIONAL_ZH_SUBTAGS: Record<string, true> = {hant: true, tw: true, hk: true, mo: true}

/**
 * Which written form of Chinese a BCP-47 tag denotes, or null for non-Chinese
 * tags. "zh", "zh-CN", "zh-Hans", "zh-SG" -> "hans"; "zh-TW", "zh-HK",
 * "zh-MO", "zh-Hant", "zh-Hant-TW" -> "hant". Bare "zh" defaults to "hans"
 * because the platform registry canonicalizes "zh" -> "zh-CN".
 */
export function chineseScript(code: string | undefined): "hans" | "hant" | null {
  const subtags = (code ?? "").toLowerCase().split("-")
  if (subtags[0] !== "zh") return null
  return subtags.slice(1).some((s) => TRADITIONAL_ZH_SUBTAGS[s]) ? "hant" : "hans"
}

/**
 * Normalize a stored/entered language value to a local subscription tag, or
 * null when nothing on-device can serve it. Exact tag first, then the
 * script-aware Chinese check (zh-Hant/zh-MO -> zh-TW, zh/zh-Hans -> zh-CN),
 * then the primary subtag ("en" -> "en-US").
 */
export function toLocalLanguageTag(code: string | undefined): string | null {
  const tag = (code ?? "").trim()
  if (!tag) return null
  const exact = LOCAL_LANGUAGES.find((l) => l.code.toLowerCase() === tag.toLowerCase())
  if (exact) return exact.code
  const script = chineseScript(tag)
  if (script) return script === "hant" ? "zh-TW" : "zh-CN"
  const primary = tag.toLowerCase().split("-")[0]
  return LOCAL_LANGUAGES.find((l) => l.code.split("-")[0].toLowerCase() === primary)?.code ?? null
}

/** True when the tag can be served by an on-device engine. */
export function isLocalLanguageTag(code: string | undefined): boolean {
  return toLocalLanguageTag(code) !== null
}

/**
 * Engine requested by Easy2See for both pinned languages and auto-detection.
 */
export function engineFor(code: string | undefined): LocalSpeechEngine {
  const tag = toLocalLanguageTag(code)
  if (!tag) return "apple"
  return LOCAL_LANGUAGES.find((l) => l.code === tag)?.engine ?? "apple"
}
