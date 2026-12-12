import {useCallback, useEffect, useRef, useState} from "react"

import {
  parseTranslationLexiconStatus,
  type TranslationLexiconError,
  type TranslationLexiconStatusDetail,
} from "../lib/translationLexicon"

export type {TranslationLexiconError} from "../lib/translationLexicon"

export interface TranslationLexiconResult {
  ok: boolean
  supported: boolean
  canceled: boolean
  text: string
  errors: TranslationLexiconError[]
}

const STATUS_TIMEOUT_MS = 5000

function postLexiconMessage(payload: Record<string, unknown>): boolean {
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

type PendingRequest = {
  action: string
  resolve: (result: TranslationLexiconResult) => void
  timer: number | null
}

function toResult(detail: TranslationLexiconStatusDetail): TranslationLexiconResult {
  return {
    ok: detail.ok,
    supported: detail.supported,
    canceled: detail.canceled,
    text: detail.text,
    errors: detail.errors,
  }
}

// Unlike the Gemini bridges this is not gated on sottoOnly: the glossary is
// the offline English -> zh-TW feature, so it must work in offline builds too.
export function useTranslationLexicon() {
  const [savedText, setSavedText] = useState<string | null>(null)
  const [supported, setSupported] = useState(false)
  const [loaded, setLoaded] = useState(false)
  const [saving, setSaving] = useState(false)
  const [importing, setImporting] = useState(false)
  const [exporting, setExporting] = useState(false)
  const pendingRef = useRef<Map<string | number, PendingRequest>>(new Map())
  const sequenceRef = useRef(0)

  const settle = useCallback((key: string | number, detail: TranslationLexiconStatusDetail) => {
    const pending = pendingRef.current.get(key)
    if (!pending || pending.action !== detail.action) return false
    pendingRef.current.delete(key)
    if (pending.timer !== null) window.clearTimeout(pending.timer)
    pending.resolve(toResult(detail))
    return true
  }, [])

  useEffect(() => {
    const onStatus = (event: Event) => {
      const detail = parseTranslationLexiconStatus((event as CustomEvent).detail)
      if (detail.requestId !== null && settle(detail.requestId, detail)) return
      if (detail.action !== "status") return
      setSupported(detail.supported)
      setLoaded(true)
      if (detail.supported) setSavedText(detail.text)
    }
    window.addEventListener("e2s-translation-lexicon-status", onStatus)
    const requestId = `status-${++sequenceRef.current}`
    const sent = postLexiconMessage({type: "translationLexicon", action: "status", requestId})
    if (!sent) {
      setLoaded(true)
      setSupported(false)
    }
    return () => {
      window.removeEventListener("e2s-translation-lexicon-status", onStatus)
      for (const pending of pendingRef.current.values()) {
        if (pending.timer !== null) window.clearTimeout(pending.timer)
      }
      pendingRef.current.clear()
    }
  }, [settle])

  const request = useCallback(
    (
      action: "set" | "import" | "export",
      payload: Record<string, unknown>,
      timeoutMs: number | null,
    ): Promise<TranslationLexiconResult> => {
      const requestId = `${action}-${++sequenceRef.current}`
      return new Promise((resolve) => {
        const timer =
          timeoutMs === null
            ? null
            : window.setTimeout(() => {
                pendingRef.current.delete(requestId)
                resolve({
                  ok: false,
                  supported: false,
                  canceled: false,
                  text: "",
                  errors: [
                    {
                      line: 0,
                      code: "timeout",
                      message: "The Mentra App did not answer. Reopen this screen and try again.",
                    },
                  ],
                })
              }, timeoutMs)
        pendingRef.current.set(requestId, {action, resolve, timer})
        if (!postLexiconMessage({type: "translationLexicon", action, requestId, ...payload})) {
          pendingRef.current.delete(requestId)
          if (timer !== null) window.clearTimeout(timer)
          resolve({ok: false, supported: false, canceled: false, text: "", errors: []})
        }
      })
    },
    [],
  )

  const saveLexicon = useCallback(
    async (text: string): Promise<TranslationLexiconResult> => {
      setSaving(true)
      try {
        const result = await request("set", {text}, STATUS_TIMEOUT_MS)
        if (result.supported) setSupported(true)
        setLoaded(true)
        if (
          result.ok ||
          (result.errors.some((e) => e.code === "refresh-failed") && typeof result.text === "string")
        ) {
          setSavedText(result.text)
        }
        return result
      } finally {
        setSaving(false)
      }
    },
    [request],
  )

  const importLexicon = useCallback(async (): Promise<TranslationLexiconResult> => {
    setImporting(true)
    try {
      const result = await request("import", {}, null)
      if (result.supported) setSupported(true)
      setLoaded(true)
      return result
    } finally {
      setImporting(false)
    }
  }, [request])

  const exportLexicon = useCallback(
    async (text: string): Promise<TranslationLexiconResult> => {
      setExporting(true)
      try {
        const result = await request("export", {text}, null)
        if (result.supported) setSupported(true)
        setLoaded(true)
        return result
      } finally {
        setExporting(false)
      }
    },
    [request],
  )

  return {
    savedText,
    supported,
    loaded,
    saving,
    importing,
    exporting,
    saveLexicon,
    importLexicon,
    exportLexicon,
  }
}
