import {describe, expect, test} from "bun:test"

import {availabilityNotice} from "./availability"

describe("availabilityNotice", () => {
  test("no reason means no banner", () => {
    expect(availabilityNotice(null)).toBeNull()
    expect(availabilityNotice("")).toBeNull()
  })

  test.each(["gemini-no-key", "cloud-speech-disabled"])("%s asks for the Gemini key in Settings", (reason) => {
    expect(availabilityNotice(reason)).toEqual({
      message: "Translation needs your Gemini API key. Add it in Settings.",
      openSettings: true,
    })
  })

  test("Android's unsupported on-device language points to Gemini Live", () => {
    expect(availabilityNotice("android-local-translation-unavailable")?.message).toContain("English and Mandarin (Taiwan)")
  })

  test("missing on-device speech model surfaces download notice", () => {
    expect(availabilityNotice("local-stt-model-missing")).toEqual({
      message: "Downloading on-device speech model. You can also add a Gemini API key in Settings.",
      openSettings: true,
    })
  })

  test("missing translation model in cloud mode points at Settings", () => {
    expect(availabilityNotice("local-translation-model-missing")).toEqual({
      message:
        "On-device translation model is missing for this language. Download the model or choose a cloud engine in Settings.",
      openSettings: true,
    })
  })

  test("offline-only missing models stay local with no cloud or key advice", () => {
    expect(availabilityNotice("local-translation-model-missing", true)).toEqual({
      message:
        "On-device translation model missing. The model for this language is not on this device yet — translation stays offline.",
      openSettings: false,
    })
    expect(availabilityNotice("local-stt-model-missing", true)).toEqual({
      message:
        "On-device speech model missing. The offline speech model is not on this device yet — translation stays offline.",
      openSettings: false,
    })
    for (const reason of ["local-translation-model-missing", "local-stt-model-missing"]) {
      const notice = availabilityNotice(reason, true)
      expect(notice?.message).not.toContain("Gemini")
      expect(notice?.message).not.toContain("cloud")
      expect(notice?.message).not.toContain("Settings")
      expect(notice?.message).not.toContain("API key")
    }
  })

  test("offline-only other reasons keep the reopen guidance", () => {
    expect(availabilityNotice("android-local-translation-unavailable", true)).toEqual({
      message: "On-device translation is unavailable. Reopen Translation to try again.",
      openSettings: false,
    })
    expect(availabilityNotice("gemini-no-key", true)?.message).not.toContain("Gemini")
  })

  test("unknown reasons still say something", () => {
    expect(availabilityNotice("native-upgrade-required")).toEqual({
      message: "Translation is unavailable (native-upgrade-required).",
      openSettings: false,
    })
  })
})
