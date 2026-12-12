import {describe, expect, test} from "bun:test"

import {getSpokenOutputPresentation, parseGeminiSpokenOutputStatus} from "./spokenOutput"

describe("parseGeminiSpokenOutputStatus", () => {
  test("defaults to unsupported and off for missing or malformed details", () => {
    expect(parseGeminiSpokenOutputStatus(null)).toEqual({supported: false, enabled: false})
    expect(parseGeminiSpokenOutputStatus(undefined)).toEqual({supported: false, enabled: false})
    expect(parseGeminiSpokenOutputStatus("invalid")).toEqual({supported: false, enabled: false})
    expect(parseGeminiSpokenOutputStatus({})).toEqual({supported: false, enabled: false})
  })

  test("forces enabled to false whenever supported is not true", () => {
    expect(parseGeminiSpokenOutputStatus({supported: false, enabled: true})).toEqual({
      supported: false,
      enabled: false,
    })
  })

  test("preserves boolean enabled state when supported is true", () => {
    expect(parseGeminiSpokenOutputStatus({supported: true, enabled: false})).toEqual({
      supported: true,
      enabled: false,
    })
    expect(parseGeminiSpokenOutputStatus({supported: true, enabled: true})).toEqual({
      supported: true,
      enabled: true,
    })
  })
})

describe("getSpokenOutputPresentation", () => {
  test("stays hidden when unsupported or status is null", () => {
    expect(
      getSpokenOutputPresentation({
        status: null,
        translationEngine: "auto",
        geminiKeyConfigured: true,
      }),
    ).toEqual({
      visible: false,
      enabled: false,
      effectiveActive: false,
      noticeKind: "cloud-ready",
    })

    expect(
      getSpokenOutputPresentation({
        status: {supported: false, enabled: true},
        translationEngine: "auto",
        geminiKeyConfigured: true,
      }),
    ).toEqual({
      visible: false,
      enabled: false,
      effectiveActive: false,
      noticeKind: "cloud-ready",
    })
  })

  test("preserves On-Device mode as text-only even if spoken toggle is enabled", () => {
    expect(
      getSpokenOutputPresentation({
        status: {supported: true, enabled: true},
        translationEngine: "local",
        geminiKeyConfigured: true,
      }),
    ).toEqual({
      visible: true,
      enabled: true,
      effectiveActive: false,
      noticeKind: "on-device",
    })
  })

  test("reports missing-key notice when cloud engine is selected without a Gemini key", () => {
    expect(
      getSpokenOutputPresentation({
        status: {supported: true, enabled: true},
        translationEngine: "auto",
        geminiKeyConfigured: false,
      }),
    ).toEqual({
      visible: true,
      enabled: true,
      effectiveActive: false,
      noticeKind: "missing-key",
    })
  })

  test("becomes effectively active only when supported, enabled, cloud engine selected, and key configured", () => {
    expect(
      getSpokenOutputPresentation({
        status: {supported: true, enabled: false},
        translationEngine: "auto",
        geminiKeyConfigured: true,
      }),
    ).toEqual({
      visible: true,
      enabled: false,
      effectiveActive: false,
      noticeKind: "cloud-ready",
    })

    expect(
      getSpokenOutputPresentation({
        status: {supported: true, enabled: true},
        translationEngine: "auto",
        geminiKeyConfigured: true,
      }),
    ).toEqual({
      visible: true,
      enabled: true,
      effectiveActive: true,
      noticeKind: "cloud-ready",
    })
  })
})
