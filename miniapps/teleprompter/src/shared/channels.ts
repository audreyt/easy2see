/**
 * Typed channel registry — the single source of truth for every name that
 * flows between this miniapp's background JSContext and its UI WebView. Both
 * halves import this file at build time; the bundler inlines the declarations
 * so there's no runtime cross-boundary I/O.
 *
 * All channels here are broadcast (`mentra.send` / `session.ui.on` /
 * `session.ui.send`); the teleprompter UI never needs request/response RPC.
 */

import type {LineWidth, PlaybackStatus, RecordingNotice, TeleprompterSettings, TeleprompterSnapshot} from "./types"

export interface Channels {
  // ── background → UI ────────────────────────────────────────────────────

  /** Full hydration snapshot, sent on every session.ui.onOpen. */
  "tp:snapshot": TeleprompterSnapshot
  /** Live playback status (state, position, visible lines, progress). */
  "tp:status": PlaybackStatus
  /** Settings update echo (after a persisted change). */
  "tp:settings-update": TeleprompterSettings
  /** Recording lifecycle notice (recording / saved / error). */
  "tp:recording": RecordingNotice

  // ── UI → background ────────────────────────────────────────────────────

  /** Replace the script text. Resets playback to the top. */
  "tp:set-script": {script: string; voiceLocale?: "zh-TW"}
  "tp:set-wpm": {wpm: number}
  "tp:set-lines": {lines: number}
  "tp:set-width": {width: LineWidth}
  "tp:set-voice-follow": {enabled: boolean}
  "tp:set-auto-restart": {enabled: boolean}
  "tp:set-show-timecode": {enabled: boolean}
  "tp:set-save-recording": {enabled: boolean}

  /** Transport controls. followVoice (Stage) turns AI Scroll on before playing. */
  "tp:play": {manualOnly?: boolean; followVoice?: boolean}
  "tp:pause": Record<string, never>
  "tp:restart": Record<string, never>
  /** Seek by percentage (0–100) or to a cue's exact script position. */
  "tp:seek": {percent: number} | {word: number}
  /** An explicit operator selection, in script tokens rather than weighted time. */
  "tp:resume-at": {word: number; manualOnly?: boolean; followVoice?: boolean}
  /** Manual line nudge (+1 / -1 …) without changing play state. */
  "tp:nudge": {lines: number}

  /** Explicit hydration request after the WebView has registered listeners. */
  "tp:request-snapshot": Record<string, never>
}

declare global {
  // eslint-disable-next-line no-var
  var mentra: import("@mentra/miniapp/ui").MentraTyped<Channels>
}

