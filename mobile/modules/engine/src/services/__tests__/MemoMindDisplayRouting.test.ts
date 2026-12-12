import {afterEach, beforeEach, describe, expect, mock, test} from "bun:test"

import type {DisplayRequestResult} from "../LocalDisplayManager"
import type {SceneElementInput} from "../../utils/display/scene/types"

const sent: {view?: string; layout?: Record<string, unknown>; scene?: unknown}[] = []
let selectedModel = "MemoMind One"

mock.module("@mentra/bluetooth-sdk/internal", () => ({
  default: {
    displayEvent: (event: (typeof sent)[number]) => {
      sent.push(event)
      return Promise.resolve()
    },
  },
}))
mock.module("@mentra/miniapp/hardware", () => require("../../../../miniapp/src/hardware"))
mock.module("../../stores/settings", () => ({
  SETTINGS: {default_wearable: {key: "default_wearable"}},
  useSettingsStore: {getState: () => ({getSetting: () => selectedModel})},
}))
mock.module("../../stores/glasses", () => ({
  useGlassesStore: {
    getState: () => ({connection: {state: "connected", fullyBooted: true}, deviceModel: selectedModel}),
    subscribe: () => () => {},
  },
}))
mock.module("../../stores/display", () => ({
  useDisplayStore: {getState: () => ({setDisplayEvent: () => {}})},
}))
mock.module("../GlassesReadiness", () => ({
  isGlassesConnected: (connection: {state: string}) => connection.state === "connected",
}))
mock.module("../../utils/timers", () => ({
  BgTimer: {
    setTimeout: (callback: () => void, delay: number) => setTimeout(callback, delay),
    clearTimeout: (id: ReturnType<typeof setTimeout>) => clearTimeout(id),
  },
}))

const {DisplayProcessor} = require("../DisplayProcessor") as typeof import("../DisplayProcessor")
const {default: localDisplayManager} = require("../LocalDisplayManager") as typeof import("../LocalDisplayManager")
const {default: sceneRenderer} = require("../SceneRenderer") as typeof import("../SceneRenderer")

beforeEach(() => {
  sent.length = 0
  selectedModel = "MemoMind One"
  DisplayProcessor.getInstance().setDeviceModel(selectedModel)
  localDisplayManager._resetForTest()
})

afterEach(() => {
  localDisplayManager._resetForTest()
})

describe("MemoMind One display profile", () => {
  test.each(["MemoMind One", "memomind-one", "MemoMind", " memo mind "])(
    "selects MemoMind before G1 or G2 for %s",
    (model) => {
      const displayProcessor = DisplayProcessor.getInstance()
      displayProcessor.setDeviceModel(model)
      expect(displayProcessor.getDeviceModel()).toBe("memomind-one")
      expect(displayProcessor.getProfile()).toMatchObject({
        id: "memomind-one",
        displayWidthPx: 600,
        displayHeightPx: 350,
        maxLines: 10,
        nativeDoubleTextWall: true,
      })
      expect(displayProcessor.getProfile().lineHeightPx).toBeUndefined()
    },
  )

  test("does not steal Even Realities G2", () => {
    const displayProcessor = DisplayProcessor.getInstance()
    displayProcessor.setDeviceModel("Even Realities G2")
    expect(displayProcessor.getProfile().id).toBe("even-realities-g2")
  })
})

