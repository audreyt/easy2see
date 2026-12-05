import type {DisplayProfile} from "./types"

/**
 * MemoMind One HUD profile.
 *
 * The Studio canvas is 600×350 and the panel spec is 640×350. The refresh is
 * 30 Hz; the native driver coalesces writes. `maxLines` is a page budget.
 * `lineHeightPx` is omitted on purpose: the firmware font has not been
 * measured on retail hardware, and a guessed line height clips captions.
 * Glyph widths below are conservative estimates so wrapping stays inside the
 * canvas. They are not a claim of measured glyph coverage, including
 * Traditional Chinese on older firmware.
 */
export const MEMOMIND_ONE_PROFILE: DisplayProfile = {
  id: "memomind-one",
  name: "MemoMind One",
  displayWidthPx: 600,
  displayHeightPx: 350,
  maxLines: 10,
  maxPayloadBytes: 2048,
  bleChunkSize: 20,
  nativeDoubleTextWall: true,
  fontMetrics: {
    glyphWidths: new Map(
      Array.from({length: 95}, (_, index): [string, number] => [String.fromCharCode(0x20 + index), 10]),
    ),
    defaultGlyphWidth: 20,
    renderFormula: (glyphWidth: number) => glyphWidth,
    uniformScripts: {
      cjk: 20,
      hiragana: 20,
      katakana: 20,
      korean: 20,
      cyrillic: 16,
    },
    fallback: {
      latinMaxWidth: 10,
      unknownBehavior: "useLatinMax",
    },
  },
}
