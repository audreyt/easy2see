package com.mentra.bluetoothsdk.translation

import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.assertj.core.api.Assertions.assertThat
import org.junit.Test

class GeminiSupportTest {
  @Test fun `key sanitization rejects empty and unresolved placeholders`() {
    listOf(null, "", " \n\t ", "$(EASY2SEE_GEMINI_API_KEY)", "prefix-$(FOO)").forEach {
      assertThat(GeminiTranslationConfig.sanitizedApiKey(it)).isNull()
    }
    assertThat(GeminiTranslationConfig.sanitizedApiKey("  test-key-123 \n")).isEqualTo("test-key-123")
  }

  @Test fun `language normalization preserves Chinese script and regional speech defaults`() {
    mapOf(
      "bo-IN" to "bo", "bo-CN" to "bo", "bo" to "bo", "zh-TW" to "zh-TW",
      "zh-Hant" to "zh-TW", "zh-CN" to "zh-CN", "en-US" to "en-US",
      " zh_HK " to "zh-TW", "zh" to "zh-CN", "" to "en-US",
    ).forEach { (input, expected) ->
      assertThat(GeminiTranslationConfig.normalizeApiTargetLanguage(input)).isEqualTo(expected)
    }
    mapOf(
      "zh-Hant" to "zh-TW", "zh-Hans" to "zh-CN", "en" to "en-US",
      "bo" to "bo-IN", null to "auto", "no" to "nb-NO", "nan" to "nan-TW",
    ).forEach { (input, expected) ->
      assertThat(GeminiTranslationConfig.normalizeDetectedSourceLanguage(input)).isEqualTo(expected)
    }
    assertThat(GeminiTranslationConfig.isTibetanLanguage(" bo_IN ")).isTrue()
    assertThat(GeminiTranslationConfig.isTibetanLanguage("zh-TW")).isFalse()
    assertThat(TranslationEngineMode.fromWireValue(" TIBETAN_IN ")).isEqualTo(TranslationEngineMode.TIBETAN_IN)
    assertThat(TranslationEngineMode.fromWireValue(null)).isEqualTo(TranslationEngineMode.LOCAL)
  }

  @Test fun `probe decisions preserve Gemini priority and explicit Tibetan unavailability`() {
    data class Case(val engine: String, val key: Boolean, val online: Boolean, val target: String,
      val available: Boolean?, val reason: String?)
    val cases = listOf(
      Case("auto", true, true, "bo-IN", true, "gemini-live"),
      Case("tibetan_in", true, true, "zh-TW", true, "gemini-live"),
      Case("tibetan_in", false, true, "zh-TW", false, "gemini-no-key"),
      Case("tibetan_in", true, false, "zh-TW", false, "gemini-offline"),
      Case("auto", false, true, "bo-IN", false, "gemini-no-key"),
      Case("auto", true, false, "bo-IN", false, "gemini-offline"),
      Case("local", true, true, "zh-TW", null, null),
      Case("auto", false, true, "zh-TW", null, null),
      Case("auto", true, false, "zh-TW", true, "gemini-live"),
      Case("tibetan_in", true, true, "", false, "no-target"),
    )
    cases.forEach {
      val actual = GeminiTranslationConfig.geminiProbeDecision(it.engine, it.key, it.online,
        listOf(mapOf("source" to "*", "target" to it.target)))
      assertThat(actual?.available).describedAs(it.toString()).isEqualTo(it.available)
      assertThat(actual?.reason).isEqualTo(it.reason)
    }
  }

