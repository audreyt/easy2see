import {GlobalRegistrator} from "@happy-dom/global-registrator"
import {afterAll, beforeAll, expect, mock, test} from "bun:test"
import {act} from "react"
import {createRoot} from "react-dom/client"

import {LanguageSelector} from "./LanguageSelector"

beforeAll(() => {
  GlobalRegistrator.register()
  ;(globalThis as {IS_REACT_ACT_ENVIRONMENT?: boolean}).IS_REACT_ACT_ENVIRONMENT = true
})
afterAll(() => GlobalRegistrator.unregister())

test.each([
  {picks: ["Français"], language: "fr-FR", hints: []},
  {picks: ["Mandarin (Taiwan)", "English"], language: "zh-TW", hints: ["en-US"]},
])("a resent copy of the saved settings keeps $language and hints until Save", async ({picks, language, hints}) => {
  const onSave = mock(async (_language: string, _hints: string[]) => {})
  const root = createRoot(document.body.appendChild(document.createElement("div")))
  const render = () =>
    root.render(<LanguageSelector currentLanguage="auto" currentHints={[]} onSave={onSave} onCancel={() => {}} />)
  const press = (text: string) => {
    const button = [...document.querySelectorAll("button")].find((button) => button.textContent?.includes(text))
    if (!button) throw new Error(`Missing language picker button: ${text}`)
    button.click()
  }

  try {
    await act(render)
    for (const pick of picks) await act(() => press(pick))
    await act(render) // the background's resync: equal settings, a new hints array
    await act(async () => press("Save"))

    expect(onSave).toHaveBeenCalledWith(language, hints)
  } finally {
    await act(() => root.unmount())
  }
})

test("on Android the picker lists only Sherpa languages and no Traditional Chinese", async () => {
  ;(window as unknown as {MentraOS?: {platform: string}}).MentraOS = {platform: "android"}
  const root = createRoot(document.body.appendChild(document.createElement("div")))
  try {
    await act(() =>
      root.render(<LanguageSelector currentLanguage="auto" currentHints={[]} onSave={async () => {}} onCancel={() => {}} />),
    )
    const labels = [...document.querySelectorAll("button")].map((button) => button.textContent ?? "")
    expect(labels.some((text) => text.includes("Français"))).toBe(true)
    expect(labels.some((text) => text.includes("Chinese (Simplified)"))).toBe(true)
    expect(labels.some((text) => text.includes("Chinese (Traditional)"))).toBe(false)
    expect(labels.some((text) => text.includes("Mandarin (Taiwan)"))).toBe(false)
    expect(labels.some((text) => text.includes("日本語"))).toBe(false)
  } finally {
    await act(() => root.unmount())
    delete (window as unknown as {MentraOS?: unknown}).MentraOS
  }
})
