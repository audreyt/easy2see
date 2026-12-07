package com.mentra.bluetoothsdk.translation

import java.util.Locale

/** Wire engine selection; unknown values retain the strict local default. */
enum class TranslationEngineMode(val wireValue: String) {
  AUTO("auto"), TIBETAN_IN("tibetan_in"), LOCAL("local");

  companion object {
    val capabilities = mapOf("translationEngineSelection" to true)
    fun fromWireValue(value: String?): TranslationEngineMode =
      entries.firstOrNull { it.wireValue == value?.trim()?.lowercase(Locale.ROOT) } ?: LOCAL
  }
}

/** Gemini protocol constants and the shared, platform-independent probe policy. */
object GeminiTranslationConfig {
  const val liveModel = "models/gemini-4-live-translate"
  const val tibetanRestModel = "models/gemini-4-hydrogen"
  const val liveEndpointHost = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
  const val restEndpointBase = "https://generativelanguage.googleapis.com/v1beta"

  fun sanitizedApiKey(raw: String?): String? =
    raw?.trim()?.takeIf { it.isNotEmpty() && !it.contains("$(") }

  private fun tag(raw: String) = raw.trim().replace('_', '-')
  private fun primary(raw: String) = tag(raw).split('-').first().lowercase(Locale.ROOT)

  private fun chineseTarget(tag: String): String? {
    val parts = tag.lowercase(Locale.ROOT).split('-')
    if (parts.first() != "zh") return null
    return if (parts.drop(1).any { it in setOf("hant", "tw", "hk", "mo") }) "zh-TW" else "zh-CN"
  }

  fun isTibetanLanguage(wireTag: String) = primary(wireTag) == "bo"

  fun normalizeApiTargetLanguage(wireTag: String): String {
    val clean = tag(wireTag)
    if (clean.isEmpty()) return "en-US"
    if (isTibetanLanguage(clean)) return "bo"
    return chineseTarget(clean) ?: clean
  }

  private val speechLocales = mapOf(
    "en" to "en-US", "nan" to "nan-TW", "yue" to "yue-CN", "es" to "es-ES",
    "de" to "de-DE", "ja" to "ja-JP", "fr" to "fr-FR", "it" to "it-IT",
    "ko" to "ko-KR", "ar" to "ar-SA", "pt" to "pt-BR", "ca" to "ca-ES",
    "cs" to "cs-CZ", "da" to "da-DK", "fi" to "fi-FI", "el" to "el-GR",
    "he" to "he-IL", "hi" to "hi-IN", "hr" to "hr-HR", "hu" to "hu-HU",
    "id" to "id-ID", "ms" to "ms-MY", "nb" to "nb-NO", "no" to "nb-NO",
    "nl" to "nl-NL", "pl" to "pl-PL", "ro" to "ro-RO", "ru" to "ru-RU",
    "sk" to "sk-SK", "sv" to "sv-SE", "th" to "th-TH", "tr" to "tr-TR",
    "uk" to "uk-UA", "vi" to "vi-VN",
  )

  fun normalizeDetectedSourceLanguage(rawCode: String?): String {
    val clean = tag(rawCode ?: "")
    if (clean.isEmpty()) return "auto"
    chineseTarget(clean)?.let { return it }
    if (isTibetanLanguage(clean)) return "bo-IN"
    return speechLocales[clean] ?: clean
  }

  fun targetPromptDescription(wireTag: String): String {
    val clean = tag(wireTag)
    chineseTarget(clean)?.let {
      return if (it == "zh-TW") "natural Taiwan Traditional Chinese (繁體中文, zh-TW)"
      else "natural Simplified Chinese (简体中文, zh-CN)"
    }
    return when (primary(clean)) {
      "en" -> "natural English"
      "ja" -> "natural Japanese"
      "ko" -> "natural Korean"
      "fr" -> "natural French"
      "de" -> "natural German"
      "es" -> "natural Spanish"
      "hi" -> "natural Hindi"
      "bo" -> "Tibetan (bo)"
      else -> "natural language ($clean)"
    }
  }

  data class ProbeDecision(val available: Boolean, val reason: String)

  fun geminiProbeDecision(
    engine: String?, hasGeminiApiKey: Boolean, isOnline: Boolean = true,
    pairs: List<Map<String, String>>,
  ): ProbeDecision? {
    val target = pairs.firstNotNullOfOrNull { it["target"]?.trim()?.takeIf(String::isNotEmpty) }
    return when (TranslationEngineMode.fromWireValue(engine)) {
      TranslationEngineMode.LOCAL -> null
      TranslationEngineMode.AUTO -> when {
        target != null && isTibetanLanguage(target) -> when {
          !hasGeminiApiKey -> ProbeDecision(false, "gemini-no-key")
          !isOnline -> ProbeDecision(false, "gemini-offline")
          else -> ProbeDecision(true, "gemini-live")
        }
        hasGeminiApiKey && target != null -> ProbeDecision(true, "gemini-live")
        else -> null
      }
      TranslationEngineMode.TIBETAN_IN -> when {
        target == null -> ProbeDecision(false, "no-target")
        !hasGeminiApiKey -> ProbeDecision(false, "gemini-no-key")
        !isOnline -> ProbeDecision(false, "gemini-offline")
        else -> ProbeDecision(true, "gemini-live")
      }
    }
  }
}
