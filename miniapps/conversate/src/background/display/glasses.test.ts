/// <reference types="bun-types" />
import {describe, expect, test} from "bun:test"

import type {Cue} from "../../shared/types"
import {G2_PROFILE} from "../../../../../mobile/modules/engine/src/utils/display/profiles/g2"
import {processText} from "../../../../../mobile/modules/engine/src/utils/display/scene/text"
import {GlassesDisplay, LENS_ROW_PX, type GlassesRenderElement} from "./glasses"

function makeClock(start = 0) {
  let now = start
  const deferred: Array<{at: number; fn: () => void}> = []
  return {
    now: () => now,
    advance: (ms: number) => {
      now += ms
      deferred.sort((a, b) => a.at - b.at)
      while (deferred.length > 0 && deferred[0].at <= now) deferred.shift()!.fn()
    },
    defer: (fn: () => void, ms: number) => deferred.push({at: now + ms, fn}),
  }
}

function cue(title: string, kind: Cue["kind"] = "concept", languageNote?: string): Cue {
  return {id: `c-${title}`, kind, title, body: `Body for ${title}.`, t: 1, ...(languageNote ? {languageNote} : {})}
}

function makeDisplay(opts: Record<string, unknown> = {}) {
  const clock = makeClock()
  const frames: GlassesRenderElement[][] = []
  const display = new GlassesDisplay((els) => frames.push(els), {
    now: clock.now,
    defer: clock.defer,
    ...opts,
  })
  return {display, frames, clock}
}

const lastFrame = (frames: GlassesRenderElement[][]) => frames[frames.length - 1]
const frameText = (els: GlassesRenderElement[]) => els.map((e) => e.text).join("\n")

describe("G2 firmware text", () => {
  const frameVariants = (): GlassesRenderElement[][] => {
    const out: GlassesRenderElement[][] = []
    for (const liveLine of [false, true]) {
      const {display, frames} = makeDisplay({autoPopup: true, liveLine})
      display.setLiveLine({t: 1, text: "一段很長的即時逐字稿，用來確認底部那一行不會超出鏡片的寬度與高度。"})
      display.addCue({
        id: "long",
        kind: "answer",
        title: "A very long cue title that cannot possibly fit on one firmware row of the lens",
        body: "這是一段很長的提示內容，混合 English words 與中文字，用來確認主機會依照 G2 韌體字型的寬度換行，而且不會超過分配的行數。".repeat(3),
        t: 1,
        languageNote: "shown in English — on-device AI cannot write this language well enough",
      })
      display.pageBack()
      out.push(...frames)
    }
    const manual = makeDisplay({autoPopup: false})
    manual.display.addCue(cue("Hidden"))
    out.push(...manual.frames)
    return out
  }

  test("every element is firmware `text` on the 40px row grid", () => {
    for (const frame of frameVariants()) {
      expect(frame.length).toBeLessThanOrEqual(6) // G2 text-container pool
      for (const el of frame) {
        expect(el.type).toBe("text")
        expect(el.box.h % LENS_ROW_PX).toBe(0)
        expect(el.box.h).toBeGreaterThanOrEqual(LENS_ROW_PX)
        expect(el.box.y + el.box.h).toBeLessThanOrEqual(288)
        expect(el.style.maxLines).toBe(el.box.h / LENS_ROW_PX)
        expect(el.text).not.toContain("ⓘ")
      }
    }
  })

  test("boxes never overlap and stay stable across frames", () => {
    const boxes = new Map<string, string>()
    for (const frame of frameVariants().filter((f) => f.length > 0)) {
      const sorted = [...frame].sort((a, b) => a.box.y - b.box.y)
      for (let i = 1; i < sorted.length; i++) {
        expect(sorted[i].box.y).toBeGreaterThanOrEqual(sorted[i - 1].box.y + sorted[i - 1].box.h)
      }
      const live = frame.some((el) => el.id === "conversate-live")
      for (const el of frame) {
        const key = `${live}:${el.id}`
        const box = JSON.stringify(el.box)
        if (boxes.has(key)) expect(boxes.get(key)).toBe(box)
        else boxes.set(key, box)
      }
    }
  })

  test("the host fits every element without dropping it, at G2 metrics", () => {
    for (const frame of frameVariants()) {
      for (const el of frame) {
        const out = processText(el.text, el.box, el.style, G2_PROFILE)
        expect(out.layout.capacity).toBe(el.style.maxLines)
        expect(out.layout.lines.length).toBeLessThanOrEqual(el.style.maxLines)
        if (el.text) expect(out.layout.lines.length).toBeGreaterThan(0)
      }
    }
  })
})

