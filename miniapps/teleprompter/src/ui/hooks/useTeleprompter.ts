import {useCallback, useEffect, useRef, useState} from "react"

import type {LineWidth, PlaybackStatus, RecordingNotice, TeleprompterSettings, TeleprompterSnapshot} from "../../shared/types"

export type {LineWidth, PlaybackStatus, RecordingNotice, TeleprompterSettings} from "../../shared/types"

/**
 * useTeleprompter — single hook over the background channel bus.
 *
 * Holds the mirrored settings + live playback status, and exposes typed
 * actions that broadcast commands to the background controller (the source of
 * truth). Settings writes update local state optimistically; the background
 * echoes a `tp:settings-update` for confirmation.
 *
 * Channels consumed:
 *   tp:snapshot         -> seed settings + status on WebView open
 *   tp:status           -> live playback status (state, position, preview)
 *   tp:settings-update  -> settings echo after a persisted change
 */
export function useTeleprompter() {
  const [settings, setSettings] = useState<TeleprompterSettings | null>(null)
  const [status, setStatus] = useState<PlaybackStatus | null>(null)
  const [recording, setRecording] = useState<RecordingNotice | null>(null)
  const [connected, setConnected] = useState(false)
  const mountedRef = useRef(true)
  // Presentation imports wait for a post-reset snapshot. Neither optimistic
  // settings nor a status from the previous script may arm the audience view.
  const loadingScriptRef = useRef<string | null>(null)

  useEffect(() => {
    mountedRef.current = true
    const offs: Array<() => void> = []
    const on = mentra.on as (c: string, cb: (p: unknown) => void) => () => void

    offs.push(
      on("tp:snapshot", (payload) => {
        if (!mountedRef.current) return
        const snap = payload as TeleprompterSnapshot
        if (loadingScriptRef.current !== null) {
          if (snap.settings.script !== loadingScriptRef.current || snap.status.wordIndex !== 0 ||
            snap.status.state === "playing") return
          loadingScriptRef.current = null
        }
        setSettings(snap.settings)
        setStatus(snap.status)
        setConnected(true)
      }),
    )

    offs.push(
      on("tp:status", (payload) => {
        if (!mountedRef.current) return
        if (loadingScriptRef.current !== null) return
        setStatus(payload as PlaybackStatus)
        setConnected(true)
      }),
    )

    offs.push(
      on("tp:settings-update", (payload) => {
        if (!mountedRef.current) return
        const next = payload as TeleprompterSettings
        if (loadingScriptRef.current !== null && next.script !== loadingScriptRef.current) return
        setSettings(next)
      }),
    )

    offs.push(
      on("tp:recording", (payload) => {
        if (!mountedRef.current) return
        setRecording(payload as RecordingNotice)
      }),
    )

    mentra.send("tp:request-snapshot", {})

    return () => {
      mountedRef.current = false
      for (const off of offs) off()
    }
  }, [])

  // ── Settings writes (optimistic) ─────────────────────────────────────────
  const patchSettings = useCallback((patch: Partial<TeleprompterSettings>) => {
    setSettings((prev) => (prev ? {...prev, ...patch} : prev))
  }, [])

  const setScript = useCallback(
    (script: string, voiceLocale?: "zh-TW") => {
      patchSettings({script})
      mentra.send("tp:set-script", {script, ...(voiceLocale ? {voiceLocale} : {})})
    },
    [patchSettings],
  )
  const loadPresentationScript = useCallback(
    (script: string) => {
      loadingScriptRef.current = script
      setStatus(null)
      patchSettings({script})
      mentra.send("tp:pause", {})
      mentra.send("tp:set-script", {script, voiceLocale: "zh-TW"})
      // set-script intentionally no-ops when unchanged; import always resets.
      mentra.send("tp:restart", {})
      mentra.send("tp:request-snapshot", {})
    },
    [patchSettings],
  )
  const setWpm = useCallback(
    (wpm: number) => {
      patchSettings({wpm})
      mentra.send("tp:set-wpm", {wpm})
    },
    [patchSettings],
  )
  const setLines = useCallback(
    (lines: number) => {
      patchSettings({numberOfLines: lines})
      mentra.send("tp:set-lines", {lines})
    },
    [patchSettings],
  )
  const setWidth = useCallback(
    (width: LineWidth) => {
      patchSettings({lineWidth: width})
      mentra.send("tp:set-width", {width})
    },
    [patchSettings],
  )
  const setVoiceFollow = useCallback(
    (enabled: boolean) => {
      patchSettings({voiceFollow: enabled})
      mentra.send("tp:set-voice-follow", {enabled})
    },
    [patchSettings],
  )
  const setAutoRestart = useCallback(
    (enabled: boolean) => {
      patchSettings({autoRestart: enabled})
      mentra.send("tp:set-auto-restart", {enabled})
    },
    [patchSettings],
  )
  const setShowTimecode = useCallback(
    (enabled: boolean) => {
      patchSettings({showTimecode: enabled})
      mentra.send("tp:set-show-timecode", {enabled})
    },
    [patchSettings],
  )
  const setSaveRecording = useCallback(
    (enabled: boolean) => {
      patchSettings({saveRecording: enabled})
      mentra.send("tp:set-save-recording", {enabled})
    },
    [patchSettings],
  )

  // ── Transport ──────────────────────────────────────────────────────────
  const play = useCallback(() => mentra.send("tp:play", {}), [])
  const pause = useCallback(() => mentra.send("tp:pause", {}), [])
  const restart = useCallback(() => mentra.send("tp:restart", {}), [])
  const seek = useCallback((percent: number) => mentra.send("tp:seek", {percent}), [])
  const nudge = useCallback((lines: number) => mentra.send("tp:nudge", {lines}), [])

  return {
    settings,
    status,
    recording,
    connected,
    setScript,
    loadPresentationScript,
    setWpm,
    setLines,
    setWidth,
    setVoiceFollow,
    setAutoRestart,
    setShowTimecode,
    setSaveRecording,
    play,
    pause,
    restart,
    seek,
    nudge,
  }
}

