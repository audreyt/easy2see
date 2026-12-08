package com.mentra.bluetoothsdk.translation

import java.util.Base64
import java.util.concurrent.TimeUnit
import okio.Buffer
import org.assertj.core.api.Assertions.assertThat
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Test

class GeminiClientTest {
  private val pairs = listOf(mapOf("source" to "*", "target" to "bo-IN"))

  @Test fun `configure rejects absent credentials empty targets and local mode`() {
    val transport = GeminiTestTransport()
    GeminiLiveTranslateClient(transport = transport.transport).use { client ->
      assertThat(client.configure(TranslationEngineMode.AUTO, pairs)).isFalse()
      assertThat(client.configure(TranslationEngineMode.AUTO, emptyList(), "key")).isFalse()
      assertThat(client.configure(TranslationEngineMode.LOCAL, pairs, "key")).isFalse()
      assertThat(client.isActive).isFalse()
      assertThat(transport.sockets).isEmpty()
    }
  }

  @Test fun `live setup authenticates in header and uses exact translation model schema`() {
    val transport = GeminiTestTransport()
    GeminiLiveTranslateClient(transport = transport.transport).use { client ->
      assertThat(client.configure(TranslationEngineMode.AUTO, pairs, "synthetic-key")).isTrue()
      val socket = transport.sockets.single()
      socket.open()
      client.isActive // Barrier for the listener's queued onOpen callback.
      assertThat(socket.request().url.toString()).isEqualTo(
        "https://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")
      assertThat(socket.request().url.query).isNull()
      assertThat(socket.request().header("x-goog-api-key")).isEqualTo("synthetic-key")
      val expected = JSONObject("""{"setup":{"model":"models/gemini-4-live-translate","generationConfig":{"responseModalities":["AUDIO"],"translationConfig":{"targetLanguageCode":"bo","echoTargetLanguage":true}},"inputAudioTranscription":{},"outputAudioTranscription":{},"sessionResumption":{}}}""")
      assertThat(jsonValue(JSONObject(socket.sent.single()))).isEqualTo(jsonValue(expected))
    }
  }

  @Test fun `PCM frames buffer to one hundred milliseconds and flush the exact tail`() {
    val transport = GeminiTestTransport()
    GeminiLiveTranslateClient(transport = transport.transport).use { client ->
      client.configure(TranslationEngineMode.AUTO, pairs, "key")
      val socket = transport.sockets.single()
      client.acceptAudio(ByteArray(3200)) // Audio before setup must be discarded.
      client.injectServerMessageForTesting(JSONObject("""{"setupComplete":{}}"""))
      val pcm = ByteArray(3217) { (it % 251).toByte() }
      client.acceptAudio(pcm.copyOfRange(0, 3199))
      client.isActive
      assertThat(socket.sent).isEmpty()
      client.acceptAudio(pcm.copyOfRange(3199, pcm.size))
      client.isActive
      assertThat(socket.sent).hasSize(1)
      client.flushPendingAudio()
      assertThat(socket.sent).hasSize(3)
      val first = JSONObject(socket.sent[0]).getJSONObject("realtimeInput").getJSONObject("audio")
      assertThat(first.getString("mimeType")).isEqualTo("audio/pcm;rate=16000")
      assertThat(Base64.getDecoder().decode(first.getString("data"))).isEqualTo(pcm.copyOfRange(0, 3200))
      val tail = JSONObject(socket.sent[1]).getJSONObject("realtimeInput").getJSONObject("audio")
      assertThat(Base64.getDecoder().decode(tail.getString("data"))).isEqualTo(pcm.copyOfRange(3200, pcm.size))
      assertThat(JSONObject(socket.sent[2]).getJSONObject("realtimeInput").getBoolean("audioStreamEnd")).isTrue()
    }
  }

  @Test fun `goAway commits an open turn and promotes resumed standby before closing active`() {
    val transport = GeminiTestTransport()
    GeminiLiveTranslateClient(transport = transport.transport).use { client ->
      val emitted = mutableListOf<Map<String, Any>>()
      val rotations = mutableListOf<Pair<String?, String?>>()
      client.onEvent = { emitted.add(it) }
      client.onProactiveGoAwayReconnect = { time, handle -> rotations.add(time to handle) }
      client.configure(TranslationEngineMode.AUTO, pairs, "key")
      val old = transport.sockets.single()
      client.injectServerMessageForTesting(JSONObject("""{"setupComplete":{}}"""))
      client.injectServerMessageForTesting(JSONObject("""{"sessionResumptionUpdate":{"resumable":true,"newHandle":"resume-handle-abc123"}}"""))
      client.injectServerMessageForTesting(JSONObject("""{"serverContent":{"inputTranscription":{"text":"大家好","languageCode":"zh-Hant"},"outputTranscription":{"text":"སྐུ་ཁམས་བཟང་།"}}}"""))
      assertThat(emitted.last()["isFinal"]).isEqualTo(false)
      client.injectServerMessageForTesting(JSONObject("""{"goAway":{"timeLeft":"30s"}}"""))
      assertThat(emitted.last()["text"]).isEqualTo("སྐུ་ཁམས་བཟང་།")
      assertThat(emitted.last()["isFinal"]).isEqualTo(true)
      assertThat(rotations).containsExactly("30s" to "resume-handle-abc123")
      assertThat(client.isProactiveRotationInFlight).isTrue()
      assertThat(client.isWebSocketReady).isTrue()
      assertThat(old.canceled).isFalse()
      val standby = transport.sockets.last()
      standby.open()
      client.isActive
      assertThat(JSONObject(standby.sent.single()).getJSONObject("setup").getJSONObject("sessionResumption").getString("handle"))
        .isEqualTo("resume-handle-abc123")
      client.injectServerMessageForTesting(JSONObject("""{"setupComplete":{}}"""), fromStandby = true)
      assertThat(client.isProactiveRotationInFlight).isFalse()
      assertThat(client.isWebSocketReady).isTrue()
      assertThat(old.canceled).isTrue()
      client.acceptAudio(ByteArray(3200))
      client.isActive
      assertThat(standby.sent).hasSize(2)
    }
  }

