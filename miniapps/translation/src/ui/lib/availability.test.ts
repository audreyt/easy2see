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
    expect(availabilityNotice("android-local-translation-unavailable")?.message).toContain("English and Traditional Chinese")
  })

  test("missing on-device speech model surfaces download notice", () => {
    expect(availabilityNotice("local-stt-model-missing")).toEqual({
      message: "Downloading on-device speech model. You can also add a Gemini API key in Settings.",
      openSettings: true,
    })
  })

  test("unknown reasons still say something", () => {
    expect(availabilityNotice("native-upgrade-required")).toEqual({
      message: "Translation is unavailable (native-upgrade-required).",
      openSettings: false,
    })
  })
})
