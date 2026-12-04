import {describe, expect, test} from "bun:test"
import {normalizeWords, ScriptEngine} from "./ScriptEngine"

describe("conservative speech following", () => {
  test.each([
    ["one two three four five six seven eight nine ten", "nine ten"],
    ["one two three four five six seven eight nine ten", "three four"],
    ["we care for each other", "today I improvise about we care"],
  ])("holds on weak or remote evidence in %s", (script, spoken) => {
    const engine = new ScriptEngine({numberOfLines: 4})
    engine.setScript(script)
    expect(engine.matchSpoken(normalizeWords(spoken), 0)).toBe(0)
  })

  test("repeated delivery does not consume the next occurrence", () => {
    const engine = new ScriptEngine({numberOfLines: 4})
    engine.setScript("we care we care for each other")
    const cursor = engine.matchSpoken(normalizeWords("we care"), 0)
    expect(cursor).toBe(2)
    expect(engine.matchSpoken(normalizeWords("we care"), cursor)).toBe(2)
    expect(engine.matchSpoken(normalizeWords("we care for each other"), cursor)).toBe(7)
  })

  test("strong evidence bridges a small omission", () => {
    const engine = new ScriptEngine({numberOfLines: 4})
    engine.setScript("well we care for each other")
    expect(engine.matchSpoken(normalizeWords("we care for each other"), 0)).toBe(6)
  })

  test.each([
    ["仁愛之心", "人爱之心", 4],
    ["我在銀行工作", "我在银航工作", 6],
    ["我們今天要討論三個主題", "我们今天要讨论四个主题", 0],
  ])("compares Mandarin readings without changing %s", (script, spoken, position) => {
    const engine = new ScriptEngine({numberOfLines: 4})
    engine.setScript(script)
    expect(engine.matchSpoken(normalizeWords(spoken), 0)).toBe(position)
    expect(engine.textFrom(0)).toBe(script)
  })

  test.each([
    ["we now begin the", 8],
    ["we now", 0],
    ["final words wait for their turn", 0],
  ])("recovers only with a strong opening of the next line: %s", (spoken, position) => {
    const engine = new ScriptEngine({numberOfLines: 4})
    engine.setScript("rareopening unheard first line\nwe now begin the next useful section\nfinal words wait for their turn")
    expect(engine.matchSpoken(normalizeWords(spoken), 0)).toBe(position)
  })

  test("keeps the full evidence of a long connected utterance", () => {
    const engine = new ScriptEngine({numberOfLines: 4})
    const words = Array.from({length: 80}, (_, index) => `word${index}`)
    engine.setScript(words.join(" "))
    expect(engine.matchSpoken(words, 0)).toBe(80)
  })
})
