package com.mentra.bluetoothsdk.translation

import java.util.Base64
import java.util.UUID
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/** Gemini JSON boundary, matching the Swift setup, PCM and Tibetan REST schema. */
internal object GeminiWireProtocol {
  fun setup(target: String, handle: String?): String = JSONObject().put("setup", JSONObject()
    .put("model", GeminiTranslationConfig.liveModel)
    // Live Translate returns audio and independent input/output transcription events.
    .put("generationConfig", JSONObject().put("responseModalities", JSONArray().put("AUDIO"))
      .put("translationConfig", JSONObject()
        .put("targetLanguageCode", GeminiTranslationConfig.normalizeApiTargetLanguage(target))
        .put("echoTargetLanguage", true)))
    .put("inputAudioTranscription", JSONObject())
    .put("outputAudioTranscription", JSONObject())
    .put("sessionResumption", JSONObject().apply {
      if (!handle.isNullOrEmpty()) put("handle", handle)
    })).toString()

  fun audio(pcm: ByteArray): String = JSONObject().put("realtimeInput", JSONObject()
    .put("audio", JSONObject().put("mimeType", "audio/pcm;rate=16000")
      .put("data", Base64.getEncoder().encodeToString(pcm)))).toString()

  const val audioStreamEnd = """{"realtimeInput":{"audioStreamEnd":true}}"""

  const val outputRate = 24000
  private val pcmType = Regex("""audio/pcm(?:\s*;\s*rate=$outputRate)?""", RegexOption.IGNORE_CASE)

  /** One malformed part must not discard the other audio parts or either transcript. */
  fun forEachPcm(content: JSONObject, consume: (ByteArray) -> Unit) {
    val parts = content.optJSONObject("modelTurn")?.optJSONArray("parts") ?: return
    for (index in 0 until parts.length()) {
      val inline = parts.optJSONObject(index)?.optJSONObject("inlineData") ?: continue
      val type = inline.opt("mimeType") as? String ?: continue
      if (!pcmType.matches(type.trim())) continue
      val data = inline.opt("data") as? String ?: continue
      val pcm = try {
        Base64.getDecoder().decode(data)
      } catch (_: IllegalArgumentException) {
        continue
      }
      if (pcm.isNotEmpty() && pcm.size % 2 == 0) consume(pcm)
    }
  }

  fun restBody(wav: ByteArray, target: String): String {
    val prompt = "Transcribe this spoken Tibetan (bo) audio accurately into Tibetan Unicode script and translate it into ${GeminiTranslationConfig.targetPromptDescription(target)}. If the audio contains only silence or non-speech background noise, return empty strings for both fields. Return strictly valid JSON with keys \"bo\" and \"translation\"."
    return JSONObject().put("contents", JSONArray().put(JSONObject().put("parts", JSONArray()
      .put(JSONObject().put("text", prompt))
      .put(JSONObject().put("inline_data", JSONObject().put("mime_type", "audio/wav")
        .put("data", Base64.getEncoder().encodeToString(wav)))))))
      .put("generationConfig", JSONObject().put("temperature", 0)
        .put("responseMimeType", "application/json")
        .put("responseSchema", JSONObject().put("type", "OBJECT")
          .put("properties", JSONObject().put("bo", JSONObject().put("type", "STRING"))
            .put("translation", JSONObject().put("type", "STRING")))
          .put("required", JSONArray().put("bo").put("translation")))
        .put("thinkingConfig", JSONObject().put("thinkingBudget", 0))).toString()
  }

  data class TibetanRestResponse(val bo: String, val translation: String)

  fun parseRest(data: String): TibetanRestResponse? {
    try {
      val text = JSONObject(data).optJSONArray("candidates")?.optJSONObject(0)
        ?.optJSONObject("content")?.optJSONArray("parts")?.optJSONObject(0)
        ?.opt("text") as? String ?: return null
      var json = text.trim()
      if (json.startsWith("```")) {
        if (json.contains('\n')) json = json.substringAfter('\n')
        if (json.endsWith("```")) json = json.dropLast(3)
        json = json.trim()
      }
      val inner = JSONObject(json)
      // Swift Decodable accepts absent/null strings, but rejects other JSON types.
      val bo = inner.opt("bo")
      val translation = inner.opt("translation")
      if (bo != null && bo != JSONObject.NULL && bo !is String) return null
      if (translation != null && translation != JSONObject.NULL && translation !is String) return null
      return TibetanRestResponse(bo as? String ?: "", translation as? String ?: "")
    } catch (_: JSONException) {
      return null
    }
  }

  fun restEvent(parsed: TibetanRestResponse, target: String, seq: Int): Map<String, Any>? {
    val bo = parsed.bo.trim()
    val translation = parsed.translation.trim()
    if (bo.isEmpty() && translation.isEmpty()) return null
    return GeminiTurnAccumulator.Emission(
      "gt-$seq-${UUID.randomUUID().toString().take(8)}", translation.ifEmpty { bo }, bo,
      true, "bo", target, "gemini-tibetan-in",
    ).toEventDictionary()
  }
}
