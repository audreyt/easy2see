import {chineseScript} from "../../shared/languages"
import {
  OFFLINE_LMT_MODEL_NAMES,
  OFFLINE_TARGET_CODES,
  normalizeOfflineTarget,
  offlineSourceLanguage,
} from "../../shared/offlineLanguages"

export {offlineSourceLanguage} from "../../shared/offlineLanguages"

export interface Language {
  code: string
  name: string
  nativeName?: string
  flag: string
}

/**
 * The picker includes the cloud provider's languages and Tibetan, which requires
 * the explicit Gemini engine. Keep the picker complete: the previous local-miniapp port accidentally
 * replaced the provider-backed list with only 11 popular languages (later 12
 * when Vietnamese was added).
 *
 * Codes are the platform registry's subscription tags
 * (SUPPORTED_TRANSCRIPTION_LANGUAGES): bare codes canonicalize to the
 * registry default ("zh" -> "zh-CN"), so Chinese is split into its two
 * registry tags — "zh-CN" (Simplified) and "zh-TW" (Traditional). "zh-Hant"
 * is NOT a valid subscription tag and would throw at subscribe time.
 */
export const TARGET_LANGUAGES: Language[] = [
  {code: "en", name: "English", nativeName: "English", flag: "🇺🇸"},
  {code: "de", name: "German", nativeName: "Deutsch", flag: "🇩🇪"},
  {code: "fr", name: "French", nativeName: "Français", flag: "🇫🇷"},
  {code: "ja", name: "Japanese", nativeName: "日本語", flag: "🇯🇵"},
  {code: "af", name: "Afrikaans", nativeName: "Afrikaans", flag: "🇿🇦"},
  {code: "sq", name: "Albanian", nativeName: "Shqip", flag: "🇦🇱"},
  {code: "ar", name: "Arabic", nativeName: "العربية", flag: "🇸🇦"},
  {code: "az", name: "Azerbaijani", nativeName: "Azərbaycan", flag: "🇦🇿"},
  {code: "eu", name: "Basque", nativeName: "Euskara", flag: "🇪🇸"},
  {code: "be", name: "Belarusian", nativeName: "Беларуская", flag: "🇧🇾"},
  {code: "bn", name: "Bengali", nativeName: "বাংলা", flag: "🇧🇩"},
  {code: "bs", name: "Bosnian", nativeName: "Bosanski", flag: "🇧🇦"},
  {code: "bg", name: "Bulgarian", nativeName: "Български", flag: "🇧🇬"},
  {code: "ca", name: "Catalan", nativeName: "Català", flag: "🇪🇸"},
  {code: "zh-CN", name: "Chinese (Simplified)", nativeName: "简体中文", flag: "🇨🇳"},
  {code: "hr", name: "Croatian", nativeName: "Hrvatski", flag: "🇭🇷"},
  {code: "cs", name: "Czech", nativeName: "Čeština", flag: "🇨🇿"},
  {code: "da", name: "Danish", nativeName: "Dansk", flag: "🇩🇰"},
  {code: "nl", name: "Dutch", nativeName: "Nederlands", flag: "🇳🇱"},
  {code: "et", name: "Estonian", nativeName: "Eesti", flag: "🇪🇪"},
  {code: "fi", name: "Finnish", nativeName: "Suomi", flag: "🇫🇮"},
  {code: "gl", name: "Galician", nativeName: "Galego", flag: "🇪🇸"},
  {code: "el", name: "Greek", nativeName: "Ελληνικά", flag: "🇬🇷"},
  {code: "gu", name: "Gujarati", nativeName: "ગુજરાતી", flag: "🇮🇳"},
  {code: "he", name: "Hebrew", nativeName: "עברית", flag: "🇮🇱"},
  {code: "hi", name: "Hindi", nativeName: "हिन्दी", flag: "🇮🇳"},
  {code: "hu", name: "Hungarian", nativeName: "Magyar", flag: "🇭🇺"},
  {code: "id", name: "Indonesian", nativeName: "Bahasa Indonesia", flag: "🇮🇩"},
  {code: "it", name: "Italian", nativeName: "Italiano", flag: "🇮🇹"},
  {code: "kn", name: "Kannada", nativeName: "ಕನ್ನಡ", flag: "🇮🇳"},
  {code: "kk", name: "Kazakh", nativeName: "Қазақ тілі", flag: "🇰🇿"},
  {code: "ko", name: "Korean", nativeName: "한국어", flag: "🇰🇷"},
  {code: "lv", name: "Latvian", nativeName: "Latviešu", flag: "🇱🇻"},
  {code: "lt", name: "Lithuanian", nativeName: "Lietuvių", flag: "🇱🇹"},
  {code: "mk", name: "Macedonian", nativeName: "Македонски", flag: "🇲🇰"},
  {code: "ms", name: "Malay", nativeName: "Bahasa Melayu", flag: "🇲🇾"},
  {code: "ml", name: "Malayalam", nativeName: "മലയാളം", flag: "🇮🇳"},
  {code: "zh-TW", name: "Mandarin (Taiwan)", nativeName: "臺灣華文", flag: "🇹🇼"},
  {code: "mr", name: "Marathi", nativeName: "मराठी", flag: "🇮🇳"},
  {code: "no", name: "Norwegian", nativeName: "Norsk", flag: "🇳🇴"},
  {code: "fa", name: "Persian", nativeName: "فارسی", flag: "🇮🇷"},
  {code: "pl", name: "Polish", nativeName: "Polski", flag: "🇵🇱"},
  {code: "pt", name: "Portuguese", nativeName: "Português", flag: "🇵🇹"},
  {code: "pa", name: "Punjabi", nativeName: "ਪੰਜਾਬੀ", flag: "🇮🇳"},
  {code: "ro", name: "Romanian", nativeName: "Română", flag: "🇷🇴"},
  {code: "ru", name: "Russian", nativeName: "Русский", flag: "🇷🇺"},
  {code: "sr", name: "Serbian", nativeName: "Српски", flag: "🇷🇸"},
  {code: "sk", name: "Slovak", nativeName: "Slovenčina", flag: "🇸🇰"},
  {code: "sl", name: "Slovenian", nativeName: "Slovenščina", flag: "🇸🇮"},
  {code: "es", name: "Spanish", nativeName: "Español", flag: "🇪🇸"},
  {code: "sw", name: "Swahili", nativeName: "Kiswahili", flag: "🇰🇪"},
  {code: "sv", name: "Swedish", nativeName: "Svenska", flag: "🇸🇪"},
  {code: "tl", name: "Tagalog", nativeName: "Tagalog", flag: "🇵🇭"},
  {code: "ta", name: "Tamil", nativeName: "தமிழ்", flag: "🇮🇳"},
  {code: "te", name: "Telugu", nativeName: "తెలుగు", flag: "🇮🇳"},
  {code: "th", name: "Thai", nativeName: "ไทย", flag: "🇹🇭"},
  {code: "bo", name: "Tibetan", nativeName: "བོད་ཡིག", flag: "🏔️"},
  {code: "tr", name: "Turkish", nativeName: "Türkçe", flag: "🇹🇷"},
  {code: "uk", name: "Ukrainian", nativeName: "Українська", flag: "🇺🇦"},
  {code: "ur", name: "Urdu", nativeName: "اردو", flag: "🇵🇰"},
  {code: "vi", name: "Vietnamese", nativeName: "Tiếng Việt", flag: "🇻🇳"},
  {code: "cy", name: "Welsh", nativeName: "Cymraeg", flag: "🏴󠁧󠁢󠁷󠁬󠁳󠁿"},
]

