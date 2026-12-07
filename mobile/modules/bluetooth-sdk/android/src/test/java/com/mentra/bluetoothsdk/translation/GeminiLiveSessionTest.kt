package com.mentra.bluetoothsdk.translation

import org.assertj.core.api.Assertions.assertThat
import org.junit.Test

class GeminiLiveSessionTest {
  @Test fun `server boolean fields reject string coercion before committing a turn`() {
    val transport = GeminiTestTransport()
    GeminiLiveTranslateClient(transport = transport.transport).use { client ->
      val events = mutableListOf<Map<String, Any>>()
      client.onEvent = events::add
      client.configure(TranslationEngineMode.AUTO, listOf(mapOf("target" to "en-US")), "synthetic-key")
      client.injectServerMessageForTesting(org.json.JSONObject("""{"sessionResumptionUpdate":{"resumable":"true","newHandle":"invalid"}}"""))
      assertThat(client.storedResumeHandle).isNull()
      client.injectServerMessageForTesting(org.json.JSONObject("""{"serverContent":{"outputTranscription":{"text":"hello"},"turnComplete":"true","interrupted":"true"}}"""))
      assertThat(events.map { it["isFinal"] }).containsExactly(false)
      client.injectServerMessageForTesting(org.json.JSONObject("""{"serverContent":{"interrupted":true}}"""))
      assertThat(events.map { it["isFinal"] }).containsExactly(false, true)
      assertThat(events.last()["text"]).isEqualTo("hello")
    }
  }

  @Test fun `offline Tibetan target reports unavailable and restored setup clears it`() {
    val transport = GeminiTestTransport()
    GeminiSerialQueue().use { queue ->
      queue.sync {
        val states = mutableListOf<Boolean>()
        val session = GeminiLiveSession(queue, transport) {}
        session.onFallback = states::add
        session.start("bo-IN", "synthetic-key")
        session.networkChanged(false)
        session.networkChanged(false)
        assertThat(states).containsExactly(true)
        val old = transport.sockets.single()
        session.networkChanged(true)
        assertThat(old.canceled).isTrue()
        assertThat(transport.sockets).hasSize(2)
        session.message("""{"setupComplete":{}}""")
        assertThat(states).containsExactly(true, false)
        assertThat(session.ready).isTrue()
        session.stop()
      }
    }
  }

  @Test fun `shutdown clears unavailable state and old generation callbacks stay inert`() {
    val transport = GeminiTestTransport()
    GeminiSerialQueue().use { queue ->
      val states = mutableListOf<Boolean>()
      val session = queue.sync {
        GeminiLiveSession(queue, transport) {}.also {
          it.onFallback = states::add
          it.start("zh-TW", "synthetic-key")
          it.networkChanged(false)
          it.stop()
        }
      }
      val old = transport.sockets.single()
      old.receive("""{"setupComplete":{}}""")
      old.fail()
      queue.sync {
        assertThat(states).containsExactly(true, false)
        assertThat(session.ready).isFalse()
        assertThat(transport.sockets).hasSize(1)
      }
    }
  }
}