  @Test fun `runtime store status has no secret and clear removes the only credential`() {
    val backing = InMemoryGeminiApiKeyBackingStore()
    val store = GeminiApiKeyStore(backing)
    assertThat(store.resolveKey()).isNull()
    assertThat(store.status().dictionary).isEqualTo(mapOf("configured" to false, "source" to "none"))
    val saved = store.setKey("  synthetic-runtime-key  ")
    // "keychain" is the cross-platform token the JavaScript bridge accepts; any other value
    // reads as no key, leaving a saved key invisible to the Translation screen.
    assertThat(saved.dictionary).isEqualTo(mapOf("configured" to true, "source" to "keychain"))
    assertThat(saved.toString()).doesNotContain("synthetic-runtime-key")
    assertThat(store.resolveKey()).isEqualTo("synthetic-runtime-key")
    assertThat(GeminiApiKeyStore(backing).resolveKey()).isEqualTo("synthetic-runtime-key")
    assertThat(store.setKey("").dictionary).isEqualTo(mapOf("configured" to false, "source" to "none"))
    assertThat(store.resolveKey()).isNull()
    assertThat(backing.readKey()).isNull()
  }

  @Test fun `Tibetan sanitizer removes foreign glitches while preserving names digits and CJK`() {
    val sample = "སྐུ་ཁམས་བཟང་།ང་ནི་བསྟན་འཛིན་དབྱངས་ཅན་མཚོ་ཡིན།ᱤང་ལིशམིང་ལ་Tensin Yusoཟེར། འདི་ནི་བོད་མིང་ཞིག་རེད།բայցང་ཐའེ་ཝན་ནས་ཡིན།"
    assertThat(GeminiTibetanSanitizer.sanitize(sample, "bo-IN"))
      .contains("སྐུ་ཁམས་བཟང་།", "བསྟན་འཛིན་དབྱངས་ཅན་མཚོ", "Tensin Yuso", "ཐའེ་ཝན་ནས་ཡིན།")
      .doesNotContain("ᱤ", "श", "բ")
    val mixed = "གྲོགས་པོ་རྙིнгཔ་དང་2026ལོའི་འབྱུང་འཕriད་པའི་ཀུན་སྤྱོད་དང་མཐunཔའི་ AI སྲིད་སྐྱོང་། 台灣"
    assertThat(GeminiTibetanSanitizer.sanitize(mixed, "bo"))
      .contains("2026", "AI", "台灣").doesNotContain("нг", "ri", "un")
    val other = "Привет, 台灣 AI 2026!"
    assertThat(GeminiTibetanSanitizer.sanitize(other, "zh-TW")).isEqualTo(other)
  }

  @Test fun `turn interims accumulate and final resets utterance identity`() {
    val acc = GeminiTurnAccumulator("bo-IN")
    val id = acc.currentUtteranceId
    val first = acc.appendInput("大家好，", "zh-Hant")
    assertThat(first).isEqualTo(GeminiTurnAccumulator.Emission(id, "", "大家好，", false, "zh-TW", "bo-IN", "gemini-live"))
    assertThat(acc.appendOutput("སྐུ་ཁམས་").single().text).isEqualTo("སྐུ་ཁམས་")
    assertThat(acc.appendOutput("བཟང་།").single().utteranceId).isEqualTo(id)
    val final = acc.completeTurn()
    assertThat(final).isEqualTo(GeminiTurnAccumulator.Emission(id, "སྐུ་ཁམས་བཟང་།", "大家好，", true, "zh-TW", "bo-IN", "gemini-live"))
    assertThat(final?.toEventDictionary()).isEqualTo(mapOf(
      "text" to "སྐུ་ཁམས་བཟང་།", "originalText" to "大家好，", "isFinal" to true,
      "sourceLanguage" to "zh-TW", "targetLanguage" to "bo-IN", "utteranceId" to id, "provider" to "gemini-live",
    ))
    assertThat(acc.currentUtteranceId).isNotEqualTo(id)
    assertThat(acc.completeTurn()).isNull()
  }

  @Test fun `continuous output commits a sentence and retains the interim tail`() {
    val acc = GeminiTurnAccumulator("bo-IN")
    val sentence = "བོད་སྐད་དང་ཐའེ་ཝན་གྱི་མཛའ་འབྲེལ། ".repeat(6)
    val tail = "ཐུགས་རྗེ་ཆེ་"
    val emissions = acc.appendOutput(sentence + tail)
    assertThat(emissions).hasSize(2)
    assertThat(emissions[0].text).isEqualTo(sentence.trim())
    assertThat(emissions[0].isFinal).isTrue()
    assertThat(emissions[1].isFinal).isFalse()
    assertThat(emissions[1].text).isEqualTo(tail)
    assertThat(emissions[1].utteranceId).isNotEqualTo(emissions[0].utteranceId)
  }

