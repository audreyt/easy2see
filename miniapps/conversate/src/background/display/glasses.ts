/**
 * glasses.ts — the 576×288 G2 lens renderer (design §4).
 *
 * Modes:
 *   - auto pop-up ON : a new cue renders immediately as `KIND · title` + body,
 *                      auto-dismissed after the cue duration (default 8 s).
 *   - auto pop-up OFF: only `● N new cue` shows; single_tap expands the latest.
 *   - live line      : optional bottom line with the last transcript final
 *                      (or its translation when translation is on).
 *   - swipe_up/down  : page through the session's cues (pinned — no dismiss).
 *   - double_tap     : ends the session (handled by the controller, which
 *                      subscribes onTouch and calls display gestures here).
 *
 * Rendering is replace-the-frame via session.display.render, and every
 * element is a plain `text` element so the G2 draws it in its FIRMWARE font
 * (no phone-side rasterizing, no bitmap tiles). The host wraps and fits text
 * with the calibrated G2 metrics (40px rows, 4px container padding, CJK 20px),
 * so this file only places boxes on that 40px row grid and passes
 * `maxLines`; it does not pre-wrap. The one exception is Tibetan: the G2
 * firmware has no Tibetan glyphs, so the host driver reroutes any text
 * element containing U+0F00–0FFF to its bitmap renderer. That fallback lives
 * host-side on purpose; nothing here needs to change for it.
 *
 * Element ids and boxes are fixed for a given live-line setting: a changed
 * id set or box forces a G2 page rebuild (flicker), while a text-only change
 * updates the firmware container in place. Unused slots carry "" while
 * anything is on screen; a frame with nothing to show is render([]).
 */

import type {Cue, TranscriptFinal} from "../../shared/types"

export interface GlassesRenderElement {
  type: "text"
  id: string
  box: {x: number; y: number; w: number; h: number}
  text: string
  style: {maxLines: number; overflow?: "clip" | "ellipsis"; breakMode?: "word" | "character"}
}

export type GlassesRender = (elements: GlassesRenderElement[]) => void

export interface GlassesDisplayOptions {
  width?: number
  height?: number
  /** Cue auto-dismiss ms. Default 8000. */
  cueDurationMs?: number
  /** Show the live transcript line. */
  liveLine?: boolean
  /** Auto pop-up new cues. */
  autoPopup?: boolean
  now?: () => number
  defer?: (fn: () => void, ms: number) => void
}

const KIND_LABEL: Record<Cue["kind"], string> = {
  concept: "CONCEPT",
  bio: "BIO",
  answer: "ANSWER",
  suggestion: "SUGGESTION",
}

/** One G2 firmware text row: the host fits floor(h / 40) lines in a box. */
export const LENS_ROW_PX = 40
const MARGIN_X = 8

export class GlassesDisplay {
  private readonly width: number
  private readonly height: number
  private readonly now: () => number
  private readonly defer: (fn: () => void, ms: number) => void

  private cues: Cue[] = []
  private pageIndex = -1 // -1 = "latest"
  private pendingCount = 0
  private cueVisible = false
  private pinned = false
  private liveText = ""
  private dismissArmed = false

  autoPopup: boolean
  liveLine: boolean
  cueDurationMs: number

  constructor(
    private readonly render: GlassesRender,
    options: GlassesDisplayOptions = {},
  ) {
    this.width = options.width ?? 576
    this.height = options.height ?? 288
    this.now = options.now ?? Date.now
    this.defer = options.defer ?? ((fn, ms) => setTimeout(fn, ms))
    this.autoPopup = options.autoPopup ?? true
    this.liveLine = options.liveLine ?? false
    this.cueDurationMs = options.cueDurationMs ?? 8_000
  }

  /** Whole firmware rows on the lens (7 on the G2's 288px). */
  private get rows(): number {
    return Math.max(1, Math.floor(this.height / LENS_ROW_PX))
  }

  /** Rows left for the cue body: header and language note take one each, the live line one. */
  private get bodyLines(): number {
    return Math.max(1, this.rows - 2 - (this.liveLine ? 1 : 0))
  }

