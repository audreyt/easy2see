// Shared format for the on-device English -> zh-TW glossary file
// (translation-lexicon.txt). One `source => translation` per line.
// Blank lines and whole-line `#` comments are ignored; a blank/comment-only
// file is valid and intentionally disables every term. The host bridge
// re-validates with the mobile copy of this parser
// (mobile/src/components/miniapp/translationLexicon.ts) — keep the two in sync.

export const TRANSLATION_LEXICON_FILENAME = "translation-lexicon.txt"
export const MAX_TRANSLATION_LEXICON_BYTES = 64 * 1024

export const DEFAULT_TRANSLATION_LEXICON_ENTRIES = [
  {source: "Tenzin", translation: "丹增"},
  {source: "Tenzin Yangtso", translation: "丹增央措"},
] as const

export const DEFAULT_TRANSLATION_LEXICON_TEXT = "Tenzin => 丹增\nTenzin Yangtso => 丹增央措\n"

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
  /** Canonical `source => translation` text; only present when valid. */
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

function escapeRegExp(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
}

/**
 * Apply entries to a sentence the way the native translator does: longest
 * source first, case-insensitive, runs of whitespace inside a source match any
 * whitespace run, and a match may not touch a letter/digit/underscore on
 * either side (so "Tenzin" never fires inside "Tenzing").
 */
export function applyTranslationLexicon(text: string, entries: readonly TranslationLexiconEntry[]): string {
  if (entries.length === 0 || !text) return text
  const byKey = new Map<string, string>()
  for (const entry of entries) {
    const source = normalizeLexiconSource(entry.source)
    if (source) byKey.set(lexiconSourceKey(source), entry.translation)
  }
  if (byKey.size === 0) return text
  const pattern = [...byKey.keys()]
    .sort((a, b) => b.length - a.length)
    .map((key) => key.split(" ").map(escapeRegExp).join("\\s+"))
    .join("|")
  const regex = new RegExp(`(?<![\\p{L}\\p{N}_])(?:${pattern})(?![\\p{L}\\p{N}_])`, "giu")
  return text.replace(regex, (matched) => byKey.get(lexiconSourceKey(matched)) ?? matched)
}

export interface TranslationLexiconStatusDetail {
  action: string
  requestId: string | number | null
  supported: boolean
  ok: boolean
  canceled: boolean
  text: string
  errors: TranslationLexiconError[]
}

function parseErrors(detail: Record<string, unknown>): TranslationLexiconError[] {
  if (!Array.isArray(detail.errors)) return []
  const errors: TranslationLexiconError[] = []
  for (const raw of detail.errors) {
    if (!raw || typeof raw !== "object") continue
    const obj = raw as Record<string, unknown>
    const line = typeof obj.line === "number" && Number.isFinite(obj.line) ? Math.trunc(obj.line) : 0
    const code = typeof obj.code === "string" && obj.code ? obj.code : "invalid"
    const message = typeof obj.message === "string" && obj.message ? obj.message : "Invalid glossary line."
    errors.push({line, code, message})
    if (errors.length >= 20) break
  }
  return errors
}

/** Sanitize an untrusted bridge detail before it reaches component state. */
export function parseTranslationLexiconStatus(detail: unknown): TranslationLexiconStatusDetail {
  const obj = detail && typeof detail === "object" ? (detail as Record<string, unknown>) : {}
  return {
    action: typeof obj.action === "string" ? obj.action : "",
    requestId: typeof obj.requestId === "string" || typeof obj.requestId === "number" ? obj.requestId : null,
    supported: obj.supported === true,
    ok: obj.ok === true,
    canceled: obj.canceled === true,
    text: typeof obj.text === "string" ? obj.text : "",
    errors: parseErrors(obj),
  }
}