  @Test fun `VAD drops silence and coughs then includes preroll and trailing silence`() {
    val vad = TibetanAudioVadChunker()
    val silence = frame(20)
    val speech = frame(3000)
    repeat(5) { assertThat(vad.append(silence)).isEmpty() }
    repeat(2) { assertThat(vad.append(speech)).isEmpty() }
    repeat(10) { assertThat(vad.append(silence)).isEmpty() }
    val chunks = mutableListOf<ByteArray>()
    repeat(12) { chunks.addAll(vad.append(speech)) }
    assertThat(chunks).isEmpty()
    repeat(5) { chunks.addAll(vad.append(silence)) }
    assertThat(chunks).hasSize(1)
    assertThat(chunks.single()).hasSize(19 * 3200)
    assertThat(chunks.single().copyOfRange(0, 3200)).isEqualTo(silence)
  }

  @Test fun `VAD splits continuous speech with overlap and preserves partial input frames`() {
    val vad = TibetanAudioVadChunker()
    val speech = frame(3000)
    val chunks = mutableListOf<ByteArray>()
    repeat(65) {
      chunks.addAll(vad.append(speech.copyOfRange(0, 1599)))
      chunks.addAll(vad.append(speech.copyOfRange(1599, speech.size)))
    }
    assertThat(chunks).hasSize(1)
    assertThat(chunks.single()).hasSize(45 * 3200)
    assertThat(vad.flush()).hasSize(23 * 3200)
    assertThat(vad.flush()).isNull()
  }

  @Test fun `WAV header describes little endian mono PCM at sixteen kilohertz`() {
    val pcm = frame(3000)
    val wav = WavEncoder.encodePcm16Mono16k(pcm)
    val header = ByteBuffer.wrap(wav).order(ByteOrder.LITTLE_ENDIAN)
    assertThat(wav).hasSize(44 + pcm.size)
    assertThat(String(wav.copyOfRange(0, 4), Charsets.US_ASCII)).isEqualTo("RIFF")
    assertThat(String(wav.copyOfRange(8, 16), Charsets.US_ASCII)).isEqualTo("WAVEfmt ")
    assertThat(String(wav.copyOfRange(36, 40), Charsets.US_ASCII)).isEqualTo("data")
    assertThat(header.getInt(4)).isEqualTo(36 + pcm.size)
    assertThat(header.getInt(16)).isEqualTo(16)
    assertThat(header.getShort(20).toInt()).isEqualTo(1)
    assertThat(header.getShort(22).toInt()).isEqualTo(1)
    assertThat(header.getInt(24)).isEqualTo(16000)
    assertThat(header.getInt(28)).isEqualTo(32000)
    assertThat(header.getShort(32).toInt()).isEqualTo(2)
    assertThat(header.getShort(34).toInt()).isEqualTo(16)
    assertThat(header.getInt(40)).isEqualTo(pcm.size)
    assertThat(wav.copyOfRange(44, wav.size)).isEqualTo(pcm)
  }

  @Test fun `ordered buffer advances failed requests and ignores already emitted sequences`() {
    val buffer = OrderedResultBuffer<String>()
    assertThat(buffer.complete(3, "c")).isEmpty()
    assertThat(buffer.complete(1, "a")).containsExactly("a")
    assertThat(buffer.complete(2, null)).containsExactly("c")
    assertThat(buffer.complete(4, "d")).containsExactly("d")
    assertThat(buffer.complete(1, "duplicate")).isEmpty()
    buffer.reset()
    assertThat(buffer.complete(1, "new")).containsExactly("new")
  }

  companion object {
    fun frame(amplitude: Int): ByteArray = ByteBuffer.allocate(3200).order(ByteOrder.LITTLE_ENDIAN).apply {
      repeat(1600) { putShort((if (it % 2 == 0) amplitude else -amplitude).toShort()) }
    }.array()
  }
}
