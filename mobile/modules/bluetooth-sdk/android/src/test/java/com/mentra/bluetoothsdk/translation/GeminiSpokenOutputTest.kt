package com.mentra.bluetoothsdk.translation

import android.media.AudioDeviceInfo
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import org.assertj.core.api.Assertions.assertThat
import org.json.JSONObject
import org.junit.After
import org.junit.Test

class GeminiSpokenOutputTest {
  private val glasses = GeminiGlasses("AA:BB:CC:DD:EE:01", "MemoMind One 1234")
  private val transport = GeminiTestTransport()
  private val keyStore = GeminiApiKeyStore().apply { setKey("synthetic-key") }
  private val events = mutableListOf<Map<String, Any>>()
  private val unavailable = mutableListOf<String>()
  private val pairs = listOf(mapOf("target" to "zh-TW"))
  private val samples = LinkedBlockingQueue<Int>()
  private val tracks = LinkedBlockingQueue<TestTrack>()
  @Volatile private var routed = true
  private val output = GeminiSpokenOutput { _, changed ->
    TestTrack(changed).also { tracks.add(it) }
  }
  private val client = GeminiLiveTranslateClient(keyStore = keyStore, transport = transport.transport)
    .apply { spokenOutput = output }
  private val session = AndroidTranslationSession(keyStore, { GeminiSessionClient(client) },
    events::add, unavailable::add)

  private inner class TestTrack(val changed: () -> Unit) : GeminiPcmTrack {
    val closed = CountDownLatch(1)
    override fun isRoutedTo(glasses: GeminiGlasses) = routed
    override fun write(pcm: ByteBuffer): Int {
      // Accept one sample per write to exercise nonblocking short writes.
      samples.add(pcm.get().toInt())
      samples.add(pcm.get().toInt())
      return 2
    }
    override fun close() = closed.countDown()
  }

  private fun start() {
    session.setTranslation(true, pairs, "auto")
    client.injectServerMessageForTesting(JSONObject("""{"setupComplete":{}}"""))
  }

  private fun send(content: String, standby: Boolean = false) =
    client.injectServerMessageForTesting(JSONObject("""{"serverContent":{$content}}"""), standby)

  private fun part(data: String, type: String = "audio/pcm;rate=24000") =
    """{"inlineData":{"mimeType":"$type","data":"$data"}}"""

  private fun audio(data: String) = """"modelTurn":{"parts":[${part(data)}]}"""
  private fun sample() = requireNotNull(samples.poll(2, TimeUnit.SECONDS))
  private fun nextTrack() = requireNotNull(tracks.poll(2, TimeUnit.SECONDS))

  @After fun close() = session.close()

  @Test fun `direct Live session uses the runtime key in a header and clearing it stops playback`() {
    session.setKey("")
    session.setTranslation(true, pairs, "auto")
    assertThat(transport.sockets).isEmpty()
    assertThat(unavailable).containsExactly("gemini-no-key")

    session.setKey("  offline-fixture  ")
    val socket = transport.sockets.single()
    assertThat(socket.request().header("x-goog-api-key")).isEqualTo("offline-fixture")
    assertThat(socket.request().url.query).isNull()
    socket.open()
    socket.receive("""{"setupComplete":{}}""")
    assertThat(client.isWebSocketReady).isTrue()
    assertThat(socket.sent.single()).doesNotContain("offline-fixture")
    output.enabled = true
    output.glasses = glasses
    socket.receive("""{"serverContent":{${audio("AQI=")}}}""")
    assertThat(listOf(sample(), sample())).containsExactly(1, 2)
    val active = nextTrack()

    session.setKey("")
    assertThat(socket.canceled).isTrue()
    assertThat(active.closed.count).isZero()
    assertThat(session.needsMicrophone).isFalse()
    assertThat(session.keyStatus()).isEqualTo(mapOf("configured" to false, "source" to "none"))
  }

