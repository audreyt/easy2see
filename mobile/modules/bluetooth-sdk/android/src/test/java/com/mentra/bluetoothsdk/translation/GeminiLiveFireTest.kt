package com.mentra.bluetoothsdk.translation

import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.assertj.core.api.Assertions.assertThat
import org.junit.Assume.assumeTrue
import org.junit.Test

class GeminiLiveFireTest {
  @Test fun `live Gemini endpoints translate Chinese and Tibetan fixtures when key is configured`() {
    val key = System.getenv("GEMINI_API_KEY")
    assumeTrue("GEMINI_API_KEY is not set; live-fire Gemini translation test skipped.", !key.isNullOrBlank())
    val fixtures = requireNotNull(System.getenv("GEMINI_LIVE_FIXTURE_DIR")) {
      "Set GEMINI_LIVE_FIXTURE_DIR to the Swift live-fire PCM fixture directory when providing GEMINI_API_KEY."
    }
    val chinese = File(fixtures, "fixture-b-zhtw.pcm").readBytes()
    val tibetan = File(fixtures, "fixture-c-bo-16k.pcm").readBytes()
    GeminiLiveTranslateClient().use { client ->
      val ready = CountDownLatch(1)
      val final = CountDownLatch(1)
      val events = CopyOnWriteArrayList<Map<String, Any>>()
      client.onWebSocketReady = { ready.countDown() }
      client.onEvent = {
        events.add(it)
        if (it["isFinal"] == true && (it["text"] as? String).orEmpty().isNotEmpty()) final.countDown()
      }
      assertThat(client.configure(TranslationEngineMode.AUTO, listOf(mapOf("target" to "bo-IN")), key)).isTrue()
      assertThat(ready.await(20, TimeUnit.SECONDS)).describedAs("Live WS setup completes").isTrue()
      chinese.take(12 * 32000).toByteArray().asList().chunked(3200).forEach { client.acceptAudio(it.toByteArray()) }
      repeat(20) { client.acceptAudio(ByteArray(3200)) }
      client.flushPendingAudio()
      assertThat(final.await(30, TimeUnit.SECONDS)).describedAs("Live WS produces a final translation").isTrue()
      client.shutdown()
      val wsText = events.joinToString("") { it["text"] as? String ?: "" }
      assertThat(wsText.any { it.code in 0x0f00..0x0fff }).isTrue()
      assertThat(events.map { it["targetLanguage"] }.toSet()).containsExactly("bo-IN")
      assertThat(events.map { it["provider"] }.toSet()).containsExactly("gemini-live")
      assertThat(wsText.none { it.code in 0x1c50..0x1c7f || it.code in 0x0530..0x058f }).isTrue()
      events.clear()
      client.onEvent = { events.add(it) }
      assertThat(client.configure(TranslationEngineMode.TIBETAN_IN, listOf(mapOf("target" to "zh-TW")), key)).isTrue()
      tibetan.asList().chunked(3200).forEach { client.acceptAudio(it.toByteArray()) }
      client.flushPendingAudio()
      client.waitForInFlightRestRequests().get(60, TimeUnit.SECONDS)
      assertThat(events.size).isGreaterThanOrEqualTo(2)
      assertThat(events.joinToString("") { it["originalText"] as? String ?: "" }.any { it.code in 0x0f00..0x0fff }).isTrue()
      val translated = events.joinToString("") { it["text"] as? String ?: "" }
      assertThat(listOf("丹增", "台灣", "臺灣", "藏").any(translated::contains)).isTrue()
      events.forEach {
        assertThat(it["provider"]).isEqualTo("gemini-tibetan-in")
        assertThat(it["sourceLanguage"]).isEqualTo("bo")
        assertThat(it["targetLanguage"]).isEqualTo("zh-TW")
        assertThat(it["isFinal"]).isEqualTo(true)
      }
    }
  }
}
