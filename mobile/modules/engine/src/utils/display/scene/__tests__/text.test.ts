import {describe, expect, test} from "bun:test"
import {TextMeasurer} from "../../measurer/TextMeasurer"
import {TextWrapper} from "../../wrapper/TextWrapper"
import {normalizeNimoDisplayText} from "../../normalization"
import {processText, sourceLines} from "../text"
import {processScene} from "../process"
import {degradeTextScene} from "../degrade"
import {NIMO_PROFILE} from "../../profiles/nimo"
import {G2_PROFILE} from "../../profiles/g2"
import {G1_PROFILE} from "../../profiles/g1"
import {Z100_PROFILE} from "../../profiles/z100"
import type {SceneDisplayCapabilities} from "../types"

const caps: SceneDisplayCapabilities = {
  width: 500,
  height: 220,
  canPosition: true,
  maxTextElements: 6,
  maxImageElements: 4,
  shapes: ["rect"],
  intensityLevels: 4,
  partialUpdate: false,
}
const box = {x: 0, y: 0, w: 500, h: 220}

describe("render text selection", () => {
  test("NIMO Latin fallback preserves other scripts, their marks and original syllable widths", () => {
    const otherScripts = "ありがとう が パ カ\u3099 한국어 한\u302E Α\u0301 مُرَحَّبًا शि ❤️"
    expect(normalizeNimoDisplayText(`${otherScripts} café—Æ\u0301`)).toBe(`${otherScripts} cafe-AE`)
    for (const text of ["한".repeat(31), "が".repeat(31)]) {
      const result = processText(text, {...box, h: 20}, {maxLines: 1}, NIMO_PROFILE)
      expect(result.text).toBe(text)
      expect(result.degraded).toBe(false)
      expect(result.layout.lines).toEqual([{text, start: 0, end: 31}])
    }
  })
  test("normalizes NIMO text before legacy and scene wrapping can truncate it", () => {
    const text = "—".repeat(32)
    const wrapper = new TextWrapper(new TextMeasurer(NIMO_PROFILE))
    const wrapped = wrapper.wrap(text, {maxWidthPx: 500, maxLines: 1})
    expect(wrapped.lines).toEqual(["-".repeat(32)])
    expect(wrapped.truncated).toBe(false)
    expect(wrapped.maxLineWidthPx).toBe(256)
    expect(wrapped.originalText).toBe(text)
    for (const style of [undefined, {maxLines: 1}]) {
      const scene = processScene(
        [{type: "text", id: "text", box: {...box, h: 20}, text, style}],
        caps,
        NIMO_PROFILE,
        true,
      )
      expect(scene.elements[0].text).toBe("-".repeat(32))
      expect(scene.degraded).toBe(false)
      expect(scene.textLayout?.text.lines).toEqual([{text: "-".repeat(32), start: 0, end: 32}])
    }
  })
  test("Latin expansions and removed accents retain original scene source offsets", () => {
    const text = "Æé—\nCafe\u0301"
    expect(sourceLines(text, 500, {}, NIMO_PROFILE)).toEqual([
      {text: "AEe-", start: 0, end: 3},
      {text: "Cafe", start: 4, end: 9},
    ])
    const tail = processText(text, box, {maxLines: 1, textWindow: "end"}, NIMO_PROFILE)
    expect(tail.layout.lines).toEqual([{text: "Cafe", start: 4, end: 9}])
    expect(processText("é—Æ", box, {maxLines: 1}, G2_PROFILE).text).toBe("é—Æ")
  })
  test("feedback does not change legacy positioned text or box-height behavior", () => {
    const elements = [{type: "text" as const, id: "text", box: {...box, h: 10}, text: "one\ntwo"}]
    const without = processScene(elements, caps, G2_PROFILE)
    const withFeedback = processScene(elements, caps, G2_PROFILE, true)
    expect(withFeedback.elements).toEqual(without.elements)
    expect(withFeedback.textLayout?.text.lines.map((line) => line.text)).toEqual(["one"])
  })
  test("keeps either end after wrapping, without truncating the newest transcript at the byte limit", () => {
    const text = "old\n".repeat(3000) + "latest\nwords"
    expect(processText(text, box, {maxLines: 2, textWindow: "end"}, NIMO_PROFILE).text).toBe("latest\nwords")
    expect(processText(text, box, {maxLines: 2}, NIMO_PROFILE).text).toBe("old\nold")
  })
  test("a G2 line leaves room for the padding its driver puts around a text container", () => {
    const widest = (profile: typeof G2_PROFILE) => {
      const measurer = new TextMeasurer(profile)
      const {text} = processText("字".repeat(60), {x: 0, y: 0, w: 490, h: 288}, {breakMode: "character"}, profile)
      return Math.max(...text.split("\n").map((line) => measurer.measureText(line)))
    }
    // 27 G1 characters fill 486 of the box's 490px; the padded G2 container holds 482, 24 of its 20px characters.
    expect(widest(G1_PROFILE)).toBe(486)
    expect(widest(G2_PROFILE)).toBe(480)
  })
  test("a G2 line of spaced Chinese holds no more characters than the firmware fits", () => {
    // The firmware fits 19 spaced characters in a 490px container; a 20th wraps onto a line of its own.
    const {text} = processText(
      Array(60).fill("字").join(" "),
      {x: 0, y: 0, w: 490, h: 288},
      {breakMode: "word"},
      G2_PROFILE,
    )
    const perLine = text.split("\n").map((line) => line.split(" ").length)
    expect(Math.max(...perLine)).toBeLessThanOrEqual(19)
    expect(new TextMeasurer(G2_PROFILE).measureText("字。，、")).toBe(80)
    expect(new TextMeasurer(G1_PROFILE).measureText("字")).toBe(18)
  })
  test("G2 kana and Hangul are measured at the widths the firmware draws them", () => {
    // evenhub-simulator 0.9.5: kana and ー advance 20px like Chinese; Hangul syllables and jamo 18px.
    const g2 = new TextMeasurer(G2_PROFILE)
    expect(g2.measureText("あんっアンッー")).toBe(140)
    expect(g2.measureText("가한국어를ㅋ")).toBe(108)
    // A padded 490px container holds 24 kana and 26 Hangul syllables per line.
    const lines = (text: string) => processText(text, {x: 0, y: 0, w: 490, h: 288}, {}, G2_PROFILE).text.split("\n")
    expect(lines("あ".repeat(30))[0]).toBe("あ".repeat(24))
    expect(lines("한".repeat(30))[0]).toBe("한".repeat(26))
    // G1 keeps its own calibration.
    expect(new TextMeasurer(G1_PROFILE).measureText("あ한")).toBe(42)
  })
  test("word wrapping never inserts a space the source did not have", () => {
    const box490 = {x: 0, y: 0, w: 490, h: 288}
    for (const breakMode of ["word", "strict-word"] as const) {
      // Unspaced Chinese fills the padded G2 line: 24 characters, not 19 spaced ones.
      const {text} = processText("字".repeat(60), box490, {breakMode}, G2_PROFILE)
      expect(text.split("\n")).toEqual(["字".repeat(24), "字".repeat(24), "字".repeat(12)])
      // Mixed scripts keep the source's own spacing, including real spaces.
      expect(processText("中文abc def 日本語です 한국어 문장", box490, {breakMode}, G2_PROFILE).text).toBe(
        "中文abc def 日本語です 한국어 문장",
      )
      const wrapper = new TextWrapper(new TextMeasurer(G1_PROFILE))
      expect(wrapper.wrap("你好，世界。Hello world", {maxWidthPx: 576, breakMode}).lines).toEqual([
        "你好，世界。Hello world",
      ])
    }
  })
  test("kinsoku keeps closing punctuation off line starts and opening brackets off line ends", () => {
    const box490 = {x: 0, y: 0, w: 490, h: 288}
    const g2 = new TextMeasurer(G2_PROFILE)
    const maxInnerPx = 490 - 2 * G2_PROFILE.textPaddingPx!

    for (const breakMode of ["word", "strict-word", "character", "character-no-hyphen"] as const) {
      // Exact captions-zh-TW-top repro: 24 chars before "，" must pull "定" down so "，" never starts a line.
      const sentence = "我們今天要討論的是數位民主如何讓每個人都能參與公共政策的制定，而且不需要額外的成本。"
      const caption = processText(sentence.repeat(2), box490, {maxLines: 3, textWindow: "end", breakMode}, G2_PROFILE)
      const capLines = caption.text.split("\n")
      expect(capLines).toHaveLength(3)
      for (const line of capLines) {
        expect(line[0]).not.toBe("，")
        expect(g2.measureText(line)).toBeLessThanOrEqual(maxInnerPx)
      }
      expect(capLines[2]).toStartWith("定，")

      // Closing punctuation and brackets (。、」！？）ー) never start a line; consecutive marks stick together.
      for (const tail of ["。", "、", "」", "！", "？", "）", "ー", "。」", "？！"]) {
        const res = processText("字".repeat(24) + tail + "後", box490, {breakMode}, G2_PROFILE)
        const lines = res.text.split("\n")
        expect(lines).toEqual(["字".repeat(23), `字${tail}後`])
        for (const line of lines) expect(g2.measureText(line)).toBeLessThanOrEqual(maxInnerPx)
      }
      // Second closing mark past the edge pulls both marks and their preceding char together.
      expect(processText("字".repeat(22) + "界。」後", box490, {breakMode}, G2_PROFILE).text.split("\n")).toEqual([
        "字".repeat(22),
        "界。」後",
      ])

      // Opening brackets never end a line; short 「定」 keeps both brackets attached.
      for (const open of ["「", "『", "（", "【"]) {
        const res = processText("字".repeat(23) + open + "數位", box490, {breakMode}, G2_PROFILE)
        expect(res.text.split("\n")).toEqual(["字".repeat(23), `${open}數位`])
      }
      expect(processText("字".repeat(22) + "「定」後", box490, {breakMode}, G2_PROFILE).text.split("\n")).toEqual([
        "字".repeat(22),
        "「定」後",
      ])

      // Legal break between closing punctuation and opening bracket: "，" ends line 1, "「" starts line 2.
      expect(processText("字".repeat(23) + "，「而且", box490, {breakMode}, G2_PROFILE).text.split("\n")).toEqual([
        "字".repeat(23) + "，",
        "「而且",
      ])

      // Source offsets remain exact across kinsoku breaks.
      const full = "字".repeat(23) + "定，而且「測試」"
      const sl = sourceLines(full, 490, {breakMode}, G2_PROFILE)
      expect(sl.map((l) => full.slice(l.start, l.end))).toEqual(sl.map((l) => l.text))
      expect(sl.map((l) => l.text).join("")).toBe(full)
    }

    // Mixed Latin + CJK punctuation/brackets and hyphen backoff past an opening bracket stay clean.
    const wrapper = new TextWrapper(g2)
    expect(processText("字".repeat(22) + "界。Hello", box490, {breakMode: "word"}, G2_PROFILE).text.split("\n")).toEqual([
      "字".repeat(22) + "界。",
      "Hello",
    ])
    expect(processText("字".repeat(22) + "「Wa", box490, {breakMode: "character"}, G2_PROFILE).text.split("\n")).toEqual([
      "字".repeat(22),
      "「Wa",
    ])
    // English contractions, curly quotes with ASCII punctuation, and degenerate punctuation runs stay safe.
    expect(wrapper.wrap("don’t break “hello”, world", {maxWidthPx: 140, breakMode: "word"}).lines).toEqual([
      "don’t break",
      "“hello”, world",
    ])
    for (const run of ["。".repeat(30), "「".repeat(30)]) {
      for (const breakMode of ["word", "character", "character-no-hyphen"] as const) {
        const wrapped = wrapper.wrap(run, {maxWidthPx: maxInnerPx, breakMode})
        expect(wrapped.lines.join("")).toBe(run)
        for (const line of wrapped.lines) expect(g2.measureText(line)).toBeLessThanOrEqual(maxInnerPx)
      }
    }
    // Narrow box that only fits one CJK char never overflows or loops.
    expect(wrapper.wrap("你好，", {maxWidthPx: 20, breakMode: "character"}).lines).toEqual(["你", "好", "，"])
  })
  test("a positioned G2 text box without line options also wraps inside the container padding", () => {
    const measurer = new TextMeasurer(G2_PROFILE)
    const scene = processScene(
      [{type: "text", id: "t", box: {x: 0, y: 0, w: 490, h: 288}, text: "字".repeat(60), style: {breakMode: "word"}}],
      {...caps, width: 576, height: 288},
      G2_PROFILE,
      true,
    )
    const lines = scene.elements[0].text!.split("\n")
    expect(lines).toEqual(["字".repeat(24), "字".repeat(24), "字".repeat(12)])
    expect(Math.max(...lines.map((line) => measurer.measureText(line)))).toBe(480)
    // The layout feedback describes exactly the lines that are sent.
    expect(scene.textLayout?.t.lines.map((line) => line.text)).toEqual(lines)
  })
  test("the physical box remains the hard limit", () => {
    const result = processText("one\ntwo\nthree", {...box, h: 40}, {maxLines: 5, textWindow: "end"}, NIMO_PROFILE)
    expect(result.text).toBe("two\nthree")
    expect(result.layout.capacity).toBe(2)
    expect(processText("text", {...box, h: 10}, {maxLines: 3}, NIMO_PROFILE).text).toBe("")
  })
  test("bottom caption bands stay fixed as partial text grows, using each device's metrics", () => {
    for (const [profile, height, expected] of [
      [NIMO_PROFILE, 220, 160],
      [G2_PROFILE, 288, 168],
    ] as const) {
      const style = {maxLines: 3, verticalAlign: "bottom" as const}
      const first = processText("first", {...box, h: height}, style, profile)
      const full = processText("first\nsecond\nthird", {...box, h: height}, style, profile)
      expect(first.box).toEqual(full.box)
      expect(first.box.y).toBe(expected)
    }
  })
  test("ellipsis marks the omitted end and respects width and bytes", () => {
    const text = "one\ntwo\nthree"
    expect(processText(text, box, {maxLines: 1, overflow: "ellipsis"}, NIMO_PROFILE).text).toBe("one…")
    expect(processText(text, box, {maxLines: 1, textWindow: "end", overflow: "ellipsis"}, NIMO_PROFILE).text).toBe(
      "…three",
    )
    const tiny = processText(text, {...box, w: 4}, {maxLines: 1, overflow: "ellipsis"}, NIMO_PROFILE)
    expect(tiny.text).toBe("")
  })
  test("invalid line limits are reported, not propagated to native", () => {
    const result = processScene(
      [{type: "text", id: "bad", box, text: "hello", style: {maxLines: NaN}}],
      caps,
      NIMO_PROFILE,
      true,
    )
    expect(result.dropped).toEqual(["bad"])
  })
  test("source offsets survive repeated words, blank lines, tabs, CJK and emoji", () => {
    const text = "  same same\n\n中文\t🙂 repeated repeated  "
    for (const breakMode of ["word", "character", "character-no-hyphen"] as const) {
      const lines = sourceLines(text, 64, {breakMode}, NIMO_PROFILE)
      let end = 0
      for (const line of lines) {
        expect(line.start).toBeGreaterThanOrEqual(end)
        expect(line.end).toBeGreaterThanOrEqual(line.start)
        expect(line.text.replace(/[-\s]/g, "")).toBe(text.slice(line.start, line.end).replace(/\s/g, ""))
        end = line.end
      }
      expect(end).toBe(text.trimEnd().length)
    }
  })
  test("inserted hyphens do not steal a literal hyphen from the next line", () => {
    const text = "abcde-fghijklmnop"
    const lines = sourceLines(text, 48, {breakMode: "word"}, NIMO_PROFILE)
    expect(lines[0]).toEqual({text: "abcde-", start: 0, end: 5})
    expect(lines[1].start).toBe(5)
    expect(text.slice(lines[1].start)).toStartWith("-")
  })
  test("render feedback is opt-in and keyed by the element id", () => {
    const input = [
      {
        type: "text" as const,
        id: "caption",
        box,
        text: "one\ntwo\nthree",
        style: {maxLines: 2, textWindow: "end" as const},
      },
    ]
    const plain = processScene(input, caps, NIMO_PROFILE)
    const feedback = processScene(input, caps, NIMO_PROFILE, true)
    expect(plain.textLayout).toBeUndefined()
    expect(plain.elements).toEqual(feedback.elements)
    expect(feedback.textLayout?.caption.lines).toEqual([
      {text: "two", start: 4, end: 7},
      {text: "three", start: 8, end: 13},
    ])
  })
  for (const profile of [G1_PROFILE, Z100_PROFILE])
    test(`${profile.id} honors tail selection and reserves a footer without rewrapping`, () => {
      const result = degradeTextScene(
        [
          {
            type: "text",
            id: "body",
            box,
            text: "one\ntwo\nthree\nfour\nfive\nsix\nseven\neight",
            style: {maxLines: 8, textWindow: "end"},
          },
          {type: "text", id: "footer", box: {...box, y: 200, h: 20}, text: "0:12", style: {maxLines: 1}},
        ],
        {...caps, canPosition: false},
        profile,
        true,
      )
      expect(result.prewrapped).toBe(true)
      expect(String(result.layout?.text).split("\n").length).toBe(profile.maxLines)
      expect(String(result.layout?.text)).toEndWith("eight\n0:12")
      expect(result.textLayout?.footer.lines[0].text).toBe("0:12")
    })
})