describe("auto pop-up mode", () => {
  test("new cue renders KIND · title + body immediately", () => {
    const {display, frames} = makeDisplay({autoPopup: true})
    display.addCue(cue("Semantic Search"))
    const text = frameText(lastFrame(frames))
    expect(text).toContain("CONCEPT · Semantic Search")
    expect(text).toContain("Body for Semantic Search.")
  })

  test("cue auto-dismisses after the cue duration", () => {
    const {display, frames, clock} = makeDisplay({autoPopup: true, cueDurationMs: 8_000})
    display.addCue(cue("Roadmap"))
    clock.advance(8_001)
    const text = frameText(lastFrame(frames))
    expect(text).not.toContain("Roadmap")
  })

  test("language note renders under the cue", () => {
    const {display, frames} = makeDisplay({autoPopup: true})
    display.addCue(cue("개념", "concept", "shown in English — on-device AI cannot write ko"))
    const text = frameText(lastFrame(frames))
    expect(text).toContain("shown in English")
  })
})

describe("manual mode (auto pop-up off)", () => {
  test("new cue shows only ● N new cue until tapped", () => {
    const {display, frames} = makeDisplay({autoPopup: false})
    display.addCue(cue("Hidden Cue"))
    const text = frameText(lastFrame(frames))
    expect(text).toContain("● 1 new cue")
    expect(text).not.toContain("Hidden Cue")
    display.addCue(cue("Second Cue"))
    expect(frameText(lastFrame(frames))).toContain("● 2 new cues")
  })

  test("single_tap expands the newest cue", () => {
    const {display, frames} = makeDisplay({autoPopup: false})
    display.addCue(cue("Hidden Cue"))
    display.tap()
    const text = frameText(lastFrame(frames))
    expect(text).toContain("CONCEPT · Hidden Cue")
  })
})

describe("live transcript line", () => {
  test("live line shows the last final, or its translation", () => {
    const {display, frames} = makeDisplay({liveLine: true})
    display.setLiveLine({t: 1, text: "你好嗎", translation: "How are you"})
    expect(frameText(lastFrame(frames))).toContain("How are you")
    display.setLiveLine({t: 2, text: "plain english"})
    expect(frameText(lastFrame(frames))).toContain("plain english")
  })

  test("live line stays under a visible cue", () => {
    const {display, frames} = makeDisplay({autoPopup: true, liveLine: true})
    display.setLiveLine({t: 1, text: "live words"})
    display.addCue(cue("Cue Title"))
    const text = frameText(lastFrame(frames))
    expect(text).toContain("Cue Title")
    expect(text).toContain("live words")
  })
})

describe("swipe paging", () => {
  test("swipe pages through cues with an index marker", () => {
    const {display, frames} = makeDisplay({autoPopup: true})
    display.addCue(cue("First"))
    display.addCue(cue("Second"))
    display.pageBack()
    const text = frameText(lastFrame(frames))
    expect(text).toContain("First")
    expect(text).toContain("(1/2)")
    display.pageForward()
    expect(frameText(lastFrame(frames))).toContain("Second")
  })

  test("paging pins the cue — no auto-dismiss", () => {
    const {display, frames, clock} = makeDisplay({autoPopup: true, cueDurationMs: 5_000})
    display.addCue(cue("Pinned"))
    display.pageBack()
    clock.advance(10_000)
    expect(frameText(lastFrame(frames))).toContain("Pinned")
  })
})

describe("clear", () => {
  test("clear empties the lens", () => {
    const {display, frames} = makeDisplay({autoPopup: true})
    display.addCue(cue("Gone"))
    display.clear()
    expect(lastFrame(frames)).toHaveLength(0)
  })
})