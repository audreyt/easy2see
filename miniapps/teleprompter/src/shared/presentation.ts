import {ScriptEngine} from "../background/core/ScriptEngine"
import type {PlaybackStatus} from "./types"

export interface PresentationSlide {
  readonly image: string
  readonly label: string
}

export interface PresentationCue {
  readonly zh: string
  readonly en: string
  readonly slide: number
}

export interface Presentation {
  readonly format: "easy2see-presentation-v1"
  readonly title: string
  readonly slides: readonly PresentationSlide[]
  readonly cues: readonly PresentationCue[]
  readonly script: string
  readonly totalWords: number
  readonly ranges: readonly {readonly cue: PresentationCue; readonly start: number; readonly end: number}[]
}

type ImportResult = {readonly ok: true; readonly presentation: Presentation} | {readonly ok: false; readonly error: string}

function record(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value)
}

function keys(value: Record<string, unknown>, expected: readonly string[]): boolean {
  return Object.keys(value).length === expected.length && expected.every((key) => Object.prototype.hasOwnProperty.call(value, key))
}

/** Raster data URLs only: no URLs, SVG, HTML, scripts, or external resources. */
export function isPresentationImage(value: string): boolean {
  const match = /^data:image\/(png|jpeg|webp);base64,([A-Za-z0-9+/]+={0,2})$/.exec(value)
  if (!match || match[2].length % 4 !== 0) return false
  const header = atob(match[2].slice(0, 16))
  switch (match[1]) {
    case "png":
      return header.startsWith("\x89PNG\r\n\x1a\n")
    case "jpeg":
      return header.startsWith("\xff\xd8\xff")
    case "webp":
      return header.startsWith("RIFF") && header.slice(8, 12) === "WEBP"
    default:
      return false
  }
}

/** Parse the exact data-only wire format before touching the current script. */
export function parsePresentation(text: string): ImportResult {
  let value: unknown
  try {
    value = JSON.parse(text)
  } catch (error) {
    if (!(error instanceof SyntaxError)) throw error
    return {ok: false, error: "Choose a valid presentation JSON file."}
  }
  if (
    !record(value) || !keys(value, ["format", "title", "slides", "cues"]) ||
    value.format !== "easy2see-presentation-v1" || typeof value.title !== "string" ||
    !Array.isArray(value.slides) || !value.slides.length || !Array.isArray(value.cues) || !value.cues.length
  ) {
    return {ok: false, error: "Expected easy2see-presentation-v1 with a title, slides, and cues."}
  }
  const slides: PresentationSlide[] = []
  for (const slide of value.slides) {
    if (!record(slide) || !keys(slide, ["image", "label"]) ||
      typeof slide.image !== "string" || typeof slide.label !== "string" || !isPresentationImage(slide.image)) {
      return {ok: false, error: "Each slide needs a label and an embedded base64 PNG, JPEG, or WebP image."}
    }
    slides.push({image: slide.image, label: slide.label})
  }
  const cues: PresentationCue[] = []
  for (const cue of value.cues) {
    if (!record(cue) || !keys(cue, ["zh", "en", "slide"]) ||
      typeof cue.zh !== "string" || typeof cue.en !== "string" ||
      typeof cue.slide !== "number" || !Number.isInteger(cue.slide) || cue.slide < 0 || cue.slide >= slides.length) {
      return {ok: false, error: "Each cue needs zh, en, and a valid zero-based slide number."}
    }
    cues.push({zh: cue.zh, en: cue.en, slide: cue.slide})
  }
  // Use the actual engine, not normalizeWords or whitespace counts: punctuation
  // adjacent to CJK can change token boundaries in the source-offset tokenizer.
  const engine = new ScriptEngine({numberOfLines: 1})
  const ranges: Array<{cue: PresentationCue; start: number; end: number}> = []
  let totalWords = 0
  for (const cue of cues) {
    engine.setScript(cue.zh)
    const end = totalWords + engine.totalWords
    if (end > totalWords) ranges.push({cue, start: totalWords, end})
    totalWords = end
  }
  return {
    ok: true,
    presentation: {
      format: value.format, title: value.title, slides, cues, ranges, totalWords,
      script: cues.filter((cue) => cue.zh.trim()).map((cue) => cue.zh).join("\n"),
    },
  }
}

/** wordIndex is the NEXT expected token; zero has no spoken cue yet. */
export function presentationCue(
  presentation: Presentation,
  script: string,
  status: Pick<PlaybackStatus, "wordIndex" | "state" | "totalWords"> | null,
): PresentationCue | null {
  if (!status || script !== presentation.script || status.totalWords !== presentation.totalWords ||
    status.state === "idle" ||
    !Number.isInteger(status.wordIndex) || status.wordIndex <= 0 || status.wordIndex > presentation.totalWords) return null
  const spoken = status.wordIndex - 1
  return presentation.ranges.find((range) => spoken >= range.start && spoken < range.end)?.cue ?? null
}

