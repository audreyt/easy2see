import {useCallback, useEffect, useRef, useState} from "react"
import {sottoOnly} from "../../shared/release"

import {
  type GeminiSpokenOutputStatus,
  parseGeminiSpokenOutputStatus,
} from "../lib/spokenOutput"

export type {GeminiSpokenOutputStatus} from "../lib/spokenOutput"

function postGeminiSpokenOutputMessage(payload: Record<string, unknown>): boolean {
  try {
    const bridge = window.ReactNativeWebView
    if (typeof bridge?.postMessage === "function") {
      bridge.postMessage(JSON.stringify(payload))
      return true
    }
  } catch {
    return false
  }
  return false
}

export function useGeminiSpokenOutput() {
  const [status, setStatus] = useState<GeminiSpokenOutputStatus>({supported: false, enabled: false})
  const [saving, setSaving] = useState(false)
  const saveTimerRef = useRef<number | null>(null)
  const pendingMutationRef = useRef(false)

  const clearSaveTimer = useCallback(() => {
    if (saveTimerRef.current !== null) {
      window.clearTimeout(saveTimerRef.current)
      saveTimerRef.current = null
    }
  }, [])

  useEffect(() => {
    if (sottoOnly) return
    const onStatus = (event: Event) => {
      const detail = (event as CustomEvent).detail
      clearSaveTimer()
      setSaving(false)
      setStatus(parseGeminiSpokenOutputStatus(detail))
      if (pendingMutationRef.current) {
        pendingMutationRef.current = false
        mentra.send("translation:resubscribe", {})
      }
    }
    window.addEventListener("e2s-gemini-spoken-output-status", onStatus)
    postGeminiSpokenOutputMessage({type: "geminiSpokenOutput", action: "status"})
    return () => {
      clearSaveTimer()
      window.removeEventListener("e2s-gemini-spoken-output-status", onStatus)
    }
  }, [clearSaveTimer])

  const setSpokenOutput = useCallback(
    (enabled: boolean) => {
      if (!status.supported || saving) return
      setSaving(true)
      clearSaveTimer()
      pendingMutationRef.current = true
      const sent = postGeminiSpokenOutputMessage({type: "geminiSpokenOutput", action: "set", enabled})
      if (!sent) {
        pendingMutationRef.current = false
        setSaving(false)
        return
      }
      saveTimerRef.current = window.setTimeout(() => setSaving(false), 2500)
    },
    [status.supported, saving, clearSaveTimer],
  )

  return {status, saving, setSpokenOutput}
}
