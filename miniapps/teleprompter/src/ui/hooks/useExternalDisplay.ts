import {useCallback, useEffect, useMemo, useRef, useState} from "react"
import {externalDisplayCommand, externalDisplayFrame} from "../../shared/externalDisplay"
import {presentationCue} from "../../shared/presentation"
import type {Presentation} from "../../shared/presentation"
import type {useTeleprompter} from "./useTeleprompter"

declare global {
  interface Window {
    easy2seeDuoStage?: boolean
  }
}

type StageMessage =
  | {readonly type: "duoStage"; readonly action: "openDeck"; readonly deckHtmlFile: "projector.html"; readonly title: string;
    readonly cuesJson: string; readonly state: string; readonly deckMode: "kami"; readonly studioScriptJson: null}
  | {readonly type: "duoStage"; readonly action: "updateDeckState"; readonly state: string}
  | {readonly type: "duoStage"; readonly action: "close"}

function post(message: StageMessage) {
  window.ReactNativeWebView?.postMessage(JSON.stringify(message))
}

export function useExternalDisplay(presentation: Presentation | null, playback: ReturnType<typeof useTeleprompter>) {
  const {settings, status, pause, setAutoRestart} = playback
  const supported = window.easy2seeDuoStage === true && typeof window.ReactNativeWebView?.postMessage === "function"
  const ready = Boolean(presentation?.totalWords && settings?.script === presentation.script &&
    status && status.totalWords === presentation.totalWords)
  const cue = presentation ? presentationCue(presentation, settings?.script ?? "", status) : null
  const frame = useMemo(() => presentation ? externalDisplayFrame(presentation, cue, status?.state ?? "idle") : null,
    [presentation, cue, status?.state])
  const stateJson = useMemo(() => frame ? JSON.stringify(frame) : "", [frame])
  const [active, setActive] = useState(false)
  const [error, setError] = useState("")
  const activeRef = useRef(false)
  const lastState = useRef("")

  // Replacing or editing the program ends the native session it belonged to.
  useEffect(() => {
    setActive(false)
    setError("")
    return () => {
      if (!activeRef.current) return
      activeRef.current = false
      pause()
      post({type: "duoStage", action: "close"})
    }
  }, [presentation, ready, pause])

  useEffect(() => {
    if (!active || !frame || stateJson === lastState.current) return
    lastState.current = stateJson
    post({type: "duoStage", action: "updateDeckState", state: stateJson})
  }, [active, frame, stateJson])

  useEffect(() => {
    const receive = (event: Event) => {
      if (!activeRef.current || !presentation || !frame || !(event instanceof CustomEvent)) return
      const command = externalDisplayCommand(event.detail, presentation, frame)
      if (!command) return
      switch (command.action) {
        case "play":
          mentra.send("tp:play", {followVoice: true})
          return
        case "pause":
          pause()
          return
        case "seek":
          mentra.send("tp:seek", {word: command.word})
          return
        case "failed":
        case "exit":
          setError(command.action === "failed" ? "Could not open the external display. Try again or use audience presentation." : "")
          activeRef.current = false
          setActive(false)
          pause()
          return
      }
    }
    window.addEventListener("duo-command", receive)
    return () => window.removeEventListener("duo-command", receive)
  }, [presentation, frame, pause])

  const open = useCallback(() => {
    if (!supported || !ready || !presentation || !frame || activeRef.current) return
    pause()
    setAutoRestart(false)
    setError("")
    activeRef.current = true
    lastState.current = stateJson
    setActive(true)
    post({
      type: "duoStage", action: "openDeck", deckHtmlFile: "projector.html", title: presentation.title,
      cuesJson: JSON.stringify(presentation.ranges.map(({cue: current, start}) => ({...current, word: start}))),
      state: JSON.stringify({...frame, asrState: "paused"}), deckMode: "kami", studioScriptJson: null,
    })
  }, [supported, ready, presentation, frame, stateJson, pause, setAutoRestart])

  return {supported, active, error, open}
}
