import {describe, expect, test} from "bun:test"

import {
  OFFLINE_DEFAULT_TARGET_CODE,
  OFFLINE_TARGET_CODES,
  isSupportedOfflineTarget,
  normalizeOfflineTarget,
  offlineSourceLanguage,
  offlineTargetModelName,
  resolveOfflineTarget,
} from "./offlineLanguages"

describe("offline supported targets", () => {
  test("has no duplicates and includes the zh-TW Sotto special case", () => {
    expect(OFFLINE_DEFAULT_TARGET_CODE).toBe("zh-TW")
    expect(new Set(OFFLINE_TARGET_CODES).size).toBe(OFFLINE_TARGET_CODES.length)
    expect(OFFLINE_TARGET_CODES).toContain("zh-TW")
    expect(OFFLINE_TARGET_CODES).toContain("bo")
    expect(OFFLINE_TARGET_CODES).toContain("zh-CN")
  })

  test("excludes picker languages with no offline model", () => {
    for (const code of ["af", "sq", "eu", "be", "ca", "cy", "gu", "kn", "lv", "ml", "pa", "sr", "sl"]) {
      expect(isSupportedOfflineTarget(code)).toBe(false)
    }
  })

  test("resolves LMT model names for supported targets", () => {
    expect(offlineTargetModelName("el")).toBe("Modern Greek")
    expect(offlineTargetModelName("he")).toBe("Modern Hebrew")
    expect(offlineTargetModelName("no")).toBe("Norwegian Bokmål")
    expect(offlineTargetModelName("bo")).toBe("Tibetan")
    expect(offlineTargetModelName("zh-TW")).toBeNull()
    expect(offlineTargetModelName("af")).toBeNull()
  })
})

describe("normalizeOfflineTarget", () => {
  test.each([
    ["en", "en"],
    ["EN", "en"],
    ["en-US", "en"],
    ["de-DE", "de"],
    ["es-ES", "es"],
    ["bo", "bo"],
    ["bo-IN", "bo"],
    ["zh-TW", "zh-TW"],
    ["zh-HK", "zh-TW"],
    ["zh-Hant-TW", "zh-TW"],
    ["zh-CN", "zh-CN"],
    ["zh-Hans", "zh-CN"],
    ["zh", "zh-CN"],
    [" fr ", "fr"],
    ["nb-NO", "no"],
    ["nb", "no"],
    ["nb_NO", "no"],
    ["fil-PH", "tl"],
    ["fil", "tl"],
    ["iw-IL", "he"],
    ["in-ID", "id"],
  ])("canonicalizes %j to %s", (input, expected) => {
    expect(normalizeOfflineTarget(input)).toBe(expected)
  })

  test.each([undefined, null, "", "   ", "af", "af-ZA", "cy", "xx-YY"])("rejects %j safely", (input) => {
    expect(normalizeOfflineTarget(input)).toBeNull()
    expect(isSupportedOfflineTarget(input)).toBe(false)
  })

  test.each(["constructor", "__proto__", "toString", "valueOf", "hasOwnProperty"])(
    "rejects prototype key %j",
    (input) => {
      expect(normalizeOfflineTarget(input)).toBeNull()
      expect(offlineTargetModelName(input)).toBeNull()
    },
  )
})

describe("resolveOfflineTarget", () => {
  test("defaults to zh-TW and falls back to zh-TW for unavailable values", () => {
    expect(resolveOfflineTarget(undefined)).toBe("zh-TW")
    expect(resolveOfflineTarget("")).toBe("zh-TW")
    expect(resolveOfflineTarget("af")).toBe("zh-TW")
    expect(resolveOfflineTarget("xx")).toBe("zh-TW")
  })

  test("preserves supported selections, bo included", () => {
    expect(resolveOfflineTarget("fr")).toBe("fr")
    expect(resolveOfflineTarget("bo")).toBe("bo")
    expect(resolveOfflineTarget("bo-IN")).toBe("bo")
    expect(resolveOfflineTarget("en-US")).toBe("en")
    expect(resolveOfflineTarget("zh-CN")).toBe("zh-CN")
  })
})

describe("offlineSourceLanguage", () => {
  test("is Mandarin (Taiwan) only for the en target, English for everything else", () => {
    expect(offlineSourceLanguage("en")).toBe("zh-TW")
    expect(offlineSourceLanguage("en-US")).toBe("zh-TW")
    for (const target of ["zh-TW", "zh-CN", "de", "fr", "bo", "ja"]) {
      expect(offlineSourceLanguage(target)).toBe("en")
    }
    expect(offlineSourceLanguage(undefined)).toBe("en")
    expect(offlineSourceLanguage("af")).toBe("en")
  })
})