  @Test fun `failed standby preserves active transcription and stale sockets cannot emit`() {
    val transport = GeminiTestTransport()
    GeminiLiveTranslateClient(transport = transport.transport).use { client ->
      val events = mutableListOf<Map<String, Any>>()
      client.onEvent = events::add
      client.configure(TranslationEngineMode.AUTO, pairs, "key")
      client.injectServerMessageForTesting(JSONObject("""{"setupComplete":{}}"""))
      client.injectServerMessageForTesting(JSONObject("""{"goAway":{}}"""))
      val standby = transport.sockets.last()
      standby.fail()
      assertThat(client.isProactiveRotationInFlight).isFalse()
      assertThat(client.isWebSocketReady).isTrue()
      client.shutdown()
      transport.sockets.first().receive("""{"serverContent":{"outputTranscription":{"text":"stale"}}}""")
      assertThat(client.isActive).isFalse()
      assertThat(events).isEmpty()
    }
  }

  @Test fun `active failure during rotation waits for standby and ignores standby content`() {
    val transport = GeminiTestTransport()
    GeminiLiveTranslateClient(transport = transport.transport).use { client ->
      val events = mutableListOf<Map<String, Any>>()
      client.onEvent = events::add
      client.configure(TranslationEngineMode.AUTO, pairs, "key")
      client.injectServerMessageForTesting(JSONObject("""{"setupComplete":{}}"""))
      client.injectServerMessageForTesting(JSONObject("""{"goAway":{}}"""))
      client.injectServerMessageForTesting(JSONObject("""{"serverContent":{"outputTranscription":{"text":"duplicate"}}}"""), true)
      transport.sockets.first().fail()
      assertThat(client.isWebSocketReady).isFalse()
      assertThat(client.isProactiveRotationInFlight).isTrue()
      client.injectServerMessageForTesting(JSONObject("""{"setupComplete":{}}"""), true)
      assertThat(client.isWebSocketReady).isTrue()
      assertThat(events).isEmpty()
    }
  }

  @Test fun `REST schema embeds WAV and response delivery stays in speech order across failures`() {
    val transport = GeminiTestTransport()
    GeminiLiveTranslateClient(transport = transport.transport).use { client ->
      val events = mutableListOf<Map<String, Any>>()
      client.onEvent = events::add
      client.configure(TranslationEngineMode.TIBETAN_IN, listOf(mapOf("target" to "zh-TW")), "key")
      repeat(3) { phrase(client) }
      val request = transport.calls.first().request()
      assertThat(request.url.toString()).isEqualTo("https://generativelanguage.googleapis.com/v1beta/models/gemini-4-hydrogen:generateContent")
      assertThat(request.header("x-goog-api-key")).isEqualTo("key")
      assertThat(request.method).isEqualTo("POST")
      assertThat(transport.calls.first().timeout().timeoutNanos()).isEqualTo(TimeUnit.SECONDS.toNanos(18))
      val body = JSONObject(Buffer().also { requireNotNull(request.body).writeTo(it) }.readUtf8())
      val parts = body.getJSONArray("contents").getJSONObject(0).getJSONArray("parts")
      assertThat(parts.getJSONObject(0).getString("text")).isEqualTo(
        "Transcribe this spoken Tibetan (bo) audio accurately into Tibetan Unicode script and translate it into natural Taiwan Traditional Chinese (繁體中文, zh-TW). If the audio contains only silence or non-speech background noise, return empty strings for both fields. Return strictly valid JSON with keys \"bo\" and \"translation\".")
      val inline = parts.getJSONObject(1).getJSONObject("inline_data")
      assertThat(inline.getString("mime_type")).isEqualTo("audio/wav")
      val wav = Base64.getDecoder().decode(inline.getString("data"))
      assertThat(String(wav.copyOfRange(0, 4), Charsets.US_ASCII)).isEqualTo("RIFF")
      assertThat(jsonValue(body.getJSONObject("generationConfig"))).isEqualTo(jsonValue(JSONObject("""{"temperature":0,"responseMimeType":"application/json","responseSchema":{"type":"OBJECT","properties":{"bo":{"type":"STRING"},"translation":{"type":"STRING"}},"required":["bo","translation"]},"thinkingConfig":{"thinkingBudget":0}}""")))
      transport.calls[2].respond(restResponse("三"))
      transport.calls[0].respond(restResponse("一"))
      assertThat(client.isActive).isTrue()
      assertThat(events.map { it["text"] }).containsExactly("一")
      transport.calls[1].fail()
      client.waitForInFlightRestRequests().get(2, TimeUnit.SECONDS)
      assertThat(events.map { it["text"] }).containsExactly("一", "三")
      events.forEach {
        assertThat(it["sourceLanguage"]).isEqualTo("bo")
        assertThat(it["provider"]).isEqualTo("gemini-tibetan-in")
        assertThat(it["targetLanguage"]).isEqualTo("zh-TW")
        assertThat(it["isFinal"]).isEqualTo(true)
        assertThat(it["originalText"]).isEqualTo("བོད")
      }
    }
  }

