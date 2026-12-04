import {expect, test} from "bun:test"
import {Script} from "node:vm"

import {miniappGlobalsScript} from "../miniappGlobalsScript"

test("live geometry refresh preserves page globals and does not reinstall console hooks", () => {
  const css = new Map<string, string>()
  const log = () => undefined
  const context = {
    window: {MentraOS: {pageState: "retained"} as Record<string, unknown>},
    document: {documentElement: {style: {setProperty: (key: string, value: string) => css.set(key, value)}}},
    console: {log},
  }

  new Script(miniappGlobalsScript({
    platform: "ios",
    screenWidth: 844,
    packageName: "com.mentra.teleprompter",
    safeAreaInsets: {top: 0, bottom: 21, left: 44, right: 44},
    webviewFillsStatusBar: true,
    refreshOnly: true,
  })).runInNewContext(context)

  expect(context.window.MentraOS.pageState).toBe("retained")
  expect(context.window.MentraOS.safeAreaInsets).toEqual({top: 0, bottom: 21, left: 44, right: 44})
  expect(context.window.MentraOS.capsuleMenu).toEqual({
    top: 8, right: 16, bottom: 40, left: 748, width: 80, height: 32,
  })
  expect(css.get("--mentra-safe-bottom")).toBe("21px")
  expect(css.get("--mentra-capsule-left")).toBe("748px")
  expect(context.console.log).toBe(log)
})
