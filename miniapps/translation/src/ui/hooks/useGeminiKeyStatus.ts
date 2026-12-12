import {useCallback, useEffect, useRef, useState} from "react"
import {sottoOnly} from "../../shared/release"

export type GeminiApiKeySource = "keychain" | "none"

export interface GeminiApiKeyStatus {
  configured: boolean
  source: GeminiApiKeySource
}

function postGeminiKeyMessage(payload: Record<string, unknown>): boolean {
  try {
    const bridge = window.ReactNativeWebView
    if (typeof bridge?.postMessage === "function") {
      bridge.postMessage(JSON.stringify(payload))
      return true
    }
  } catch {
    /* WebView bridge unavailable (e.g. browser preview) */
  }
  return false
}

function parseStatus(detail: unknown): GeminiApiKeyStatus {
  const obj = detail && typeof detail === "object" ? (detail as Record<string, unknown>) : {}
  const source: GeminiApiKeySource =
    obj.source === "keychain" ? obj.source : "none"
  return {configured: obj.configured === true, source}
}

/**
 * Queries and updates the native iOS Keychain Gemini API key via the
 * LocalMiniappView bridge. Receives only `{ configured, source }` — never the
 * raw secret key string.
 */
export function useGeminiKeyStatus() {
  const [status, setStatus] = useState<GeminiApiKeyStatus | null>(null)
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
      setStatus(parseStatus(detail))
      if (pendingMutationRef.current) {
        pendingMutationRef.current = false
        mentra.send("translation:resubscribe", {})
      }
    }
    window.addEventListener("e2s-gemini-key-status", onStatus)
    postGeminiKeyMessage({type: "geminiKey", action: "status"})
    return () => {
      clearSaveTimer()
      window.removeEventListener("e2s-gemini-key-status", onStatus)
    }
  }, [clearSaveTimer])

  const saveKey = useCallback(
    (rawKey: string) => {
      const trimmed = rawKey.trim()
      if (!trimmed) return
      setSaving(true)
      clearSaveTimer()
      pendingMutationRef.current = true
      const sent = postGeminiKeyMessage({type: "geminiKey", action: "set", key: trimmed})
      if (!sent) {
        pendingMutationRef.current = false
        setSaving(false)
        return
      }
      saveTimerRef.current = window.setTimeout(() => setSaving(false), 2500)
    },
    [clearSaveTimer],
  )

  const clearKey = useCallback(() => {
    setSaving(true)
    clearSaveTimer()
    pendingMutationRef.current = true
    const sent = postGeminiKeyMessage({type: "geminiKey", action: "clear"})
    if (!sent) {
      pendingMutationRef.current = false
      setSaving(false)
      return
    }
    saveTimerRef.current = window.setTimeout(() => setSaving(false), 2500)
  }, [clearSaveTimer])

  const refresh = useCallback(() => {
    postGeminiKeyMessage({type: "geminiKey", action: "status"})
  }, [])

  return {status, saving, saveKey, clearKey, refresh}
}
