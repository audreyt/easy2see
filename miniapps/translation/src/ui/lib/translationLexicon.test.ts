import {describe, expect, test} from "bun:test"

import {
  applyTranslationLexicon,
  DEFAULT_TRANSLATION_LEXICON_TEXT,
  MAX_TRANSLATION_LEXICON_BYTES,
  parseTranslationLexicon,
  parseTranslationLexiconStatus,
  utf8ByteLength,
} from "./translationLexicon"

describe("parseTranslationLexicon", () => {
  test("parses the seed entries", () => {
    const result = parseTranslationLexicon(DEFAULT_TRANSLATION_LEXICON_TEXT)
    expect(result.errors).toEqual([])
    expect(result.entries.map(({source, translation}) => ({source, translation}))).toEqual([
      {source: "Tenzin", translation: "丹增"},
      {source: "Tenzin Yangtso", translation: "丹增央措"},
    ])
    expect(result.normalizedText).toBe(DEFAULT_TRANSLATION_LEXICON_TEXT)
  })

  test("ignores BOM, CRLF, blank lines and whole-line comments; normalizes source whitespace", () => {
    const text = "\uFEFF# my glossary\r\n\r\n  Tenzin   Yangtso \t => \t 丹增央措 \r\nTenzin => 丹增\r\n"
    const result = parseTranslationLexicon(text)
    expect(result.errors).toEqual([])
    expect(result.entries.map((e) => e.source)).toEqual(["Tenzin Yangtso", "Tenzin"])
    expect(result.normalizedText).toBe("Tenzin Yangtso => 丹增央措\nTenzin => 丹增\n")
  })

  test("blank/comment-only glossary is valid and disables all terms", () => {
    const result = parseTranslationLexicon("\n# nothing here\n  \n")
    expect(result.errors).toEqual([])
    expect(result.entries).toEqual([])
    expect(result.normalizedText).toBe("")
  })

  test("reports line errors for missing/extra delimiters and empty fields", () => {
    const result = parseTranslationLexicon(
      ["Tenzin 丹增", "A => B => C", "=> 丹增", "Tenzin =>", "Ok => 好"].join("\n"),
    )
    expect(result.errors.map((e) => [e.line, e.code])).toEqual([
      [1, "missing-delimiter"],
      [2, "extra-delimiter"],
      [3, "empty-source"],
      [4, "empty-translation"],
    ])
    expect(result.normalizedText).toBeNull()
    expect(result.entries.map((e) => e.source)).toEqual(["Ok"])
  })

  test("rejects NUL characters with their line number", () => {
    const result = parseTranslationLexicon("Ok => 好\nBad\0 => x\n")
    expect(result.errors.map((e) => [e.line, e.code])).toEqual([[2, "nul-character"]])
  })

  test("rejects duplicate sources ignoring case and spaces", () => {
    const result = parseTranslationLexicon("Tenzin Yangtso => 丹增央措\nTENZIN   YANGTSO => 其他\n")
    expect(result.errors.map((e) => [e.line, e.code])).toEqual([[2, "duplicate-source"]])
    expect(result.entries).toHaveLength(1)
  })

  test("accepts exactly 64 KiB and rejects one byte more", () => {
    const tail = "\nTenzin => 丹增\n"
    const pad = MAX_TRANSLATION_LEXICON_BYTES - utf8ByteLength(tail)
    const exact = "#".padEnd(pad, "x") + tail
    expect(utf8ByteLength(exact)).toBe(MAX_TRANSLATION_LEXICON_BYTES)
    expect(parseTranslationLexicon(exact).errors).toEqual([])
    expect(parseTranslationLexicon(exact + " ").errors.map((e) => e.code)).toEqual(["too-large"])
  })

  test("rejects when the canonical text exceeds 64 KiB even if the raw text fits", () => {
    const result = parseTranslationLexicon("A=>" + "b".repeat(65533))
    expect(result.errors.map((e) => e.code)).toEqual(["too-large"])
    expect(result.normalizedText).toBeNull()
  })

  test("accepts a canonical text of exactly 64 KiB and reparses it cleanly", () => {
    const result = parseTranslationLexicon("A=>" + "b".repeat(65530))
    expect(result.errors).toEqual([])
    expect(result.normalizedText).not.toBeNull()
    expect(utf8ByteLength(result.normalizedText as string)).toBe(65536)
    const reparsed = parseTranslationLexicon(result.normalizedText as string)
    expect(reparsed.errors).toEqual([])
  })

  test("normalized text round-trips through the parser", () => {
    const once = parseTranslationLexicon("# c\nBeta => 乙\nAlpha => 甲\n")
    expect(once.normalizedText).not.toBeNull()
    const twice = parseTranslationLexicon(once.normalizedText as string)
    expect(twice.errors).toEqual([])
    expect(twice.normalizedText).toBe(once.normalizedText)
  })
})

describe("applyTranslationLexicon", () => {
  const result = parseTranslationLexicon(DEFAULT_TRANSLATION_LEXICON_TEXT)
  const entries = result.entries

  test("longest source wins, case-insensitively, across whitespace runs", () => {
    expect(applyTranslationLexicon("TENZIN   YANGTSO met Tenzin.", entries)).toBe("丹增央措 met 丹增.")
  })

  test("does not match inside a longer word", () => {
    expect(applyTranslationLexicon("Tenzing met Tenzin.", entries)).toBe("Tenzing met 丹增.")
  })

  test("empty glossary leaves text unchanged", () => {
    expect(applyTranslationLexicon("Tenzin", [])).toBe("Tenzin")
  })
})

describe("parseTranslationLexiconStatus", () => {
  test("defaults malformed details and sanitizes errors", () => {
    expect(parseTranslationLexiconStatus(null)).toEqual({
      action: "",
      requestId: null,
      supported: false,
      ok: false,
      canceled: false,
      text: "",
      errors: [],
    })
    const parsed = parseTranslationLexiconStatus({
      action: "set",
      requestId: "set-1",
      supported: true,
      ok: false,
      errors: ["junk", {line: 3.7, code: "duplicate-source", message: "Line 3: duplicate."}, {line: "x"}],
    })
    expect(parsed.requestId).toBe("set-1")
    expect(parsed.errors).toEqual([
      {line: 3, code: "duplicate-source", message: "Line 3: duplicate."},
      {line: 0, code: "invalid", message: "Invalid glossary line."},
    ])
  })
})
