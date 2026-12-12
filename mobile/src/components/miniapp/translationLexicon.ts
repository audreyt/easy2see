// Keep in sync with miniapps/translation/src/ui/lib/translationLexicon.ts:
// the host bundle cannot import the miniapp source, so the validated format
// lives in both places and the host copy is the authority at save time.

export const TRANSLATION_LEXICON_FILENAME = "translation-lexicon.txt"
export const MAX_TRANSLATION_LEXICON_BYTES = 64 * 1024

export interface TranslationLexiconEntry {
  source: string
  translation: string
  line: number
}

export interface TranslationLexiconError {
  line: number
  code: string
  message: string
}

export interface TranslationLexiconParseResult {
  entries: TranslationLexiconEntry[]
  errors: TranslationLexiconError[]
  normalizedText: string | null
}

export function utf8ByteLength(text: string): number {
  return new TextEncoder().encode(text).length
}

export function normalizeLexiconSource(source: string): string {
  return source.trim().replace(/\s+/g, " ")
}

export function lexiconSourceKey(source: string): string {
  return normalizeLexiconSource(source).toLowerCase()
}

export function parseTranslationLexicon(text: string): TranslationLexiconParseResult {
  const errors: TranslationLexiconError[] = []
  const entries: TranslationLexiconEntry[] = []

  if (utf8ByteLength(text) > MAX_TRANSLATION_LEXICON_BYTES) {
    return {
      entries,
      errors: [
        {
          line: 0,
          code: "too-large",
          message: "The glossary is larger than 64 KiB. Remove some lines and try again.",
        },
      ],
      normalizedText: null,
    }
  }

  const body = text.startsWith("\uFEFF") ? text.slice(1) : text
  const lines = body.split(/\r\n|\n|\r/)
  const firstLineByKey = new Map<string, number>()

  lines.forEach((rawLine, index) => {
    const line = index + 1
    if (rawLine.includes("\0")) {
      errors.push({line, code: "nul-character", message: `Line ${line}: contains a NUL character.`})
      return
    }
    const trimmed = rawLine.trim()
    if (!trimmed || trimmed.startsWith("#")) return

    const parts = rawLine.split("=>")
    if (parts.length < 2) {
      errors.push({
        line,
        code: "missing-delimiter",
        message: `Line ${line}: use one "source => translation" per line.`,
      })
      return
    }
    if (parts.length > 2) {
      errors.push({
        line,
        code: "extra-delimiter",
        message: `Line ${line}: only one "=>" is allowed per line.`,
      })
      return
    }

    const source = normalizeLexiconSource(parts[0])
    const translation = parts[1].trim()
    if (!source) {
      errors.push({line, code: "empty-source", message: `Line ${line}: the source before "=>" is empty.`})
      return
    }
    if (!translation) {
      errors.push({
        line,
        code: "empty-translation",
        message: `Line ${line}: the translation after "=>" is empty.`,
      })
      return
    }

    const key = lexiconSourceKey(source)
    const firstLine = firstLineByKey.get(key)
    if (firstLine !== undefined) {
      errors.push({
        line,
        code: "duplicate-source",
        message: `Line ${line}: duplicate source (first on line ${firstLine}, ignoring case and spaces).`,
      })
      return
    }
    firstLineByKey.set(key, line)
    entries.push({source, translation, line})
  })

  if (errors.length !== 0) {
    return {entries, errors, normalizedText: null}
  }
  const normalizedText = formatTranslationLexicon(entries)
  if (utf8ByteLength(normalizedText) > MAX_TRANSLATION_LEXICON_BYTES) {
    errors.push({
      line: 0,
      code: "too-large",
      message: "The glossary is larger than 64 KiB. Remove some lines and try again.",
    })
    return {entries: [], errors, normalizedText: null}
  }
  return {entries, errors, normalizedText}
}

export function formatTranslationLexicon(entries: readonly TranslationLexiconEntry[]): string {
  if (entries.length === 0) return ""
  return entries.map((entry) => `${entry.source} => ${entry.translation}`).join("\n") + "\n"
}