describe("MemoMind One bilingual routing", () => {
  test("does not advertise unsupported positioning", () => {
    expect(sceneRenderer.currentCapabilities()?.canPosition).toBe(false)
  })

  test("preserves legacy double_text_wall through DisplayProcessor and LocalDisplayManager", () => {
    let result: DisplayRequestResult | undefined
    localDisplayManager.request(
      "com.mentra.translation",
      {
        view: "main",
        layout: {
          layoutType: "double_text_wall",
          topText: "你好世界",
          bottomText: "Hello world",
        },
      },
      (value) => {
        result = value
      },
    )

    expect(result).toMatchObject({status: "displayed"})
    expect(sent).toHaveLength(1)
    expect(sent[0].scene).toBeUndefined()
    expect(sent[0].layout).toMatchObject({
      layoutType: "double_text_wall",
      topText: "你好世界",
      bottomText: "Hello world",
    })
  })

  test("falls back to text_wall when legacy double_text_wall has only one non-empty side", () => {
    localDisplayManager.request("com.mentra.translation", {
      view: "main",
      layout: {
        layoutType: "double_text_wall",
        topText: "Only one line",
        bottomText: "",
      },
    })

    expect(sent).toHaveLength(1)
    expect(sent[0].layout).toMatchObject({
      layoutType: "text_wall",
      text: "Only one line",
    })
  })

  test("routes Translation's two windowed text bands to the bilingual HUD with line feedback", () => {
    const style = {maxLines: 3, textWindow: "end", breakMode: "word"} as const
    const scene: SceneElementInput[] = [
      {type: "text", id: "original", box: {x: 0, y: 0, w: 480, h: 175}, text: "Good morning", style},
      {type: "text", id: "translation", box: {x: 0, y: 175, w: 480, h: 175}, text: "早安", style},
    ]
    let result: DisplayRequestResult | undefined
    localDisplayManager.request("com.mentra.translation", {view: "main", scene, includeTextLayout: true}, (value) => {
      result = value
    })

    expect(sent).toHaveLength(1)
    expect(sent[0].layout).toEqual({layoutType: "double_text_wall", topText: "早安", bottomText: "Good morning"})
    expect(result).toMatchObject({
      status: "displayed",
      textLayout: {original: {lines: [{text: "Good morning"}]}, translation: {lines: [{text: "早安"}]}},
    })
  })

  test("preserves split_bilingual rich_text scenes as native double_text_wall (translated top, source bottom)", () => {
    const elements: SceneElementInput[] = [
      {
        type: "rich_text",
        id: "translation",
        box: {x: 100, y: 75, w: 400, h: 200},
        text: "你好世界",
        spokenChars: 4,
        secondary: "Hello world",
        style: {layout: "split_bilingual", dimLevel: 7, fontSize: 24},
      },
    ]

    let result: DisplayRequestResult | undefined
    localDisplayManager.request("com.mentra.translation", {view: "main", scene: elements}, (value) => {
      result = value
    })

    expect(result).toMatchObject({status: "displayed", degraded: true, dropped: []})
    expect(sent).toHaveLength(1)
    expect(sent[0].scene).toBeUndefined()
    expect(sent[0].layout).toEqual({
      layoutType: "double_text_wall",
      topText: "你好世界",
      bottomText: "Hello world",
    })
  })

  test("degrades inline rich_text scenes to text_wall for the teleprompter", () => {
    const elements: SceneElementInput[] = [
      {
        type: "rich_text",
        id: "prompter",
        box: {x: 0, y: 0, w: 600, h: 350},
        text: "Spoken line",
        spokenChars: 6,
        upcoming: "Upcoming line",
      },
    ]

    localDisplayManager.request("com.mentra.captions", {view: "main", scene: elements})

    expect(sent).toHaveLength(1)
    expect(sent[0].layout).toMatchObject({
      layoutType: "text_wall",
      text: "Spoken line\nUpcoming line",
    })
  })

  test("keeps G1 double_text_wall and split_bilingual degradation on text_wall", () => {
    selectedModel = "Even Realities G1"
    DisplayProcessor.getInstance().setDeviceModel(selectedModel)

    localDisplayManager.request("com.mentra.translation", {
      view: "main",
      layout: {
        layoutType: "double_text_wall",
        topText: "Left",
        bottomText: "Right",
      },
    })
    expect(sent[0].layout?.layoutType).toBe("text_wall")

    sent.length = 0
    localDisplayManager.request("com.mentra.translation", {
      view: "main",
      scene: [
        {
          type: "rich_text",
          id: "translation",
          text: "你好世界",
          spokenChars: 4,
          secondary: "Hello world",
          style: {layout: "split_bilingual", dimLevel: 7, fontSize: 24},
        },
      ],
    })
    expect(sent[0].layout?.layoutType).toBe("text_wall")
  })
})