/**
 * Look up a language by code. Exact tag match first ("zh-TW" -> Traditional),
 * then a script-aware Chinese check so Traditional-script tags the picker
 * doesn't list verbatim ("zh-HK", "zh-Hant") still resolve to the Traditional
 * entry, then the primary subtag so canonicalized tags ("es-ES" -> "es",
 * stored "zh" -> Simplified) resolve to a flag and name instead of falling
 * back to the raw code + white flag.
 */
export function findLanguage(code: string): Language | undefined {
  const tag = (code ?? "").toLowerCase()
  const exact = TARGET_LANGUAGES.find((l) => l.code.toLowerCase() === tag)
  if (exact) return exact
  const script = chineseScript(code)
  if (script) return TARGET_LANGUAGES.find((l) => chineseScript(l.code) === script)
  const primary = tag.split("-")[0]
  return TARGET_LANGUAGES.find((l) => l.code.split("-")[0].toLowerCase() === primary)
}

export function getLanguageName(code: string): string {
  if (/^zh-(?:hant-)?(?:hk|mo)$|^zh-hant$/i.test(code)) return "Chinese (Traditional)"
  return findLanguage(code)?.name || code
}

export function getFlagEmoji(code: string): string {
  return findLanguage(code)?.flag || "🏳️"
}

const OFFLINE_DISPLAY_NAME_OVERRIDES: Record<string, string> = {
  "zh-CN": "Chinese (Simplified)",
  "zh-TW": "Mandarin (Taiwan)",
}

/** Picker entries for the offline-only build: exactly the supported targets, in picker order. */
export const OFFLINE_LANGUAGES: Language[] = [...OFFLINE_TARGET_CODES]
  .map((code) => {
    const base = TARGET_LANGUAGES.find((l) => l.code === code)
    return {
      code,
      name: OFFLINE_DISPLAY_NAME_OVERRIDES[code] ?? OFFLINE_LMT_MODEL_NAMES[code] ?? base?.name ?? code,
      nativeName: base?.nativeName,
      flag: base?.flag ?? "🏳️",
    }
  })
  .sort(
    (a, b) =>
      TARGET_LANGUAGES.findIndex((l) => l.code === a.code) - TARGET_LANGUAGES.findIndex((l) => l.code === b.code),
  )

export function findOfflineLanguage(code: string): Language | undefined {
  const canonical = normalizeOfflineTarget(code)
  return canonical ? OFFLINE_LANGUAGES.find((l) => l.code === canonical) : undefined
}

export function getOfflineLanguageName(code: string): string {
  return findOfflineLanguage(code)?.name || getLanguageName(code)
}

/** Display name of the input language for an offline target (Mandarin (Taiwan) only for en). */
export function getOfflineSourceLanguageName(targetCode: string): string {
  return offlineSourceLanguage(targetCode) === "zh-TW" ? "Mandarin (Taiwan)" : "English"
}