  /** A new cue arrived from the LLM. */
  addCue(cue: Cue): void {
    this.cues.push(cue)
    if (this.autoPopup) {
      this.pageIndex = this.cues.length - 1
      this.showCue()
    } else {
      this.pendingCount += 1
      this.renderFrame()
    }
  }

  /** Update the live transcript line (last final or its translation). */
  setLiveLine(final: TranscriptFinal | null): void {
    this.liveText = final ? (final.translation ?? final.text) : ""
    if (!this.cueVisible) this.renderFrame()
  }

  /** single_tap: expand the newest pending cue, or re-show the last cue. */
  tap(): void {
    if (this.pendingCount > 0 || this.cues.length > 0) {
      this.pendingCount = 0
      this.pageIndex = this.cues.length - 1
      this.showCue()
    }
  }

  /** swipe_up: page to an older cue (pinned). */
  pageBack(): void {
    if (this.cues.length === 0) return
    const idx = this.pageIndex < 0 ? this.cues.length - 1 : this.pageIndex
    this.pageIndex = Math.max(0, idx - 1)
    this.pin()
  }

  /** swipe_down: page to a newer cue (pinned). */
  pageForward(): void {
    if (this.cues.length === 0) return
    const idx = this.pageIndex < 0 ? this.cues.length - 1 : this.pageIndex
    this.pageIndex = Math.min(this.cues.length - 1, idx + 1)
    this.pin()
  }

  /** Clear the lens (session end / pause). */
  clear(): void {
    this.cueVisible = false
    this.pinned = false
    this.pendingCount = 0
    this.render([])
  }

  /** Number of cues held (for tests/snapshots). */
  get cueCount(): number {
    return this.cues.length
  }

  // ── internals ──────────────────────────────────────────────────────────

  private pin(): void {
    this.pinned = true
    this.cueVisible = true
    this.renderFrame()
  }

  private showCue(): void {
    this.cueVisible = true
    this.pinned = false
    this.renderFrame()
    if (!this.dismissArmed) {
      this.dismissArmed = true
      this.defer(() => {
        this.dismissArmed = false
        if (this.cueVisible && !this.pinned) {
          this.cueVisible = false
          this.renderFrame()
        }
      }, this.cueDurationMs)
    }
  }

  private slot(id: string, row: number, rows: number, text: string, style: GlassesRenderElement["style"]) {
    return {
      type: "text" as const,
      id,
      box: {x: MARGIN_X, y: row * LENS_ROW_PX, w: this.width - 2 * MARGIN_X, h: rows * LENS_ROW_PX},
      text,
      style,
    }
  }

  private renderFrame(): void {
    let header = ""
    let body = ""
    let note = ""

    if (this.cueVisible && this.cues.length > 0) {
      const idx = this.pageIndex < 0 ? this.cues.length - 1 : this.pageIndex
      const cue = this.cues[idx]
      // The language note shows on its own row, so the header needs no marker
      // glyph (a symbol like ⓘ may be missing from the firmware font).
      header =
        `${KIND_LABEL[cue.kind]} · ${cue.title}` +
        (this.pinned && this.cues.length > 1 ? `  (${idx + 1}/${this.cues.length})` : "")
      body = cue.body
      note = cue.languageNote ?? ""
    } else if (this.pendingCount > 0) {
      header = `● ${this.pendingCount} new cue${this.pendingCount > 1 ? "s" : ""}`
    }

    // Nothing to show: hand the lens back exactly as clear() does.
    if (!header && !body && !note && !(this.liveLine && this.liveText)) {
      this.render([])
      return
    }

    const bodyLines = this.bodyLines
    const els: GlassesRenderElement[] = [
      this.slot("conversate-header", 0, 1, header, {maxLines: 1, overflow: "ellipsis"}),
      this.slot("conversate-body", 1, bodyLines, body, {maxLines: bodyLines, overflow: "ellipsis", breakMode: "word"}),
      this.slot("conversate-note", 1 + bodyLines, 1, note, {maxLines: 1, overflow: "ellipsis"}),
    ]
    if (this.liveLine) {
      els.push(
        this.slot("conversate-live", this.rows - 1, 1, this.liveText, {maxLines: 1, overflow: "ellipsis"}),
      )
    }

    this.render(els)
  }
}
