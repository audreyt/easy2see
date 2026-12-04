import {describe, expect, test} from "bun:test"
import {externalDisplayCommand, externalDisplayFrame} from "./externalDisplay"
import {parsePresentation} from "./presentation"
import type {PlaybackState} from "./types"

const image = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aX1sAAAAASUVORK5CYII="
function program() {
  const result = parsePresentation(JSON.stringify({
    format: "easy2see-presentation-v1", title: "Example program",
    slides: [{image, label: "First"}, {image, label: "Second"}, {image, label: "Silent"}],
    cues: [
      {zh: "", en: "Silent", slide: 2},
      {zh: "一起", en: "Together", slide: 0},
      {zh: "前進", en: "Go forward", slide: 0},
      {zh: "再開始", en: "Begin again", slide: 1},
    ],
  }))
  if (!result.ok) throw new Error(result.error)
  return result.presentation
}

describe("native projector frames", () => {
  test("starts black with the native console's upcoming speech window", () => {
    const presentation = program()
    expect(externalDisplayFrame(presentation, null, "idle")).toEqual({
      slideIdx: 0, lockedClause: -1, zh: "", biasWindowPhrases: ["一起", "前進"],
      asrState: "paused", image: "", label: "", caption: "",
    })
  })

  test("holds a self-contained final frame with the spoken-cue index rather than the slide index", () => {
    const presentation = program()
    expect(externalDisplayFrame(presentation, presentation.cues[3], "finished")).toEqual({
      slideIdx: 1, lockedClause: 2, zh: "再開始", biasWindowPhrases: ["再開始"],
      asrState: "paused", image, label: "Second", caption: "Begin again",
    })
  })
})

describe("native console reverse commands", () => {
  test.each([
    ["playing", "pause"], ["paused", "play"], ["idle", "play"], ["finished", "play"],
  ] satisfies [PlaybackState, string][]) ("toggles %s into %s", (state, action) => {
    const presentation = program()
    const frame = externalDisplayFrame(presentation, presentation.cues[1], state)
    expect(externalDisplayCommand({action: "deckToggleListen", index: 0}, presentation, frame)).toEqual({action})
  })

  test.each([
    ["deckStep", 1, 1, 5], ["deckStep", -1, 3, 1],
    ["deckSetSlide", 1, 1, 5], ["deckSetSlide", 0, 3, 1],
  ])("%s %s seeks to the target slide's first spoken token", (action, index, cueIndex, word) => {
    const presentation = program()
    const frame = externalDisplayFrame(presentation, presentation.cues[cueIndex], "paused")
    expect(externalDisplayCommand({action, index}, presentation, frame)).toEqual({action: "seek", word})
  })

  test.each([
    null, {}, {action: "capture"}, {action: "deckStep"}, {action: "deckSetSlide", index: "1"},
    {action: "deckStep", index: NaN}, {action: "deckStep", index: Infinity},
    {action: "deckSetSlide", index: 0.5}, {action: "deckSetSlide", index: -1},
    {action: "deckSetSlide", index: 3}, {action: "deckSetSlide", index: 2},
    {action: "deckStep", index: -1},
  ])("ignores malformed, unsupported and unreachable navigation: %j", (detail) => {
    const presentation = program()
    const frame = externalDisplayFrame(presentation, presentation.cues[1], "paused")
    expect(externalDisplayCommand(detail, presentation, frame)).toBeNull()
  })

  test.each(["exit", "failed"])("returns %s so the UI can pause and release the native session", (action) => {
    const presentation = program()
    const frame = externalDisplayFrame(presentation, null, "idle")
    expect(externalDisplayCommand({action, index: 0}, presentation, frame)).toEqual({action})
  })
})
