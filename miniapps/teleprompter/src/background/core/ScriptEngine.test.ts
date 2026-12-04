import {describe, expect, test} from "bun:test"

import {normalizeWord, normalizeWords, ScriptEngine} from "./ScriptEngine"

describe("normalizeWords tokenization", () => {
  test("Latin text tokenizes exactly as before — whitespace words only", () => {
    expect(normalizeWords("Welcome to your teleprompter.")).toEqual(["welcome", "to", "your", "teleprompter"])
    expect(normalizeWords("  Hello,   WORLD!  ")).toEqual(["hello", "world"])
    expect(normalizeWords("don't stop")).toEqual(["dont", "stop"])
  })

  test("CJK text tokenizes per character", () => {
    expect(normalizeWords("我們今天")).toEqual(["我", "们", "今", "天"])
    expect(normalizeWords("你好 world")).toEqual(["你", "好", "world"])
  })

  test("Korean stays word-tokenized (non-CJK unaffected)", () => {
    expect(normalizeWords("안녕하세요 세계")).toEqual(["안녕하세요", "세계"])
  })
})

describe("Hant→Hans fold (comparison path only)", () => {
  test("Traditional folds to Simplified in normalized tokens", () => {
    expect(normalizeWord("繁體")).toBe("繁体")
    expect(normalizeWords("我們今天要討論三個主題")).toEqual([
      "我",
      "们",
      "今",
      "天",
      "要",
      "讨",
      "论",
      "三",
      "个",
      "主",
      "题",
    ])
  })

  test("Simplified and already-folded text pass through unchanged", () => {
    expect(normalizeWords("我们今天")).toEqual(["我", "们", "今", "天"])
    expect(normalizeWord("hello")).toBe("hello")
  })
})

describe("voice anchoring across scripts", () => {
  test("Simplified speech advances the cursor on a Traditional script", () => {
    const engine = new ScriptEngine({numberOfLines: 4})
    engine.setScript("我們今天要討論三個主題")
    expect(engine.totalWords).toBe(11)
    const next = engine.matchSpoken(normalizeWords("我们今天要讨论三个主题"), 0)
    expect(next).toBe(11)
    // Display text keeps the user's original Traditional text.
    expect(engine.textFrom(0)).toContain("討論")
    expect(engine.textFrom(0)).not.toContain("讨论")
  })

  test("partial Simplified speech advances partway, not to the end", () => {
    const engine = new ScriptEngine({numberOfLines: 4})
    engine.setScript("我們今天要討論三個主題")
    const next = engine.matchSpoken(normalizeWords("我们今天要"), 0)
    expect(next).toBe(5)
  })

  test("speech behind the cursor never recovers backwards", () => {
    const engine = new ScriptEngine({numberOfLines: 4})
    engine.setScript("one two three four five six seven eight nine ten")
    expect(engine.matchSpoken(["three", "four"], 8)).toBe(8)
  })

  test("a lone word never advances even at the cursor", () => {
    const engine = new ScriptEngine({numberOfLines: 4})
    engine.setScript("one two three four five six seven eight nine ten")
    expect(engine.matchSpoken(["three"], 2)).toBe(2)
  })

  for (const scriptVariant of ["臺灣", "台灣", "台湾"]) {
    for (const spokenVariant of ["臺灣", "台灣", "台湾"]) {
      test(`${spokenVariant} speech matches ${scriptVariant} script without altering display`, () => {
        const engine = new ScriptEngine({numberOfLines: 4})
        const script = `我住在${scriptVariant}，歡迎大家。`
        engine.setScript(script)
        expect(engine.matchSpoken(normalizeWords(`我住在${spokenVariant}`), 0)).toBe(5)
        expect(engine.textFrom(0)).toBe(script)
      })
    }
  }
})

describe("pacing weights", () => {
  test("Latin scripts keep word-per-token pacing — identical to before", () => {
    const engine = new ScriptEngine({numberOfLines: 4})
    engine.setScript("one two three four five six")
    expect(engine.totalWeight).toBe(6)
    expect(engine.wordForWeight(3)).toBe(3)
    expect(engine.weightBefore(4)).toBe(4)
    expect(engine.wordForPercent(50)).toBe(3)
    expect(engine.progressForWord(3)).toBe(50)
  })

  test("CJK characters pace at half a word each", () => {
    const engine = new ScriptEngine({numberOfLines: 4})
    engine.setScript("我們今天要討論三個主題") // 11 chars → 5.5 weight
    expect(engine.totalWeight).toBe(5.5)
    // At 130 wpm the same dial now yields ~260 chars/min, not ~130.
    expect(engine.wordForWeight(2.5)).toBe(5)
  })
})

import {processText} from "../../../../../mobile/modules/engine/src/utils/display/scene/text"
import {G2_PROFILE} from "../../../../../mobile/modules/engine/src/utils/display/profiles/g2"

