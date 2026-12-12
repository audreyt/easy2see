import {
  MAX_TRANSLATION_LEXICON_BYTES,
  parseTranslationLexicon,
  utf8ByteLength,
} from "@/components/miniapp/translationLexicon"

describe("host parseTranslationLexicon", () => {
  it("normalizes BOM/CRLF/comments and source whitespace", () => {
    const result = parseTranslationLexicon("\uFEFF#註解\r\n\r\n  Tenzin   Yangtso => 丹增央措 \r\nTenzin => 丹增\r\n")
    expect(result.errors).toEqual([])
    expect(result.normalizedText).toBe("Tenzin Yangtso => 丹增央措\nTenzin => 丹增\n")
  })

  it("treats blank/comment-only text as a valid empty glossary", () => {
    const result = parseTranslationLexicon("# none\n\n")
    expect(result.errors).toEqual([])
    expect(result.entries).toEqual([])
    expect(result.normalizedText).toBe("")
  })

  it("reports missing/extra delimiters, empty fields, NUL and duplicates by line", () => {
    const result = parseTranslationLexicon(
      [
        "no delimiter",
        "A => B => C",
        "=> 丹增",
        "Tenzin =>",
        "Bad\0 => x",
        "Tenzin Yangtso => 丹增央措",
        "tenzin   yangtso => 其他",
      ].join("\n"),
    )
    expect(result.errors.map((e) => [e.line, e.code])).toEqual([
      [1, "missing-delimiter"],
      [2, "extra-delimiter"],
      [3, "empty-source"],
      [4, "empty-translation"],
      [5, "nul-character"],
      [7, "duplicate-source"],
    ])
    expect(result.normalizedText).toBeNull()
  })

  it("accepts exactly 64 KiB of UTF-8 and rejects one byte more", () => {
    const tail = "\nTenzin => 丹增\n"
    const pad = MAX_TRANSLATION_LEXICON_BYTES - utf8ByteLength(tail)
    const exact = "#".padEnd(pad, "x") + tail
    expect(utf8ByteLength(exact)).toBe(MAX_TRANSLATION_LEXICON_BYTES)
    expect(parseTranslationLexicon(exact).errors).toEqual([])
    expect(parseTranslationLexicon(exact + " ").errors.map((e) => e.code)).toEqual(["too-large"])
  })
})
