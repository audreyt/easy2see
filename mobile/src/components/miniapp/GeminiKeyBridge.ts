import {Platform} from "react-native"

import {miniappOrigin} from "@mentra/engine-host-internal"
import type {MiniappScreen} from "@mentra/engine/miniapp-view"

export const GEMINI_SPOKEN_OUTPUT_ANDROID_PACKAGE = "org.audreyt.easy2see.live"

export interface GeminiKeyModule {
  getGeminiApiKeyStatus(): Promise<unknown>
  setGeminiApiKey(key: string): Promise<unknown>
  getGeminiSpokenOutput?(): Promise<unknown>
  setGeminiSpokenOutput?(enabled: boolean): Promise<unknown>
}

type GeminiKeyStatus = {
  readonly configured: boolean
  readonly source: "keychain" | "none"
}

export type GeminiSpokenOutputStatus = {
  readonly supported: boolean
  readonly enabled: boolean
}

export function isGeminiSpokenOutputSupported({
  platform = Platform.OS,
  applicationId,
  native,
}: {
  readonly platform?: string
  readonly applicationId: string | null | undefined
  readonly native: Partial<GeminiKeyModule> | null
}): boolean {
  return (
    platform === "android" &&
    applicationId === GEMINI_SPOKEN_OUTPUT_ANDROID_PACKAGE &&
    typeof native?.getGeminiSpokenOutput === "function" &&
    typeof native?.setGeminiSpokenOutput === "function"
  )
}

export function isTrustedTranslationUiMessage({
  packageName,
  documentUrl,
  screen,
}: {
  readonly packageName: string
  readonly documentUrl: string | undefined
  readonly screen: MiniappScreen | null
}): boolean {
  // The installed package's own origin: miniapp://<package> on iOS, https://<host> on Android.
  // Only that package's UI document, from an installed release, may use this bridge.
  const android = Platform.OS === "android"
  const origin = miniappOrigin("com.mentra.translation", android ? "android" : "ios")
  return Boolean(
    screen &&
    origin &&
    packageName === "com.mentra.translation" &&
    screen.devBuild === false &&
    screen.uiOriginName === packageName &&
    screen.uiOrigin === origin &&
    screen.uiUri === `${origin}/ui/index.html` &&
    // What the WebView names as a message's sender: iOS gives the document's URL. Android's message
    // listener gives only the sending frame's origin, which serves nothing but this package's bundle.
    (android ? documentUrl === origin : documentUrl?.split("#")[0] === screen.uiUri),
  )
}

/**
 * The installed Translation screen may manage secure platform credentials and
 * the optional spoken Gemini 4 Live Translate setting on supported Android builds.
 * Consume rejected messages too, so they never reach the ordinary UI/log router.
 */
export function handleGeminiKeyMessage({
  data,
  documentUrl,
  packageName,
  applicationId,
  screen,
  native,
  onKeyChanged,
  reply,
}: {
  readonly data: string
  readonly documentUrl: string | undefined
  readonly packageName: string
  readonly applicationId?: string | null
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
  if (
    !message ||
    typeof message !== "object" ||
    !("type" in message) ||
    (message.type !== "geminiKey" && message.type !== "geminiSpokenOutput")
  ) {
    return false
  }
  if (
    !native ||
    !screen ||
    !isTrustedTranslationUiMessage({packageName, documentUrl, screen})
  ) {
    return true
  }
  if (!("action" in message)) return true
  const action = message.action

  if (message.type === "geminiSpokenOutput") {
    if (action !== "status" && action !== "set") return true
    let requestedEnabled = false
    if (action === "set") {
      if (!("enabled" in message) || typeof message.enabled !== "boolean") return true
      requestedEnabled = message.enabled
    }
    const emitSpoken = (status: GeminiSpokenOutputStatus) => {
      // A native answer may arrive after navigation. Never disclose state to another document.
      reply(
        `if(window.location.href.split("#")[0]===${JSON.stringify(screen.uiUri)}){` +
        `window.dispatchEvent(new CustomEvent("e2s-gemini-spoken-output-status",{detail:${JSON.stringify(status)}}));}true;`,
      )
    }
    if (!isGeminiSpokenOutputSupported({applicationId, native})) {
      emitSpoken({supported: false, enabled: false})
      return true
    }
    void (async () => {
      try {
        const raw: unknown = action === "status"
          ? await native.getGeminiSpokenOutput?.()
          : await native.setGeminiSpokenOutput?.(requestedEnabled)
        if (action === "set" && native.setGeminiSpokenOutput) await onKeyChanged()
        emitSpoken({supported: true, enabled: raw === true})
      } catch {
        // Never leak native error text across the WebView boundary.
        let fallback = false
        if (action === "set") {
          try {
            fallback = (await native.getGeminiSpokenOutput?.()) === true
          } catch {
            fallback = false
          }
        }
        emitSpoken({supported: true, enabled: fallback})
      }
    })()
    return true
  }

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