describe("Japanese voice matching", () => {
  test("recovers delayed Japanese suffixes with strong bounded evidence", () => {
    const script =
      "今日は東京を歩いています。明日は大阪に行きます。新しい景色を見るのが楽しみです。日本の文化について話します。最後に皆さんへ感謝を伝えます。"
    const engine = new ScriptEngine({numberOfLines: 2})
    engine.setScript(script)
    expect(normalizeWords(script).length).toBeGreaterThan(60)
    expect(engine.matchSpoken(normalizeWords(script).slice(-6), 0)).toBe(1)
    expect(engine.matchSpoken(normalizeWords(script).slice(-3), 0)).toBe(0)
    // Prefer the closest equally strong phrase rather than a later repetition.
    engine.setScript(script + script)
    expect(engine.matchSpoken(normalizeWords(script).slice(-6), 0)).toBe((script.length - 1) / (2 * script.length))
    // Recovery remains bounded even when the script is one whitespace word.
    engine.setScript("あ".repeat(600) + "皆さんへ感謝を伝えます")
    expect(engine.matchSpoken(normalizeWords("皆さんへ感謝を伝えます").slice(-6), 0)).toBe(0)
  })

  test("preserves the English forward search limit", () => {
    const engine = new ScriptEngine({numberOfLines: 2})
    const words = Array.from({length: 80}, (_, i) => `word${i}`)
    engine.setScript(words.join(" "))
    expect(engine.matchSpoken(words.slice(-6), 0)).toBe(0)
  })

  test("normalizes Japanese independently of spaces and punctuation", () => {
    expect(normalizeWords("今日は、東京です。")).toEqual(normalizeWords("今日 は 東京 です"))
    expect(normalizeWords("AIで2026年のデモ")).toEqual(["ai", "で", "2026", "年", "の", "デ", "モ"])
    expect(normalizeWords("ガラス")).toEqual(normalizeWords("カ\u3099ラス"))
  })

  test("advances within an unspaced sentence without changing timed word counts", () => {
    const engine = new ScriptEngine({numberOfLines: 2})
    engine.setScript("今日は東京です。明日は大阪です。")
    engine.acceptLayout(0, {lines: [], lineStarts: [0, 3, 6, 9, 12], capacity: 2, truncated: true})
    expect(engine.totalWords).toBe(1)
    const first = engine.matchSpoken(normalizeWords("今日は"), 0)
    expect(first).toBeGreaterThan(0)
    expect(first).toBeLessThan(1)
    expect(engine.topLineForWord(first)).toBe(1)
    const second = engine.matchSpoken(normalizeWords("今日は、東京です"), first)
    expect(second).toBeGreaterThan(first)
    expect(engine.topLineForWord(second)).toBe(2)
    expect(engine.matchSpoken(normalizeWords("明日は大阪です。"), second)).toBe(1)
    expect(engine.topLineForWord(1)).toBe(3)
    expect(engine.matchSpoken(normalizeWords("unrelated speech"), first)).toBe(first)
    expect(engine.matchSpoken(normalizeWords("今日は"), second)).toBe(second)
  })

  test("keeps source offsets for astral characters and decomposed kana", () => {
    const engine = new ScriptEngine({numberOfLines: 1})
    const text = "\u{20000}カ\u3099ラスを見る"
    engine.setScript(text)
    engine.acceptLayout(0, {lines: [], lineStarts: [0, 4, 6, 8], capacity: 1, truncated: true})
    const cursor = engine.matchSpoken(normalizeWords("\u{20000}ガ"), 0)
    expect(engine.lineForWord(cursor)).toBe(1)
    expect(engine.firstWordOfLine(1)).toBe(cursor)
    expect(engine.textFrom(engine.sourceStartForLine(1))).toBe("ラスを見る")
  })

  test("retains English punctuation, timing, and matching behavior", () => {
    expect(normalizeWords("Don't stop, well-known WORDS!")).toEqual(["dont", "stop", "wellknown", "words"])
    const engine = new ScriptEngine({numberOfLines: 2})
    engine.setScript("one two three four five six")
    expect(engine.totalWords).toBe(6)
    expect(engine.matchSpoken(normalizeWords("one two"), 0)).toBe(2)
    expect(engine.matchSpoken(normalizeWords("three four"), 2)).toBe(4)
    expect(engine.matchSpoken([], 4)).toBe(4)
    expect(engine.wordForPercent(25)).toBe(2)
  })

  test("seeks within Japanese sentences instead of rounding to the start or end", () => {
    const engine = new ScriptEngine({numberOfLines: 2})
    engine.setScript("今日は東京です。明日は大阪です。")
    for (const percent of [0, 25, 50, 75, 100]) {
      expect(engine.progressForWord(engine.wordForPercent(percent))).toBe(percent)
    }
    expect(engine.wordForPercent(-10)).toBe(0)
    expect(engine.wordForPercent(110)).toBe(1)
  })

  test("advances using real G2 host line boundaries", () => {
    const script = "今日は東京を歩いています。明日は大阪に行きます。新しい景色を見るのが楽しみです。"
    const engine = new ScriptEngine({numberOfLines: 2})
    engine.setScript(script)
    const {layout} = processText(script, {x: 0, y: 0, w: 80, h: 100}, {maxLines: 2, breakMode: "word"}, G2_PROFILE)
    engine.acceptLayout(0, layout)
    expect(layout.lineStarts.length).toBeGreaterThan(2)
    const nextLine = layout.lineStarts[1]
    const cursor = engine.matchSpoken(normalizeWords(script.slice(0, nextLine)), 0)
    expect(engine.topLineForWord(cursor)).toBe(1)
    expect(engine.textFrom(engine.sourceStartForLine(1))).toBe(script.slice(nextLine))
    expect(engine.firstWordOfLine(1)).toBe(cursor)
  })

  test("clears Japanese anchors when the script is replaced or empty", () => {
    const engine = new ScriptEngine({numberOfLines: 2})
    engine.setScript("今日は東京です")
    engine.setScript("one two")
    expect(engine.matchSpoken(normalizeWords("今日は東京"), 0)).toBe(0)
    expect(engine.matchSpoken(normalizeWords("one two"), 0)).toBe(2)
    engine.setScript("。、 !")
    expect(engine.totalWords).toBe(0)
    expect(engine.matchSpoken(normalizeWords("今日は"), 0)).toBe(0)
    expect(engine.lineForWord(0)).toBe(0)
  })
})

