import type {TranslationEngine} from "../hooks/useSettings"

export interface GeminiSpokenOutputStatus {
  supported: boolean
  enabled: boolean
}

export type SpokenOutputNoticeKind = "on-device" | "missing-key" | "cloud-ready"

export interface SpokenOutputPresentation {
  visible: boolean
  enabled: boolean
  effectiveActive: boolean
  noticeKind: SpokenOutputNoticeKind
}

export function parseGeminiSpokenOutputStatus(detail: unknown): GeminiSpokenOutputStatus {
  const obj = detail && typeof detail === "object" ? (detail as Record<string, unknown>) : {}
  const supported = obj.supported === true
  return {
    supported,
    enabled: supported && obj.enabled === true,
  }
}

export function getSpokenOutputPresentation({
  status,
  translationEngine,
  geminiKeyConfigured,
}: {
  status: GeminiSpokenOutputStatus | null
  translationEngine: TranslationEngine
  geminiKeyConfigured: boolean | null
}): SpokenOutputPresentation {
  const visible = status?.supported === true
  const enabled = visible && status.enabled === true
  const isCloudEngine = translationEngine !== "local"
  const noticeKind: SpokenOutputNoticeKind = !isCloudEngine
    ? "on-device"
    : geminiKeyConfigured === false
      ? "missing-key"
      : "cloud-ready"

  return {
    visible,
    enabled,
    effectiveActive: enabled && isCloudEngine && geminiKeyConfigured !== false,
    noticeKind,
  }
}