  @Test fun `only the connected MemoMind A2DP identity is eligible`() {
    val a2dp = AudioDeviceInfo.TYPE_BLUETOOTH_A2DP
    assertThat(glasses.matches(a2dp, glasses.address.lowercase(), "Bluetooth")).isTrue()
    assertThat(glasses.matches(a2dp, "AA:BB:CC:DD:EE:02", glasses.name)).isFalse()
    assertThat(glasses.matches(a2dp, "", glasses.name)).isTrue()
    assertThat(glasses.matches(a2dp, "", "MemoMind One 12345")).isFalse()
    assertThat(glasses.matches(a2dp, "", "Headphones")).isFalse()
    assertThat(glasses.matches(AudioDeviceInfo.TYPE_BLUETOOTH_SCO, glasses.address, glasses.name)).isFalse()
    assertThat(glasses.matches(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER, glasses.address, glasses.name)).isFalse()
  }

  @Test fun `default off disconnected and standby frames never reach playback while captions continue`() {
    start()
    output.glasses = glasses
    send(audio("AQI=") + ""","inputTranscription":{"text":"hello"}""")
    output.glasses = null
    output.enabled = true
    send(audio("AwQ=") + ""","outputTranscription":{"text":"hi"}""")
    output.glasses = glasses
    send(audio("BQY="), standby = true)
    send(audio("Bwg=") + ""","turnComplete":true""")

    assertThat(listOf(sample(), sample())).containsExactly(7, 8)
    assertThat(events.map { it["text"] }).containsExactly("", "hi", "hi")
    assertThat(events.last()["originalText"]).isEqualTo("hello")
    assertThat(events.last()["isFinal"]).isEqualTo(true)
  }

  @Test fun `audio-only parts stream in order and bad PCM never blocks independent text events`() {
    output.enabled = true
    output.glasses = glasses
    start()
    send(""""inputTranscription":{"text":"source"}""")
    send(""""modelTurn":{"parts":[${part("???")},${part("CQ==")},${part("CQo=", "audio/wav")},
      ${part("CQo=", "audio/pcm;rate=16000")},${part("AQIDBA==")},${part("BQY=", "audio/pcm")}]}""")
    send(""""outputTranscription":{"text":"translated"},"turnComplete":true""")

    assertThat(List(6) { sample() }).containsExactly(1, 2, 3, 4, 5, 6)
    assertThat(events.map { it["text"] }).containsExactly("", "translated", "translated")
    assertThat(events.last()["originalText"]).isEqualTo("source")
  }

  @Test fun `wrong initial route drops audio and route change immediately releases an idle track`() {
    output.enabled = true
    output.glasses = glasses
    start()
    routed = false
    send(audio("AQI="))
    assertThat(nextTrack().closed.await(2, TimeUnit.SECONDS)).isTrue()
    routed = true
    send(audio("AwQ="))
    assertThat(listOf(sample(), sample())).containsExactly(3, 4)
    val old = nextTrack()
    routed = false
    old.changed()
    assertThat(old.closed.count).isZero()

    routed = true
    send(audio("BQY="))
    assertThat(listOf(sample(), sample())).containsExactly(5, 6)
    routed = false
    old.changed()
    val current = nextTrack()
    assertThat(current.closed.count).isEqualTo(1L)
    send(audio("Bwg="))
    assertThat(current.closed.await(2, TimeUnit.SECONDS)).isTrue()
    assertThat(samples).isEmpty()
  }

  @Test fun `interruption disable disconnect restart socket failure and teardown discard buffered speech`() {
    val stops = listOf<() -> Unit>(
      { send(audio("CQo=") + ""","interrupted":true""") },
      { output.interrupted = true },
      { output.enabled = false },
      { output.glasses = null },
      { session.setTranslation(true, pairs, "auto") },
      { transport.sockets.last().fail(); client.isWebSocketReady },
      { session.close() },
    )
    stops.forEachIndexed { index, stop ->
      output.enabled = true
      output.interrupted = false
      output.glasses = glasses
      start()
      send(audio("AQI="))
      assertThat(listOf(sample(), sample())).containsExactly(1, 2)
      val active = nextTrack()
      stop()
      assertThat(active.closed.count).describedAs("stop $index").isZero()
    }
    assertThat(samples).isEmpty()
  }
}
