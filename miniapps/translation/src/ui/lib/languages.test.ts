import {describe, expect, test} from "bun:test"

import {
  OFFLINE_LANGUAGES,
  TARGET_LANGUAGES,
  findOfflineLanguage,
  getFlagEmoji,
  getLanguageName,
  getOfflineLanguageName,
  getOfflineSourceLanguageName,
} from "./languages"

describe("language lookup", () => {
  test("puts preferred targets first and keeps the remaining languages alphabetical", () => {
    expect(TARGET_LANGUAGES.slice(0, 4).map(({code}) => code)).toEqual(["en", "de", "fr", "ja"])
    const remainingNames = TARGET_LANGUAGES.slice(4).map(({name}) => name)
    expect(remainingNames).toEqual([...remainingNames].sort())
    expect(new Set(TARGET_LANGUAGES.map(({code}) => code)).size).toBe(62)
  })

  test("offers the complete translation language set including Tibetan", () => {
    expect(TARGET_LANGUAGES).toHaveLength(62)
    expect(TARGET_LANGUAGES.map(({code}) => code)).toEqual(
      expect.arrayContaining(["af", "bn", "bo", "he", "ru", "sw", "th", "uk", "ur", "cy"]),
    )
    expect(TARGET_LANGUAGES.every(({flag}) => flag && flag !== "🏳️")).toBe(true)
  })

  test("resolves Tibetan (bo and bo-IN) with Tibetan script and neutral flag", () => {
    const tibetan = TARGET_LANGUAGES.find((l) => l.code === "bo")
    expect(tibetan?.nativeName).toBe("བོད་ཡིག")
    expect(getLanguageName("bo")).toBe("Tibetan")
    expect(getLanguageName("bo-IN")).toBe("Tibetan")
    expect(getFlagEmoji("bo")).toBe("🏔️")
    expect(getFlagEmoji("bo-IN")).toBe("🏔️")
  })

  test("lists Traditional Chinese (zh-TW) separately from Simplified (zh-CN)", () => {
    const codes = TARGET_LANGUAGES.map(({code}) => code)
    expect(codes).toContain("zh-TW")
    expect(codes).toContain("zh-CN")
    expect(codes).not.toContain("zh") // bare zh is ambiguous — the registry canonicalizes it to zh-CN
    const traditional = TARGET_LANGUAGES.find((l) => l.code === "zh-TW")
    expect(traditional?.nativeName).toBe("臺灣華文")
    expect(getLanguageName("zh-TW")).toBe("Mandarin (Taiwan)")
    expect(getFlagEmoji("zh-TW")).toBe("🇹🇼")
    expect(getLanguageName("zh-CN")).toBe("Chinese (Simplified)")
    expect(getFlagEmoji("zh-CN")).toBe("🇨🇳")
  })

  test("Chinese tags resolve by written form, not just the zh primary subtag", () => {
    // Registry tags and provider-emitted script forms must not collapse to
    // the Simplified entry.
    expect(getLanguageName("zh-HK")).toBe("Chinese (Traditional)")
    expect(getLanguageName("zh-Hant")).toBe("Chinese (Traditional)")
    expect(getLanguageName("zh-Hant-TW")).toBe("Mandarin (Taiwan)")
    expect(getLanguageName("zh-Hans")).toBe("Chinese (Simplified)")
    // Bare "zh" canonicalizes to zh-CN in the platform registry.
    expect(getLanguageName("zh")).toBe("Chinese (Simplified)")
  })

  test("resolves bare codes", () => {
    expect(getLanguageName("es")).toBe("Spanish")
    expect(getFlagEmoji("es")).toBe("🇪🇸")
  })

  test("resolves BCP-47 tags by primary subtag (not the white-flag fallback)", () => {
    expect(getLanguageName("es-ES")).toBe("Spanish")
    expect(getFlagEmoji("es-ES")).toBe("🇪🇸")
    expect(getLanguageName("en-US")).toBe("English")
    expect(getFlagEmoji("en-US")).toBe("🇺🇸")
    expect(getFlagEmoji("PT-BR")).toBe("🇵🇹")
  })

  test("offline picker offers exactly the supported targets with flags", () => {
    expect(OFFLINE_LANGUAGES).toHaveLength(44)
    expect(new Set(OFFLINE_LANGUAGES.map(({code}) => code)).size).toBe(44)
    expect(OFFLINE_LANGUAGES.map(({code}) => code)).toEqual(
      expect.arrayContaining(["en", "zh-CN", "zh-TW", "bo", "el", "he", "no", "vi"]),
    )
    for (const code of ["af", "cy", "gu"]) {
      expect(OFFLINE_LANGUAGES.map(({code: c}) => c)).not.toContain(code)
    }
    expect(OFFLINE_LANGUAGES.every(({flag}) => flag && flag !== "🏳️")).toBe(true)
  })

  test("offline names come from the LMT inventory, keeping the Chinese split", () => {
    expect(getOfflineLanguageName("el")).toBe("Modern Greek")
    expect(getOfflineLanguageName("he")).toBe("Modern Hebrew")
    expect(getOfflineLanguageName("no")).toBe("Norwegian Bokmål")
    expect(getOfflineLanguageName("zh-CN")).toBe("Chinese (Simplified)")
    expect(getOfflineLanguageName("bo")).toBe("Tibetan")
    const taiwan = findOfflineLanguage("zh-TW")
    expect(taiwan?.name).toBe("Mandarin (Taiwan)")
    expect(taiwan?.nativeName).toBe("臺灣華文")
    expect(taiwan?.flag).toBe("🇹🇼")
  })

  test("offline lookup canonicalizes region and script variants, nothing else", () => {
    expect(findOfflineLanguage("bo-IN")?.code).toBe("bo")
    expect(findOfflineLanguage("en-US")?.code).toBe("en")
    expect(findOfflineLanguage("zh-Hant-TW")?.code).toBe("zh-TW")
    expect(findOfflineLanguage("af")).toBeUndefined()
    expect(findOfflineLanguage("xx-YY")).toBeUndefined()
  })

  test("offline input language is Mandarin (Taiwan) only for the en target", () => {
    expect(getOfflineSourceLanguageName("en")).toBe("Mandarin (Taiwan)")
    expect(getOfflineSourceLanguageName("en-US")).toBe("Mandarin (Taiwan)")
    expect(getOfflineSourceLanguageName("zh-TW")).toBe("English")
    expect(getOfflineSourceLanguageName("bo")).toBe("English")
    expect(getOfflineSourceLanguageName("de")).toBe("English")
  })

  test("unknown codes fall back to the raw code and white flag", () => {
    expect(getLanguageName("xx-YY")).toBe("xx-YY")
    expect(getFlagEmoji("xx-YY")).toBe("🏳️")
  })
})
