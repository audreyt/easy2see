import {describe, expect, test} from "bun:test"
import {ScriptEngine} from "../background/core/ScriptEngine"
import {parsePresentation, presentationCue} from "./presentation"
import type {PlaybackState} from "./types"

const image = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aX1sAAAAASUVORK5CYII="
const pack = {
  format: "easy2see-presentation-v1",
  title: "<script>data only</script>",
  slides: [{image, label: "First"}, {image, label: "Second"}],
  cues: [
    {zh: "", en: "Silent slide", slide: 1},
    {zh: "我們，AI！今天", en: "First caption", slide: 0},
    {zh: "   ", en: "Silent pause", slide: 1},
    {zh: "下一句 hello-world", en: "<b>Literal English</b>", slide: 1},
  ],
}

function imported() {
  const result = parsePresentation(JSON.stringify(pack))
  if (!result.ok) throw new Error(result.error)
  return result.presentation
}

describe("offline presentation import", () => {
  test("joins nonempty zh verbatim and uses ScriptEngine source token boundaries", () => {
    const presentation = imported()
    const engine = new ScriptEngine({numberOfLines: 4})
    engine.setScript(presentation.script)
    expect(presentation.script).toBe("我們，AI！今天\n下一句 hello-world")
    expect(presentation.totalWords).toBe(engine.totalWords)
    expect(presentation.ranges.map(({start, end}) => [start, end])).toEqual([[0, 5], [5, 9]])
  })

  test.each([
    ["external image", {...pack, slides: [{image: "https://example.com/image.png", label: "Unsafe"}]}],
    ["SVG", {...pack, slides: [{image: "data:image/svg+xml;base64,PHN2Zy8+", label: "Unsafe"}]}],
    ["disguised SVG", {...pack, slides: [{image: "data:image/png;base64,PHN2Zy8+", label: "Unsafe"}]}],
    ["bad base64", {...pack, slides: [{image: "data:image/png;base64,AA===", label: "Invalid"}]}],
    ["extra executable field", {...pack, script: "alert(1)"}],
    ["extra cue field", {...pack, cues: [{zh: "好", en: "Yes", slide: 0, html: "<iframe>"}]}],
    ["negative slide", {...pack, cues: [{zh: "好", en: "Yes", slide: -1}]}],
    ["fractional slide", {...pack, cues: [{zh: "好", en: "Yes", slide: 0.5}]}],
    ["missing slide", {...pack, cues: [{zh: "好", en: "Yes", slide: 2}]}],
    ["non-string zh", {...pack, cues: [{zh: 3, en: "Yes", slide: 0}]}],
    ["empty slides", {...pack, slides: []}],
    ["wrong format", {...pack, format: "other"}],
  ])("rejects %s without producing a script", (_label, input) => {
    expect(parsePresentation(JSON.stringify(input)).ok).toBe(false)
  })

  test("rejects malformed JSON", () => {
    expect(parsePresentation("{")).toEqual({ok: false, error: "Choose a valid presentation JSON file."})
  })
})

describe("audience cursor", () => {
  test.each([
    [0, null], [1, "First caption"], [5, "First caption"], [6, "<b>Literal English</b>"],
    [9, "<b>Literal English</b>"], [10, null], [-1, null], [1.5, null],
  ])("next expected token %s selects the last spoken cue", (wordIndex, en) => {
    const presentation = imported()
    const cue = presentationCue(presentation, presentation.script, {wordIndex, totalWords: 9, state: "playing"})
    expect(cue?.en ?? null).toBe(en)
    if (wordIndex === 6) expect(cue?.slide).toBe(1)
  })

  test.each(["idle"] satisfies PlaybackState[])("blanks the audience when %s", (state) => {
    const presentation = imported()
    expect(presentationCue(presentation, presentation.script, {wordIndex: 9, totalWords: 9, state})).toBeNull()
  })

  test("holds the final English on a matched finish until the operator clears", () => {
    const presentation = imported()
    expect(presentationCue(presentation, presentation.script, {wordIndex: 9, totalWords: 9, state: "finished"})?.en)
      .toBe("<b>Literal English</b>")
  })

  test("holds the current cue when paused", () => {
    const presentation = imported()
    expect(presentationCue(presentation, presentation.script, {wordIndex: 6, totalWords: 9, state: "paused"})?.slide).toBe(1)
  })

  test("blanks while loading or when script or token count no longer matches", () => {
    const presentation = imported()
    expect(presentationCue(presentation, presentation.script, null)).toBeNull()
    expect(presentationCue(presentation, "old script", {wordIndex: 6, totalWords: 9, state: "playing"})).toBeNull()
    expect(presentationCue(presentation, presentation.script, {wordIndex: 6, totalWords: 10, state: "playing"})).toBeNull()
  })

  test("silent and punctuation-only cues cannot advance by voice", () => {
    const result = parsePresentation(JSON.stringify({...pack, cues: [{zh: "…", en: "Silent", slide: 0}]}))
    if (!result.ok) throw new Error(result.error)
    expect(result.presentation.totalWords).toBe(0)
    expect(presentationCue(result.presentation, "…", {wordIndex: 0, totalWords: 0, state: "playing"})).toBeNull()
  })
})

