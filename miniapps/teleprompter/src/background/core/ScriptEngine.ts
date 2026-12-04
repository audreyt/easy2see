/**
 * ScriptEngine — script content, reading position, and voice matching.
 *
 * Layout comes from the host: MentraOS owns wrapping and reports line
 * boundaries through render results (acceptLayout). The engine keeps the
 * word index, pacing weights, and voice anchoring on top of that.
 *
 * Tokenization is CJK-aware and shared with the spoken probe: Han
 * characters become one token each and Traditional folds to Simplified for
 * comparison only — display text always comes from the unmodified source.
 */
import type {RenderTextLayout} from "@mentra/miniapp/background"
import {foldHantToHans} from "./HanFold"
import {soundsAlike} from "./HanSound"

/**
 * CJK unified ideographs plus hiragana/katakana. Single-character tokens:
 * these scripts have no spaces, so a whitespace split would collapse a
 * whole sentence into one token and voice anchoring could never match.
 * (Inlined from the retired vendor script-detection tables.)
 */
function* speechTokens(text: string) {
  const pattern =
    /[\p{Script_Extensions=Han}\p{Script_Extensions=Hiragana}\p{Script_Extensions=Katakana}]\p{M}*|[^\p{Script_Extensions=Han}\p{Script_Extensions=Hiragana}\p{Script_Extensions=Katakana}\s]+/gu
  for (const match of text.matchAll(pattern)) {
    const word = normalizeWord(match[0])
    if (word) yield {word, end: match.index! + match[0].length}
  }
}

function isCJKCharacter(char: string): boolean {
  const cp = char.codePointAt(0)
  if (cp === undefined) return false
  return (
    (cp >= 0x4e00 && cp <= 0x9fff) ||
    (cp >= 0x3400 && cp <= 0x4dbf) ||
    (cp >= 0x20000 && cp <= 0x2a6df) ||
    (cp >= 0x2a700 && cp <= 0x2b73f) ||
    (cp >= 0x2b740 && cp <= 0x2b81f) ||
    (cp >= 0xf900 && cp <= 0xfaff) ||
    (cp >= 0x3040 && cp <= 0x309f) ||
    (cp >= 0x30a0 && cp <= 0x30ff) ||
    (cp >= 0x31f0 && cp <= 0x31ff)
  )
}

/**
 * Pacing weight of a single CJK character token, relative to one Latin word.
 * Chinese averages ~2 characters per word, so each Han char counts as half a
 * "word" — keeps the WPM dial meaningful for Chinese scripts instead of
 * silently halving the effective speed.
 */
const CJK_TOKEN_WEIGHT = 0.5

/**
 * Lowercase, strip everything but letters/digits, then fold Traditional Han
 * characters to Simplified. The fold is comparison-only: the on-device Sherpa
 * "zh" model emits Simplified Chinese, so a Traditional script must be
 * compared in the same script the transcripts arrive in. Rendered text never
 * passes through here — display text comes from the unmodified source via
 * textFrom, not the norms.
 */
export function normalizeWord(raw: string): string {
  return foldHantToHans(raw.normalize("NFC").toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ""))
}

/**
 * Split arbitrary spoken/script text into normalized, non-empty word tokens.
 *
 * CJK-aware: Chinese (and Japanese) is written without spaces, so a
 * whitespace split would collapse a whole sentence into ONE token and the
 * trailing-word anchor could never match. CJK characters therefore become
 * one token each; every other run (Latin words, Korean syllable blocks,
 * digits) stays a single token exactly as before. The SAME function builds
 * the script's word index and the spoken probe — the two sides must tokenize
 * identically or the cursor→line mapping corrupts.
 */
export function normalizeWords(text: string): string[] {
  if (/[\p{Script=Hiragana}\p{Script=Katakana}]/u.test(text)) {
    return Array.from(speechTokens(text), (token) => token.word)
  }
  const out: string[] = []
  for (const raw of text.split(/\s+/)) {
    const n = normalizeWord(raw)
    if (!n) continue
    let run = ""
    for (const ch of n) {
      if (isCJKCharacter(ch)) {
        if (run) {
          out.push(run)
          run = ""
        }
        out.push(ch)
      } else {
        run += ch
      }
    }
    if (run) out.push(run)
  }
  return out
}

export class ScriptEngine {
  private text = ""
  private japanese = false
  private speechNorms: string[] = []
  private speechPositions: number[] = []
  private splitWords: boolean[] = []
  private wordNorms: string[] = []
  private wordStarts: number[] = []
  private wordEnds: number[] = []
  private lineStarts = [0]
  /** Token indices that open a script line (after a newline); voice recovery may land only on the next one. */
  private scriptLineStarts: number[] = []
  private numberOfLines: number