  @Test fun `REST backpressure drops excess phrases and shutdown cancels old generation`() {
    val transport = GeminiTestTransport()
    GeminiLiveTranslateClient(transport = transport.transport).use { client ->
      val events = mutableListOf<Map<String, Any>>()
      client.onEvent = events::add
      client.configure(TranslationEngineMode.TIBETAN_IN, pairs, "key")
      repeat(4) { phrase(client) }
      assertThat(transport.calls).hasSize(3)
      client.shutdown()
      assertThat(transport.calls.all { it.isCanceled() }).isTrue()
      transport.calls.forEach { it.respond(restResponse("stale")) }
      client.isActive
      assertThat(events).isEmpty()
    }
  }

  @Test fun `REST parser accepts raw fenced and missing fields but rejects invalid types`() {
    val tibetan = "སྐུ་ཁམས་བཟང་།"
    listOf("""{"bo":"$tibetan","translation":"您好。"}""",
      "```json\n{\"bo\":\"$tibetan\",\"translation\":\"您好。\"}\n```").forEach {
      val payload = envelope(it).toByteArray()
      assertThat(GeminiLiveTranslateClient.parseTibetanRestResponse(payload)).isEqualTo(tibetan to "您好。")
    }
    assertThat(GeminiLiveTranslateClient.parseTibetanRestResponse(envelope("{}").toByteArray())).isEqualTo("" to "")
    listOf("{}", "invalid", envelope("""{"bo":5}""")).forEach {
      assertThat(GeminiLiveTranslateClient.parseTibetanRestResponse(it.toByteArray())).isNull()
    }
  }

  @Test fun `acceptAudio never throws on an interrupted thread or after close and isolates caller buffer`() {
    val transport = GeminiTestTransport()
    val client = GeminiLiveTranslateClient(transport = transport.transport)
    client.configure(TranslationEngineMode.AUTO, pairs, "key")
    val socket = transport.sockets.single()
    client.injectServerMessageForTesting(JSONObject("""{"setupComplete":{}}"""))

    val original = ByteArray(3200) { (it % 251).toByte() }
    val callerBuffer = original.copyOf()
    val threadError = arrayOfNulls<Throwable>(1)
    val audioThread = Thread {
      try {
        Thread.currentThread().interrupt()
        client.acceptAudio(callerBuffer)
        // Mutate immediately after acceptAudio returns to verify defensive copying.
        callerBuffer.fill(0x7f)
      } catch (t: Throwable) {
        threadError[0] = t
      }
    }
    audioThread.start()
    audioThread.join(2000)

    assertThat(threadError[0]).isNull()
    client.isActive // Drain async dispatch on the serial queue.
    assertThat(socket.sent).hasSize(1)
    val sentAudio = JSONObject(socket.sent.single()).getJSONObject("realtimeInput").getJSONObject("audio")
    assertThat(Base64.getDecoder().decode(sentAudio.getString("data"))).isEqualTo(original)

    client.close()
    // Late audio arriving after shutdown/close must be ignored without RejectedExecutionException.
    client.acceptAudio(original)
  }

  companion object {
    private fun jsonValue(value: Any): Any = when (value) {
      is JSONObject -> value.keys().asSequence().associateWith { jsonValue(value.get(it)) }
      is JSONArray -> (0 until value.length()).map { jsonValue(value.get(it)) }
      else -> value
    }
    fun phrase(client: GeminiLiveTranslateClient) {
      repeat(5) { client.acceptAudio(GeminiSupportTest.frame(3000)) }
      repeat(5) { client.acceptAudio(GeminiSupportTest.frame(0)) }
      client.isActive
    }
    fun restResponse(text: String) = envelope(JSONObject().put("bo", "བོད").put("translation", text).toString())
    private fun envelope(text: String) = JSONObject().put("candidates", JSONArray().put(JSONObject()
      .put("content", JSONObject().put("parts", JSONArray().put(JSONObject().put("text", text)))))).toString()
  }
}
