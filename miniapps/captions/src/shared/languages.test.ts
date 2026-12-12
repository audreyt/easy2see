import {describe, expect, test} from "bun:test"

import {SUPPORTED_TRANSCRIPTION_LANGUAGES} from "../../../../cloud-v2/packages/protocol/src/languages"
import {LOCAL_LANGUAGES, engineFor, languagesFor, toLocalLanguageTag, unsupportedLanguages} from "./languages"

// Easy2See explicitly requests Apple Speech on-device lanes. The host's LocalTranslationLocales
//            speechLocaleIdentifier table maps these wire tags to Apple
//            recognizer ids (zh-HK reaches the zh-TW lane via the hant rule).
// If the host grows a locale the picker stays conservative until this list
// is updated on purpose.
// Preserve the original six base languages alongside the expanded Apple locales.
const BASE_CODES: Record<string, true> = {
  "en-US": true,
  "fr-FR": true,
  "de-DE": true,
  "es-ES": true,
  "zh-CN": true,
  "ko-KR": true,
}
const APPLE_CODES: Record<string, true> = {
  "ar-SA": true,
  "ca-ES": true,
  "cs-CZ": true,
  "da-DK": true,
  "de-DE": true,
  "el-GR": true,
  "en-US": true,
  "es-ES": true,
  "fi-FI": true,
  "fr-FR": true,
  "he-IL": true,
  "hi-IN": true,
  "hr-HR": true,
  "hu-HU": true,
  "id-ID": true,
  "it-IT": true,
  "ja-JP": true,
  "ko-KR": true,
  "ms-MY": true,
  "nb-NO": true,
  "nl-NL": true,
  "pl-PL": true,
  "pt-BR": true,
  "ro-RO": true,
  "ru-RU": true,
  "sk-SK": true,
  "sv-SE": true,
  "th-TH": true,
  "tr-TR": true,
  "uk-UA": true,
  "vi-VN": true,
  "zh-CN": true,
  "zh-TW": true,
  "zh-HK": true,
}
describe("local language table", () => {
  test("every picker entry is a valid registry language", () => {
    const registryCodes = new Set<string>(SUPPORTED_TRANSCRIPTION_LANGUAGES)
    for (const lang of LOCAL_LANGUAGES) {
      expect(registryCodes.has(lang.code)).toBe(true)
    }
  })

  test("every picker entry routes to an on-device engine", () => {
    for (const lang of LOCAL_LANGUAGES) {
      const engine = engineFor(lang.code)
      expect(engine).toBe("apple")
      expect(lang.code in APPLE_CODES).toBe(true)
    }
  })

  test("codes are unique and every base locale is offered", () => {
    const codes = LOCAL_LANGUAGES.map((l) => l.code)
    expect(new Set(codes).size).toBe(codes.length)
    for (const code of Object.keys(BASE_CODES)) {
      expect(codes).toContain(code)
    }
  })

  test("Traditional Chinese is offered as zh-TW / zh-HK, not mislabeled", () => {
    const zhTW = LOCAL_LANGUAGES.find((l) => l.code === "zh-TW")
    const zhHK = LOCAL_LANGUAGES.find((l) => l.code === "zh-HK")
    const zhCN = LOCAL_LANGUAGES.find((l) => l.code === "zh-CN")
    expect(zhTW?.name).toBe("Mandarin (Taiwan)")
    expect(zhTW?.nativeName).toBe("臺灣華文")
    expect(zhHK?.name).toContain("Traditional")
    expect(zhCN?.name).toContain("Simplified")
    // zh-TW/zh-HK need the Apple route (or a host download), never Sherpa.
    expect(engineFor("zh-TW")).toBe("apple")
    expect(engineFor("zh-HK")).toBe("apple")
    expect(engineFor("zh-CN")).toBe("apple")
  })

  test("Apple Speech entries do not request a separate Sherpa model download", () => {
    for (const lang of LOCAL_LANGUAGES) {
      expect(lang.needsDownload).toBe(false)
    }
    expect(engineFor("auto")).toBe("apple")
  })
})

describe("Android language list", () => {
  test("offers only languages Sherpa has a model for, as downloads", () => {
    const android = languagesFor("android")
    expect(android.map((l) => l.code)).toEqual(["zh-CN", "en-US", "fr-FR", "de-DE", "ko-KR", "ru-RU", "es-ES"])
    expect(android.every((l) => l.engine === "sherpa" && l.needsDownload)).toBe(true)
    expect(languagesFor("ios")).toBe(LOCAL_LANGUAGES)
    expect(languagesFor(undefined)).toBe(LOCAL_LANGUAGES)
  })

  test("Traditional Chinese has no Android model and is reported, not relabeled", () => {
    expect(unsupportedLanguages("android", ["zh-TW", "zh-HK", "zh-Hant", "ja-JP", "fr", "zh-CN", "auto"])).toEqual([
      "zh-TW",
      "zh-HK",
      "zh-Hant",
      "ja-JP",
    ])
    expect(unsupportedLanguages("ios", ["zh-TW", "ja-JP"])).toEqual([])
  })
})

describe("toLocalLanguageTag", () => {
  test("normalizes stored codes and names to registry tags", () => {
    expect(toLocalLanguageTag("zh-Hant")).toBe("zh-TW")
    expect(toLocalLanguageTag("zh-Hans")).toBe("zh-CN")
    expect(toLocalLanguageTag("fr")).toBe("fr-FR")
    expect(toLocalLanguageTag("en")).toBe("en-US")
    expect(toLocalLanguageTag("zh-TW")).toBe("zh-TW")
  })

  test("rejects languages no on-device engine can serve", () => {
    expect(toLocalLanguageTag("sw")).toBeNull() // Swahili — cloud only
    expect(toLocalLanguageTag("Chinese (Pinyin)")).toBeNull()
    expect(toLocalLanguageTag("auto")).toBeNull()
    expect(toLocalLanguageTag(undefined)).toBeNull()
    expect(toLocalLanguageTag("")).toBeNull()
  })
})