  /** cumWeights[i] = total pacing weight of tokens 0..i inclusive. */
  private cumWeights: number[] = []

  constructor(config: {numberOfLines: number}) {
    this.numberOfLines = config.numberOfLines
  }

  setScript(text: string): void {
    this.japanese = /[\p{Script=Hiragana}\p{Script=Katakana}]/u.test(text)
    this.text = text ?? ""
    if (this.japanese) {
      this.cumWeights = []
    this.wordNorms = []
    this.wordStarts = []
    this.wordEnds = []
    this.speechNorms = []
    this.speechPositions = []
    this.splitWords = []
    for (const match of this.text.matchAll(/\S+/gu)) {
      const word = normalizeWord(match[0])
      if (!word) continue
      this.wordNorms.push(word)
      this.wordStarts.push(match.index!)
      this.wordEnds.push(match.index! + match[0].length)
      this.cumWeights.push(this.wordNorms.length)
      const tokens = Array.from(speechTokens(match[0]))
      const index = this.wordNorms.length - 1
      this.splitWords.push(tokens.length > 1)
      for (let i = 0; i < tokens.length; i++) {
        this.speechNorms.push(tokens[i].word)
        // Fractional word positions let speech move within an unspaced sentence
        // without changing WPM timing, word counts, or English cursor semantics.
        this.speechPositions.push(index + (i === tokens.length - 1 ? 1 : tokens[i].end / match[0].length))
      }
    }
      this.invalidateLayout()
      return
    }
    this.wordNorms = []
    this.wordStarts = []
    this.wordEnds = []
    this.cumWeights = []
    // Same tokenization as normalizeWords — each whitespace run splits into
    // CJK singles + runs — plus source offsets and pacing weights. Offsets
    // stay exact: normalization (case/strip/fold) never crosses a piece
    // boundary, so each piece maps back to its own slice of the token.
    for (const match of this.text.matchAll(/\S+/gu)) {
      const token = match[0]
      const tokenStart = match.index!
      let run = ""
      let runStart = 0
      let offset = 0
      const push = (piece: string, pieceOffset: number) => {
        const norm = normalizeWord(piece)
        if (!norm) return
        this.wordNorms.push(norm)
        this.wordStarts.push(tokenStart + pieceOffset)
        this.wordEnds.push(tokenStart + pieceOffset + piece.length)
        // A single CJK character reads in roughly half an English word's
        // time (Chinese averages ~2 chars per word) — without this, "words
        // per minute" would run about 2x too slow on Chinese scripts.
        const w = norm.length === 1 && isCJKCharacter(norm) ? CJK_TOKEN_WEIGHT : 1
        this.cumWeights.push((this.cumWeights.length > 0 ? this.cumWeights[this.cumWeights.length - 1] : 0) + w)
      }
      for (const ch of token) {
        if (isCJKCharacter(ch)) {
          if (run) {
            push(run, runStart)
            run = ""
          }
          push(ch, offset)
        } else {
          if (!run) runStart = offset
          run += ch
        }
        offset += ch.length
      }
      if (run) push(run, runStart)
    }
    this.scriptLineStarts = []
    for (let i = 1; i < this.wordNorms.length; i++) {
      if (this.text.slice(this.wordEnds[i - 1], this.wordStarts[i]).includes("\n")) this.scriptLineStarts.push(i)
    }
    this.invalidateLayout()
  }

  invalidateLayout(): void {
    this.lineStarts = [0]
  }
  setLines(lines: number): void {
    this.numberOfLines = Math.max(1, lines)
  }

  /** These boundaries come from a render result, never from app font tables. */
  acceptLayout(sourceStart: number, result: RenderTextLayout): void {
    this.lineStarts = [
      ...this.lineStarts.filter((start) => start < sourceStart),
      ...result.lineStarts.map((start) => sourceStart + start),
    ]
    if (!this.lineStarts.length) this.lineStarts = [0]
    this.numberOfLines = Math.max(1, result.capacity)
  }

  get viewportLines(): number {
    return this.numberOfLines
  }
  get totalWords(): number {
    return this.wordNorms.length
  }
  get totalLines(): number {
    return this.lineStarts.length
  }
  get maxTopLine(): number {
    return Math.max(0, this.totalLines - this.numberOfLines)
  }
  sourceStartForLine(line: number): number {
    return this.lineStarts[Math.max(0, Math.min(line, this.totalLines - 1))] ?? 0
  }
  textFrom(sourceStart: number): string {
    return this.text.slice(sourceStart)
  }

