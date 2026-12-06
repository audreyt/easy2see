import type {MiniappScreen} from "@mentra/engine/miniapp-view"

export interface GeminiKeyModule {
  getGeminiApiKeyStatus(): Promise<unknown>
  setGeminiApiKey(key: string): Promise<unknown>
}

type GeminiKeyStatus = {
  readonly configured: boolean
  readonly source: "keychain" | "none"
}

/**
 * The installed Translation screen may manage runtime Keychain credentials.
 * Consume rejected key messages too, so they never reach the ordinary UI/log router.
 */
export function handleGeminiKeyMessage({
  data,
  documentUrl,
  packageName,
  screen,
  native,
  onKeyChanged,
  reply,
}: {
  readonly data: string
  readonly documentUrl: string | undefined
  readonly packageName: string
  readonly screen: MiniappScreen | null
  readonly native: Partial<GeminiKeyModule> | null
  readonly onKeyChanged: () => Promise<void>
  readonly reply: (script: string) => void
}): boolean {
  let message: unknown
  try {
    message = JSON.parse(data)
  } catch {
    return false
  }
  if (!message || typeof message !== "object" || !("type" in message) || message.type !== "geminiKey") {
    return false
  }
  const origin = "miniapp://com.mentra.translation"
  if (
    packageName !== "com.mentra.translation" ||
    !native ||
    !screen ||
    screen.devBuild !== false ||
    screen.uiOriginName !== packageName ||
    screen.uiOrigin !== origin ||
    screen.uiUri !== `${origin}/ui/index.html` ||
    documentUrl?.split("#")[0] !== screen.uiUri
  ) {
    return true
  }
  if (!("action" in message)) return true
  const action = message.action
  let key: string
  if (action === "set") {
    if (!("key" in message) || typeof message.key !== "string" || !message.key.trim()) return true
    key = message.key.trim()
  } else if (action === "clear" || action === "status") {
    key = ""
  } else {
    return true
  }

  const emit = (status: GeminiKeyStatus) => {
    // A native answer may arrive after navigation. Never disclose even presence to another document.
    reply(
      `if(window.location.href.split("#")[0]===${JSON.stringify(screen.uiUri)}){` +
      `window.dispatchEvent(new CustomEvent("e2s-gemini-key-status",{detail:${JSON.stringify(status)}}));}true;`,
    )
  }
  void (async () => {
    try {
      const raw: unknown = action === "status"
        ? await native.getGeminiApiKeyStatus?.()
        : await native.setGeminiApiKey?.(key)
      if (action !== "status" && native.setGeminiApiKey) await onKeyChanged()
      const configured = Boolean(
        raw && typeof raw === "object" && "configured" in raw && raw.configured === true &&
        "source" in raw && raw.source === "keychain",
      )
      emit({configured, source: configured ? "keychain" : "none"})
    } catch {
      // Native errors may contain credentials. Only non-secret status crosses this boundary.
      emit({configured: false, source: "none"})
    }
  })()
  return true
}
