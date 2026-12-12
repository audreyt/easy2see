import {describe, expect, test} from "bun:test"
import {readFileSync} from "node:fs"

import {toTranscriptionLanguage} from "../../../../../../cloud-v2/packages/protocol/src/languages"
import {translationRoutePatterns} from "../TranscriptionRouting"
import {translationDelivery, type TranslationListener} from "../TranslationSubscriptions"

const offlineTargets = JSON.parse(
  readFileSync(new URL("../../../../../../miniapps/translation/src/shared/offlineTargets.json", import.meta.url), "utf8"),
) as Record<string, string>

const PICKER_CODES = [...Object.keys(offlineTargets), "zh-TW"]

const EXPECTED_CANONICAL: Record<string, string> = {
  fr: "fr-FR",
  es: "es-ES",
  en: "en-US",
  bo: "bo-IN",
  no: "nb-NO",
  tl: "fil-PH",
  "zh-TW": "zh-TW",
  "zh-CN": "zh-CN",
}

function deliveryFor(code: string, emittedTarget: string) {
  const canonical = toTranscriptionLanguage(code)
  expect(canonical, `toTranscriptionLanguage(${code})`).not.toBeNull()
  const sourceLanguage = code === "en" ? "zh-TW" : "en-US"
  const listener: TranslationListener = {
    id: `offline:${code}`,
    stream: `translation:*:${canonical}`,
    processing: "localOnly",
    engine: "local",
  }
  const stream = `translation:${sourceLanguage}:${emittedTarget}`
  const delivered = translationDelivery(
    listener,
    {stream, native: true, provider: "android-local"},
    {ready: true, engine: "local"},
  )
  return {canonical: canonical as string, listener, stream, delivered}
}

describe("offline multilingual delivery (44 picker targets)", () => {
  test("covers every offline picker target plus zh-TW: 44 targets", () => {
    expect(Object.keys(offlineTargets)).toHaveLength(43)
    expect(PICKER_CODES).toHaveLength(44)
    expect(new Set(PICKER_CODES).size).toBe(44)
    expect(PICKER_CODES).toContain("zh-TW")
    expect(PICKER_CODES).toContain("zh-CN")
  })

  test("canonicalizes the explicitly named targets verbatim", () => {
    for (const [code, canonical] of Object.entries(EXPECTED_CANONICAL)) {
      expect(toTranscriptionLanguage(code)).toBe(canonical)
    }
    for (const code of PICKER_CODES) {
      expect(toTranscriptionLanguage(code), code).not.toBeNull()
    }
  })

  test("44/44 deliver when native emits the verbatim canonical subscribed target tag", () => {
    const deliveredCodes: string[] = []
    for (const code of PICKER_CODES) {
      const canonical = toTranscriptionLanguage(code) as string
      if (code in EXPECTED_CANONICAL) {
        expect(canonical).toBe(EXPECTED_CANONICAL[code])
      }
      const {listener, stream, delivered} = deliveryFor(code, canonical)
      expect(translationRoutePatterns(stream)).toContain(listener.stream)
      expect(delivered, `${code} -> ${canonical}`).toBe(true)
      if (delivered) deliveredCodes.push(code)
    }
    expect(deliveredCodes).toHaveLength(44)
    expect(deliveredCodes).toEqual(PICKER_CODES)
  })

  test("bare shortened picker codes fail delivery for 42 of 44 targets (only zh-TW and zh-CN survive)", () => {
    const failures: string[] = []
    const survivors: string[] = []
    for (const code of PICKER_CODES) {
      const {canonical, listener, stream, delivered} = deliveryFor(code, code)
      if (code === "fr") expect(canonical).toBe("fr-FR")
      if (code === "es") expect(canonical).toBe("es-ES")
      if (code === "en") expect(canonical).toBe("en-US")
      if (code === "bo") expect(canonical).toBe("bo-IN")
      if (code === "no") expect(canonical).toBe("nb-NO")
      if (code === "tl") expect(canonical).toBe("fil-PH")
      if (code === "zh-TW") expect(canonical).toBe("zh-TW")
      if (code === "zh-CN") expect(canonical).toBe("zh-CN")
      if (delivered) {
        survivors.push(code)
      } else {
        failures.push(code)
        expect(translationRoutePatterns(stream)).not.toContain(listener.stream)
      }
    }
    expect(survivors).toEqual(["zh-CN", "zh-TW"])
    expect(failures).toHaveLength(42)
    expect(failures).not.toContain("zh-CN")
    expect(failures).not.toContain("zh-TW")
    for (const code of ["fr", "es", "en", "bo", "no", "tl"]) {
      expect(failures).toContain(code)
    }
  })
})