  lineForWord(word: number): number {
    if (this.japanese) {
    const index = Math.min(Math.floor(word), this.totalWords - 1)
    const start = this.wordStarts[index] ?? 0
    const fraction = word >= this.totalWords ? 1 : word - Math.floor(word)
    const offset = start + (this.splitWords[index] ? Math.round(fraction * (this.wordEnds[index] - start)) : 0)
    let line = 0
    while (line + 1 < this.lineStarts.length && this.lineStarts[line + 1] <= offset) line++
    return line
      }
    const offset = this.wordStarts[Math.min(word, this.totalWords - 1)] ?? 0
    let line = 0
    while (line + 1 < this.lineStarts.length && this.lineStarts[line + 1] <= offset) line++
    return line
  }
  topLineForWord(word: number): number {
    return Math.min(this.lineForWord(word), this.maxTopLine)
  }
  firstWordOfLine(line: number): number {
    if (this.japanese) {
    const start = this.sourceStartForLine(line)
    const word = this.wordEnds.findIndex((end) => end > start)
    if (word < 0) return this.totalWords
    return (
      word +
      (this.splitWords[word]
        ? Math.max(0, start - this.wordStarts[word]) / (this.wordEnds[word] - this.wordStarts[word])
        : 0)
    )
      }
    const start = this.sourceStartForLine(line)
    const word = this.wordEnds.findIndex((end) => end > start)
    return word < 0 ? this.totalWords : word
  }
  /** Total pacing weight — what "words per minute" actually divides into. */
  get totalWeight(): number {
    return this.cumWeights.length > 0 ? this.cumWeights[this.cumWeights.length - 1] : 0
  }
  /** Pacing weight of all tokens BEFORE `wordIndex` — the read portion. */
  weightBefore(wordIndex: number): number {
    if (this.japanese) return Math.max(0, Math.min(wordIndex, this.totalWords))
    if (this.cumWeights.length === 0 || wordIndex <= 0) return 0
    return this.cumWeights[Math.min(wordIndex, this.cumWeights.length) - 1]
  }

  /**
   * Cursor position after `weight` words' worth of pacing — the count of
   * tokens fully covered by that weight. Inverse of weightBefore, used by
   * the WPM driver to convert elapsed time into a cursor. For all-Latin
   * scripts every weight is 1, so this is exactly `min(floor(weight), n)`
   * plus exact-integer boundaries — identical to the old token arithmetic.
   */
  wordForWeight(weight: number): number {
    const n = this.cumWeights.length
    if (n === 0 || weight <= 0) return 0
    if (weight >= this.cumWeights[n - 1]) return n
    // First index with cumWeights[i] > weight.
    let lo = 0
    let hi = n - 1
    while (lo < hi) {
      const mid = (lo + hi) >> 1
      if (this.cumWeights[mid] > weight) hi = mid
      else lo = mid + 1
    }
    return lo
  }

  /** Convert a 0–100 scrub fraction to a word cursor. */
  wordForPercent(percent: number): number {
    if (this.japanese) {
    const position = (Math.max(0, Math.min(100, percent)) / 100) * this.totalWords
    return this.splitWords[Math.floor(position)] ? position : Math.round(position)
      }
    if (this.totalWords === 0) return 0
    const p = Math.max(0, Math.min(100, percent)) / 100
    return this.wordForWeight(Math.round(p * this.totalWeight))
  }

  /** Read progress (0–100) for a cursor. */
  progressForWord(wordIndex: number): number {
    if (this.totalWeight === 0) return 0
    return Math.max(0, Math.min(100, Math.round((this.weightBefore(wordIndex) / this.totalWeight) * 100)))
  }

  // ── Voice following ────────────────────────────────────────────────────────

