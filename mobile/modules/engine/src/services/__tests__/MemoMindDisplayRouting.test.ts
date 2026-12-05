import {describe, expect, mock, test} from "bun:test"

mock.module("../../stores/settings", () => ({
  SETTINGS: {default_wearable: {key: "default_wearable"}},
  useSettingsStore: {getState: () => ({getSetting: () => undefined})},
}))
mock.module("../../stores/glasses", () => ({
  useGlassesStore: {
    getState: () => ({connection: {state: "disconnected"}, deviceModel: ""}),
    subscribe: () => () => {},
  },
}))
mock.module("../GlassesReadiness", () => ({
  isGlassesConnected: () => false,
}))

const {DisplayProcessor} = require("../DisplayProcessor") as typeof import("../DisplayProcessor")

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
