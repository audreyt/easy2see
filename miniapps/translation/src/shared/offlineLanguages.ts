/**
 * Supported targets for the offline-only (sottoOnly) build.
 *
 * The LMT model inventory lives in ./offlineTargets.json (code -> model
 * name) and is owned by the release tooling — this module only reads it.
 * "zh-TW" is the Sotto special case and is deliberately not in that JSON:
 * Traditional Chinese (Taiwan) runs through the Sotto path, everything else
 * through a per-language LMT model.
 *
 * Both the background controller and the UI WebView import this file (same
 * build-time inlining rule as shared/languages.ts), so the supported set,
 * the safe-rejection rules and the input-language rule stay identical on
 * both sides of the channel boundary.
 */

import {chineseScript} from "./languages"
import offlineTargetsJson from "./offlineTargets.json"

/** Sotto special-case target, and the offline-only default. */
export const OFFLINE_DEFAULT_TARGET_CODE = "zh-TW"

const OFFLINE_LMT_MODEL_NAMES_MAP: ReadonlyMap<string, string> = new Map(Object.entries(offlineTargetsJson))

/** LMT model name per target code, straight from offlineTargets.json. */
export const OFFLINE_LMT_MODEL_NAMES: Readonly<Record<string, string>> = Object.fromEntries(
  OFFLINE_LMT_MODEL_NAMES_MAP,
)

/** Every offline-supported target code: the LMT inventory plus zh-TW. */
export const OFFLINE_TARGET_CODES: string[] = [
  ...OFFLINE_LMT_MODEL_NAMES_MAP.keys(),
  OFFLINE_DEFAULT_TARGET_CODE,
]

const CANONICAL_BY_LOWERCASE_TAG: ReadonlyMap<string, string> = new Map(
  OFFLINE_TARGET_CODES.map((code) => [code.toLowerCase(), code] as const),
)

/** BCP-47 primary-subtag aliases (mirrors the Kotlin normalization). */
const PRIMARY_SUBTAG_ALIASES: ReadonlyMap<string, string> = new Map<string, string>([
  ["nb", "no"],
  ["fil", "tl"],
  ["iw", "he"],
  ["in", "id"],
])

/**
 * Canonical offline target for a user/stored/picker code, or null when no
 * on-device model covers it. Accepts the forms the rest of the app already
 * emits — region variants ("en-US", "bo-IN", "es-ES") and Chinese script
 * forms ("zh-Hant-TW") — and canonicalizes them to the supported code.
 * Anything else ("af", "xx-YY", "") is rejected so callers can fall back
 * safely instead of subscribing to a model that is not on the device.
 */
export function normalizeOfflineTarget(code: string | null | undefined): string | null {
  const tag = (code ?? "").trim()
  if (!tag) return null
  const dashedTag = tag.replace(/_/g, "-")
  const exact = CANONICAL_BY_LOWERCASE_TAG.get(dashedTag.toLowerCase())
  if (exact) return exact
  const script = chineseScript(dashedTag)
  if (script === "hant") return OFFLINE_DEFAULT_TARGET_CODE
  if (script === "hans") return "zh-CN"
  const primary = dashedTag.split("-")[0].toLowerCase()
  const aliasedPrimary = PRIMARY_SUBTAG_ALIASES.get(primary) ?? primary
  return (
    OFFLINE_TARGET_CODES.find((candidate) => candidate.split("-")[0].toLowerCase() === aliasedPrimary) ?? null
  )
}

/** True when an on-device model covers this code (after canonicalization). */
export function isSupportedOfflineTarget(code: string | null | undefined): boolean {
  return normalizeOfflineTarget(code) !== null
}

/** The target to actually run: the canonical code, or the zh-TW default. */
export function resolveOfflineTarget(code: string | null | undefined): string {
  return normalizeOfflineTarget(code) ?? OFFLINE_DEFAULT_TARGET_CODE
}

/**
 * Input (source) language for an offline target. LMT models translate from
 * English into the target; the English model itself is the reverse Sotto
 * direction, so an "en" target takes Mandarin (Taiwan) input instead of
 * English passthrough. Every other target, zh-TW and bo included, takes
 * English input.
 */
export function offlineSourceLanguage(targetCode: string | null | undefined): string {
  return normalizeOfflineTarget(targetCode) === "en" ? OFFLINE_DEFAULT_TARGET_CODE : "en"
}

/** LMT model name for a target code ("zh-TW" has no LMT model — it is Sotto). */
export function offlineTargetModelName(code: string | null | undefined): string | null {
  const normalized = normalizeOfflineTarget(code)
  if (!normalized || normalized === OFFLINE_DEFAULT_TARGET_CODE) return null
  return OFFLINE_LMT_MODEL_NAMES_MAP.get(normalized) ?? null
}