  /**
   * Anchor recently-spoken words against the upcoming script and return the
   * new cursor. Speech can only advance from a nearby coherent run.
   *
   * `probe` is the full current utterance (already normalized), optionally
   * preceded by recent final-token context. Do not truncate long utterances:
   * their matching start, rather than their end, must be near the cursor.
   *
   * Han tokens match when they share a toneless Mandarin reading, so a
   * recognizer homophone (人 for the scripted 仁) counts as the script.
   *
   * A suffix must cover at least 80% of the probe and two pacing words
   * (two Latin tokens or four Han characters). Each skipped token needs an
   * extra pacing word of evidence, with at most four skipped tokens.
   * Equal runs prefer the earliest occurrence, including recently read text,
   * so repeating an utterance does not consume its next script occurrence.
   *
   * A line the recognizer cannot follow (a name, wordplay) must not strand
   * the cursor: a run that reaches the start of the next script line and
   * carries at least four pacing words from it moves there, whatever the
   * probe coverage. There is no backward recovery and no search past the
   * next line.
   */
  matchSpoken(probe: readonly string[], cursor: number): number {
    if (this.japanese) return this.matchJapaneseSpoken(probe, cursor)
    if (probe.length === 0 || this.totalWords === 0) return cursor

    const MAX_SKIP = 4
    const NEXT_LINE_EVIDENCE = 4
    const nextLine = this.scriptLineStarts.find((lineStart) => lineStart > cursor)
    const start = Math.max(0, cursor - probe.length - MAX_SKIP)
    const end = Math.min(this.totalWords, (nextLine ?? cursor) + probe.length + MAX_SKIP)

    let bestPos = -1
    let bestScore = 0
    for (let i = start; i < end; i++) {
      let score = 0
      let pi = probe.length - 1
      let si = i
      while (pi >= 0 && si >= 0 && soundsAlike(probe[pi], this.wordNorms[si])) {
        score++
        pi--
        si--
      }
      const runStart = i + 1 - score
      const weight = this.weightBefore(i + 1) - this.weightBefore(runStart)
      const skipped = Math.max(0, runStart - cursor)
      const nearby = score >= Math.ceil(probe.length * 0.8) && weight >= 2 + skipped && skipped <= MAX_SKIP
      const opensNextLine = nextLine !== undefined && runStart <= nextLine && nextLine <= i &&
        this.weightBefore(i + 1) - this.weightBefore(nextLine) >= NEXT_LINE_EVIDENCE
      if (!nearby && !opensNextLine) continue
      if (score > bestScore) {
        bestScore = score
        bestPos = i
      }
    }

    if (bestPos < 0) return cursor
    return Math.max(cursor, bestPos + 1)
  }

  private matchJapaneseSpoken(probe: readonly string[], cursor: number): number {
    if (probe.length === 0 || this.totalWords === 0) return cursor

    const AHEAD = 60 // how far ahead we'll let a jump land (skipped a paragraph)
    const BACK = 4 // tolerate a touch of backward drift from interim noise
    const MAX_RUN = 6 // cap the backward-match run we score
    const japaneseProbe = probe.some((word) =>
      /[\p{Script_Extensions=Han}\p{Script_Extensions=Hiragana}\p{Script_Extensions=Katakana}]/u.test(word),
    )
    // A delayed Japanese update may cover far more than 60 character anchors.
    // Bound recovery to 600 anchors and require the full six-token suffix for
    // jumps outside the normal window; short common suffixes cannot recover.
    const recoveryAhead = japaneseProbe ? 600 : AHEAD

    // Find the next speech anchor in logarithmic time, including fractional
    // positions inside Japanese source words.
    let low = 0
    let high = this.speechPositions.length
    while (low < high) {
      const mid = Math.floor((low + high) / 2)
      if (this.speechPositions[mid] <= cursor) low = mid + 1
      else high = mid
    }
    const start = Math.max(0, low - BACK)
    const end = Math.min(this.speechNorms.length, low + recoveryAhead)

    let bestPos = -1
    let bestScore = 0
    for (let i = start; i < end; i++) {
      let score = 0
      let pi = probe.length - 1
      let si = i
      while (pi >= 0 && si >= 0 && probe[pi] === this.speechNorms[si]) {
        score++
        pi--
        si--
        if (score >= MAX_RUN) break
      }
      if (i >= low + AHEAD && score < MAX_RUN) continue
      if (score > bestScore) {
        bestScore = score
        bestPos = i
      } else if (score === bestScore && score > 0 && bestPos >= 0) {
        // Tie: prefer the match nearest the current cursor so a repeated phrase
        // later in the script doesn't yank us forward.
        if (Math.abs(i - low) < Math.abs(bestPos - low)) bestPos = i
      }
    }

    if (bestPos < 0) return cursor
    // Two Japanese characters can be a common suffix rather than evidence that
    // the reader reached another sentence. Require three when available.
    const needed = Math.min(probe.length, japaneseProbe ? 3 : 2)
    if (bestScore < needed) return cursor

    const candidate = this.speechPositions[bestPos]
    if (candidate <= cursor) return cursor
    // A lone single-word match is weak evidence — only honor it close to home.
    if (bestScore === 1 && bestPos + 1 > low + 8) return cursor
    return Math.min(candidate, this.totalWords)
  }
}

