import {describe, expect, test} from "bun:test"
import {G2_PROFILE} from "../../profiles/g2"
import {degradeScene} from "../degrade"
import {diffScene} from "../differ"
import {processScene} from "../process"
import type {SceneDisplayCapabilities, SceneElementInput} from "../types"

const G2_CAPS: SceneDisplayCapabilities = {
  width: 576,
  height: 288,
  canPosition: true,
  maxTextElements: 6,
  maxImageElements: 4,
  shapes: ["rect"],
  intensityLevels: 16,
  partialUpdate: true,
}

describe("rich_text scene pipeline", () => {
  test("fills default centered 400x200 box on G2 and preserves UTF-16 spokenChars untouched", () => {
    const input: SceneElementInput[] = [
      {
        type: "rich_text",
        id: "prompter",
        text: "你好，這是一段字幕。",
        spokenChars: 5,
        upcoming: "這是接下來的一句字幕。",
        style: {dimLevel: 7, fontSize: 24},
      },
    ]
    const processed = processScene(input, G2_CAPS, G2_PROFILE)
    expect(processed.degraded).toBe(false)
    expect(processed.dropped).toEqual([])
    expect(processed.elements).toHaveLength(1)
    expect(processed.elements[0]).toMatchObject({
      id: "prompter",
      type: "rich_text",
      box: {x: 88, y: 44, w: 400, h: 200},
      text: "你好，這是一段字幕。",
      spokenChars: 5,
      upcoming: "這是接下來的一句字幕。",
      style: {dimLevel: 7, fontSize: 24},
    })
  })

  test("diffs spokenChars, upcoming, and style changes without stripping fields", () => {
    let synth = 0
    const nextId = () => `~${++synth}`

    const p1 = processScene(
      [
        {
          type: "rich_text",
          id: "prompter",
          text: "字幕會隨著說話進度更新。",
          spokenChars: 0,
          upcoming: "下一句",
          style: {dimLevel: 7},
        },
      ],
      G2_CAPS,
      G2_PROFILE,
    )
    const d1 = diffScene([], p1.elements, nextId)
    expect(d1.elements[0].change).toBe("created")
    expect(d1.elements[0].spokenChars).toBe(0)
    expect(d1.elements[0].upcoming).toBe("下一句")

    // Identical frame → unchanged
    const dSame = diffScene(d1.elements, p1.elements, nextId)
    expect(dSame.elements[0].change).toBe("unchanged")

    // Spoken offset advances → updated (never unchanged!)
    const p2 = processScene(
      [
        {
          type: "rich_text",
          id: "prompter",
          text: "字幕會隨著說話進度更新。",
          spokenChars: 6,
          upcoming: "下一句",
          style: {dimLevel: 7},
        },
      ],
      G2_CAPS,
      G2_PROFILE,
    )
    const d2 = diffScene(d1.elements, p2.elements, nextId)
    expect(d2.elements[0].change).toBe("updated")
    expect(d2.elements[0].spokenChars).toBe(6)
    expect(d2.elements[0].upcoming).toBe("下一句")
    expect(d2.elements[0].style).toEqual({dimLevel: 7})

    // Upcoming changes → updated
    const p3 = processScene(
      [
        {
          type: "rich_text",
          id: "prompter",
          text: "字幕會隨著說話進度更新。",
          spokenChars: 6,
          upcoming: "再下一句",
          style: {dimLevel: 7},
        },
      ],
      G2_CAPS,
      G2_PROFILE,
    )
    const d3 = diffScene(d2.elements, p3.elements, nextId)
    expect(d3.elements[0].change).toBe("updated")
    expect(d3.elements[0].upcoming).toBe("再下一句")

    // dimLevel changes → updated
    const p4 = processScene(
      [
        {
          type: "rich_text",
          id: "prompter",
          text: "字幕會隨著說話進度更新。",
          spokenChars: 6,
          upcoming: "再下一句",
          style: {dimLevel: 9},
        },
      ],
      G2_CAPS,
      G2_PROFILE,
    )
    const d4 = diffScene(d3.elements, p4.elements, nextId)
    expect(d4.elements[0].change).toBe("updated")
    expect(d4.elements[0].style).toEqual({dimLevel: 9})
  })

  test("degrades cleanly to plain text_wall on non-positioning devices", () => {
    const degraded = degradeScene([
      {
        type: "rich_text",
        id: "prompter",
        text: "目前這句",
        spokenChars: 2,
        upcoming: "下一句\n再下一句",
      },
    ])
    expect(degraded.degraded).toBe(true)
    expect(degraded.dropped).toEqual([])
    expect(degraded.layout).toEqual({
      layoutType: "text_wall",
      text: "目前這句\n下一句\n再下一句",
    })
  })

  test("preserves split_bilingual secondary + layout, diffs secondary changes, and degrades cleanly", () => {
    let synth = 0
    const nextId = () => `~${++synth}`

    const p1 = processScene(
      [
        {
          type: "rich_text",
          id: "translation",
          text: "你好世界",
          spokenChars: 4,
          secondary: "Hello world",
          style: {layout: "split_bilingual", dimLevel: 7, fontSize: 24},
        },
      ],
      G2_CAPS,
      G2_PROFILE,
    )
    expect(p1.degraded).toBe(false)
    expect(p1.elements[0]).toMatchObject({
      id: "translation",
      type: "rich_text",
      box: {x: 88, y: 44, w: 400, h: 200},
      text: "你好世界",
      spokenChars: 4,
      secondary: "Hello world",
      style: {layout: "split_bilingual", dimLevel: 7, fontSize: 24},
    })

    const d1 = diffScene([], p1.elements, nextId)
    expect(d1.elements[0].change).toBe("created")
    expect(d1.elements[0].secondary).toBe("Hello world")
    expect(d1.elements[0].style).toEqual({layout: "split_bilingual", dimLevel: 7, fontSize: 24})

    // Updating only secondary marks the element updated (never unchanged).
    const p2 = processScene(
      [
        {
          type: "rich_text",
          id: "translation",
          text: "你好世界",
          spokenChars: 4,
          secondary: "Hello world again",
          style: {layout: "split_bilingual", dimLevel: 7, fontSize: 24},
        },
      ],
      G2_CAPS,
      G2_PROFILE,
    )
    const d2 = diffScene(d1.elements, p2.elements, nextId)
    expect(d2.elements[0].change).toBe("updated")
    expect(d2.elements[0].secondary).toBe("Hello world again")

    // Inline elements omit the `secondary` key entirely (Expo Android bridge safety).
    const pInline = processScene(
      [
        {
          type: "rich_text",
          id: "prompter",
          text: "哈囉",
          spokenChars: 2,
        },
      ],
      G2_CAPS,
      G2_PROFILE,
    )
    const dInline = diffScene([], pInline.elements, nextId)
    expect("secondary" in dInline.elements[0]).toBe(false)

    // Degrades split_bilingual to hard-newline separated text_wall on G1/non-positioning devices.
    const degraded = degradeScene([
      {
        type: "rich_text",
        id: "translation",
        text: "你好世界",
        spokenChars: 4,
        secondary: "Hello world",
        style: {layout: "split_bilingual", dimLevel: 7, fontSize: 24},
      },
    ])
    expect(degraded.degraded).toBe(true)
    expect(degraded.layout).toEqual({
      layoutType: "text_wall",
      text: "Hello world\n你好世界",
    })
  })
})
