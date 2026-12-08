import {describe, expect, test} from "bun:test"
import {
  translationRegistrations, translationEngineFor, translationNeedsCloud, translationDelivery,
  translationUsesNative, type TranslationListener,
} from "../TranslationSubscriptions"

const strict: TranslationListener = {id: "private", stream: "translation:*:zh-TW", processing: "localOnly", engine: "local"}
const cloud: TranslationListener = {...strict, id: "cloud", processing: "preferCloud"}
const preferred: TranslationListener = {...strict, id: "preferred", processing: "preferLocal"}
const event = {stream: "translation:en-US:zh-TW", native: true, provider: "apple-local"}

describe("translation privacy at the bridge", () => {
  test("legacy forceLocal remains strict while includeCloud adds an independent listener", () => {
    const listeners = translationRegistrations(undefined, [{stream: strict.stream, forceLocal: true, includeCloud: true}])
    expect(listeners.map(({processing, engine}) => ({processing, engine}))).toEqual([
      {processing: "localOnly", engine: "local"}, {processing: "preferCloud", engine: "local"},
    ])
  })
  for (const engine of ["auto", "tibetan_in"]) {
    test(`localOnly rejects native network engine ${engine} before activation`, () => {
      expect(() => translationRegistrations([{...strict, engine}], [strict.stream])).toThrow("localOnly")
      expect(() => translationRegistrations(undefined, [{stream: strict.stream, forceLocal: true, engine}])).toThrow("localOnly")
    })
  }
  test("strict, preferred and cloud listeners retain independent fallback and delivery", () => {
    for (const ready of [true, false]) {
      expect([strict, preferred, cloud].map((listener) => translationNeedsCloud(listener, ready, "local")))
        .toEqual([false, !ready, true])
      expect([strict, preferred, cloud].map((listener) => translationDelivery(listener, event, {ready, engine: "local"})))
        .toEqual([ready, ready, false])
    }
  })
  test("strict listeners reject both Gemini providers even on a native local event", () => {
    for (const provider of ["gemini-live", "gemini-tibetan-in", undefined]) {
      expect(translationDelivery(strict, {...event, provider}, {ready: true, engine: "local"})).toBe(false)
    }
    expect(translationDelivery(strict, {...event, provider: "android-local"}, {ready: true, engine: "local"})).toBe(true)
    expect(translationDelivery({...preferred, engine: "auto"}, {...event, provider: "android-local"}, {ready: true, engine: "auto"})).toBe(true)
    expect(translationDelivery(strict, {...event, native: false}, {ready: false, engine: "local"})).toBe(false)
  })
  test("strict local takes the single pipeline and incompatible network listeners cannot fallback", () => {
    for (const engine of ["auto", "tibetan_in"] as const) {
      const network = {...preferred, engine}
      const selected = translationEngineFor([network, strict])
      expect(selected).toBe("local")
      expect(translationUsesNative(network, selected)).toBe(false)
      expect(translationNeedsCloud(network, false, selected)).toBe(false)
      expect(translationUsesNative(strict, selected)).toBe(true)
      expect(translationEngineFor([network])).toBe(engine)
    }
  })
  test("preferLocal Apple translation may use cloud while another opt-in listener owns native Gemini", () => {
    expect(translationNeedsCloud(preferred, true, "auto")).toBe(true)
    expect(translationDelivery(preferred, event, {ready: true, engine: "auto"})).toBe(false)
  })
  test("listener identity is accepted only on subscribed streams", () => {
    expect(translationRegistrations([strict, {...cloud, stream: "translation:ja-JP:en-US"}], [strict.stream]))
      .toEqual([strict])
  })
})
