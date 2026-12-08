import {G1_PROFILE} from "./g1"
import type {DisplayProfile} from "./types"

/**
 * Even Realities G2 display profile. Reuse G1's baseline metrics with
 * G2-specific line limits and proportional Russian Cyrillic advances.
 */

/**
 * Russian Cyrillic advance widths in rendered pixels. Independently reproduced
 * with @evenrealities/evenhub-simulator 0.9.5: render each glyph 8 and 16 times,
 * subtract the alpha-bounds widths, then divide by 8 to cancel glyph bearings
 * and container padding. Simulator font rendering can differ from hardware.
 * Other Cyrillic characters retain the inherited 18px fallback.
 *
 * Values below are converted to raw glyph units for (g + 1) * 2. Half-unit
 * raw values preserve odd rendered advances exactly.
 */
const G2_CYRILLIC_RENDERED_PX: Record<string, number> = {
  а: 12,
  б: 12,
  в: 12,
  г: 9,
  д: 12,
  е: 11,
  ё: 11,
  ж: 13,
  з: 11,
  и: 12,
  й: 12,
  к: 10,
  л: 12,
  м: 14,
  н: 12,
  о: 11,
  п: 11,
  р: 12,
  с: 11,
  т: 11,
  у: 11,
  ф: 13,
  х: 11,
  ц: 12,
  ч: 12,
  ш: 14,
  щ: 15,
  ъ: 13,
  ы: 14,
  ь: 12,
  э: 11,
  ю: 14,
  я: 11,
  А: 13,
  Б: 13,
  В: 13,
  Г: 10,
  Д: 15,
  Е: 12,
  Ё: 12,
  Ж: 17,
  З: 12,
  И: 14,
  Й: 14,
  К: 13,
  Л: 14,
  М: 16,
  Н: 13,
  О: 14,
  П: 13,
  Р: 13,
  С: 13,
  Т: 12,
  У: 13,
  Ф: 16,
  Х: 13,
  Ц: 13,
  Ч: 12,
  Ш: 16,
  Щ: 17,
  Ъ: 15,
  Ы: 16,
  Ь: 13,
  Э: 13,
  Ю: 17,
  Я: 13,
}

/**
 * CJK punctuation (U+3000-303F) and fullwidth forms (U+FF01-FF5E). The simulator measures 。，、 at
 * 20px, the cell of a Chinese character; the rest of both blocks are assumed to share it. Without
 * these entries they fall to the 16px Latin fallback and a line runs over.
 */
const G2_FULL_WIDTH_PUNCTUATION = [
  ...Array.from({length: 0x40}, (_, i) => String.fromCodePoint(0x3000 + i)),
  ...Array.from({length: 0x5e}, (_, i) => String.fromCodePoint(0xff01 + i)),
]

export const G2_PROFILE: DisplayProfile = {
  ...G1_PROFILE,
  normalizeText: undefined, // G2 sends Unicode without the G1 Latin fallback.
  id: "even-realities-g2",
  name: "Even Realities G2",
  // G2 fits more vertical text than G1 — allow up to 8 lines before the
  // wrapper truncates (G1 stays at its inherited 5).
  maxLines: 8,
  // Hardware-calibrated 2026-07-03: a 28px container overflowed one line of
  // the firmware font (triggering the fw's overflow indicator tick); 40px is
  // clean. With this set, the scene pipeline height-clips text so a box is
  // never handed more lines than fit.
  lineHeightPx: 40,
  // Both drivers create every text container with 4px of padding
  // (G2.kt defaultTextPaddingLength, G2.swift defaultTextContainer).
  textPaddingPx: 4,
  fontMetrics: {
    ...G1_PROFILE.fontMetrics,
    // Measured with @evenrealities/evenhub-simulator 0.9.5 (one glyph 8 and 16 times, difference / 8):
    // Chinese characters and full-width punctuation advance 20px, not the G1's 18. With 18, a full line
    // of spaced characters held one more than the firmware fits, and that one wrapped onto its own line.
    // Kana (あんっアンッー) advance the same 20px; Hangul syllables and jamo (가한국어를ㅋ) advance
    // 18px. G1's 18px kana let a full line run over; its 24px Hangul wasted a quarter of each line.
    uniformScripts: {...G1_PROFILE.fontMetrics.uniformScripts, cjk: 20, hiragana: 20, katakana: 20, korean: 18},
    // Glyph map takes priority over uniformScripts in TextMeasurer, so the
    // Cyrillic table overrides the uniform width for G2 only —
    // G1 keeps its verified uniform 18px untouched.
    glyphWidths: new Map<string, number>([
      ...G1_PROFILE.fontMetrics.glyphWidths,
      ...Object.entries(G2_CYRILLIC_RENDERED_PX).map(
        ([char, renderedPx]) => [char, renderedPx / 2 - 1] as [string, number],
      ),
      // Raw 9 renders as (9 + 1) * 2 = 20px.
      ...G2_FULL_WIDTH_PUNCTUATION.map((char) => [char, 9] as [string, number]),
    ]),
  },
}

/**
 * Get the hyphen width for G2 in rendered pixels.
 * Same as G1: Hyphen glyph = 4px → rendered = (4+1)*2 = 10px
 */
export const G2_HYPHEN_WIDTH_PX = 10

/**
 * Get the space width for G2 in rendered pixels.
 * Same as G1: Space glyph = 2px → rendered = (2+1)*2 = 6px
 */
export const G2_SPACE_WIDTH_PX = 6
