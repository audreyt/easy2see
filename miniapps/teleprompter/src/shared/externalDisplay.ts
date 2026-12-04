import type {Presentation, PresentationCue} from "./presentation"
import type {PlaybackState} from "./types"

/** The host forwards this whole frame, including after a delayed projector load. */
export interface ExternalDisplayFrame {
  readonly slideIdx: number
  readonly lockedClause: number
  readonly zh: string
  readonly biasWindowPhrases: readonly string[]
  readonly asrState: "listening" | "paused"
  readonly image: string
  readonly label: string
  readonly caption: string
}

export function externalDisplayFrame(presentation: Presentation, cue: PresentationCue | null, state: PlaybackState): ExternalDisplayFrame {
  const index = presentation.ranges.findIndex((range) => range.cue === cue)
  const slide = cue ? presentation.slides[cue.slide] : null
  return {
    slideIdx: cue?.slide ?? presentation.ranges[0]?.cue.slide ?? 0,
    lockedClause: index,
    zh: cue?.zh ?? "",
    biasWindowPhrases: presentation.ranges.slice(Math.max(0, index), Math.max(0, index) + 2).map((range) => range.cue.zh),
    asrState: state === "playing" ? "listening" : "paused",
    image: slide?.image ?? "",
    label: slide?.label ?? "",
    caption: cue?.en ?? "",
  }
}

type ExternalDisplayCommand =
  | {readonly action: "play" | "pause" | "exit" | "failed"}
  | {readonly action: "seek"; readonly word: number}

/** Parse native reverse events at the boundary; transport remains background-owned. */
export function externalDisplayCommand(detail: unknown, presentation: Presentation, frame: ExternalDisplayFrame): ExternalDisplayCommand | null {
  if (typeof detail !== "object" || detail === null || !("action" in detail)) return null
  switch (detail.action) {
    case "exit":
    case "failed":
      return {action: detail.action}
    case "deckToggleListen":
      return {action: frame.asrState === "listening" ? "pause" : "play"}
    case "deckStep":
    case "deckSetSlide": {
      if (!("index" in detail) || typeof detail.index !== "number" || !Number.isInteger(detail.index)) return null
      const slide = detail.action === "deckStep" ? frame.slideIdx + detail.index : detail.index
      const range = presentation.ranges.find((candidate) => candidate.cue.slide === slide)
      return range ? {action: "seek", word: range.start + 1} : null
    }
    default:
      return null
  }
}
