package com.mentra.bluetoothsdk.translation

import java.util.UUID

/** Cumulative caption turns. Length limits use UTF-16, like JavaScript String.length. */
class GeminiTurnAccumulator(
  val subscribedTarget: String,
  val provider: String = "gemini-live",
  private val idPrefix: String = "gl",
) {
  data class Emission(
    val utteranceId: String, val text: String, val originalText: String,
    val isFinal: Boolean, val sourceLanguage: String, val targetLanguage: String,
    val provider: String,
  ) {
    fun toEventDictionary(): Map<String, Any> = mapOf(
      "text" to text, "originalText" to originalText, "isFinal" to isFinal,
      "sourceLanguage" to sourceLanguage, "targetLanguage" to targetLanguage,
      "utteranceId" to utteranceId, "provider" to provider,
    )
  }

  companion object { const val maxTurnChars = 180 }
  private var turnSeq = 0
  var currentUtteranceId = mintId()
    private set
  var accOriginal = ""
    private set
  var accTranslation = ""
    private set
  var detectedSourceLanguage = "auto"
    private set

  private fun mintId() = "$idPrefix-${UUID.randomUUID().toString().take(8)}-$turnSeq"
  private fun nextId() { turnSeq++; currentUtteranceId = mintId() }
  private fun translation() = GeminiTibetanSanitizer.sanitize(accTranslation, subscribedTarget).trim()
  private fun emission(text: String, final: Boolean) = Emission(
    currentUtteranceId, text, accOriginal.trim(), final, detectedSourceLanguage, subscribedTarget, provider,
  )

  fun appendInput(delta: String, languageCode: String? = null): Emission? {
    if (!languageCode.isNullOrBlank()) {
      detectedSourceLanguage = GeminiTranslationConfig.normalizeDetectedSourceLanguage(languageCode)
    }
    if (delta.isEmpty()) return null
    accOriginal += delta
    val clean = translation()
    return if (accOriginal.isBlank() && clean.isEmpty()) null else emission(clean, false)
  }

  fun appendOutput(delta: String): List<Emission> {
    if (delta.isEmpty()) return emptyList()
    accTranslation += delta
    val clean = translation()
    if (clean.isEmpty() && accOriginal.isBlank()) return emptyList()
    val split = if (clean.length >= maxTurnChars) {
      clean.indices.lastOrNull { it + 1 >= 110 && clean[it] in "།༎。.?!？！" }
    } else null
    if (split == null) return listOf(emission(clean, false))
    val committed = emission(clean.substring(0, split + 1).trim(), true)
    accOriginal = ""
    accTranslation = clean.substring(split + 1).trim()
    nextId()
    return if (accTranslation.isEmpty()) listOf(committed)
    else listOf(committed, emission(accTranslation, false))
  }

  fun completeTurn(): Emission? {
    val clean = translation()
    val result = if (clean.isEmpty() && accOriginal.isBlank()) null else emission(clean, true)
    accOriginal = ""
    accTranslation = ""
    detectedSourceLanguage = "auto"
    nextId()
    return result
  }
}
