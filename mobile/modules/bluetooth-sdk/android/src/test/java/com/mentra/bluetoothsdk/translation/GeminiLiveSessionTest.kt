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

  @Test fun `a slow or dropped socket keeps reconnecting and never reports the session unavailable`() {
    val transport = GeminiTestTransport()
    keyedClient(transport).use { client ->
      val session = GeminiSessionClient(client)
      var unavailable = 0
      session.onUnavailable = { unavailable++ }
      session.configure(TranslationEngineMode.AUTO, listOf(mapOf("target" to "zh-TW")))
      transport.sockets.single().fail()
      client.waitForReconnect(transport, 2)
      transport.sockets.last().fail()
      client.waitForReconnect(transport, 3)
      assertThat(client.isUsingFallback).isTrue()

      transport.sockets.last().receive("""{"setupComplete":{}}""")
      client.isActive // drain the serial queue
      assertThat(client.isWebSocketReady).isTrue()
      assertThat(unavailable).isZero()
    }
  }

  @Test fun `a refused key stops the session and reports it unavailable once`() {
    for (refuse in listOf<(GeminiTestTransport.Socket) -> Unit>({ it.closing(1007, "API key not valid") }, { it.refuse(403) })) {
      val transport = GeminiTestTransport()
      keyedClient(transport).use { client ->
        val session = GeminiSessionClient(client)
        var unavailable = 0
        session.onUnavailable = { unavailable++ }
        session.configure(TranslationEngineMode.AUTO, listOf(mapOf("target" to "zh-TW")))
        refuse(transport.sockets.single())
        client.isActive // drain the serial queue
        Thread.sleep(700)
        client.isActive
        assertThat(unavailable).isEqualTo(1)
        assertThat(transport.sockets).hasSize(1)
        assertThat(client.isWebSocketReady).isFalse()
      }
    }
  }

  private fun keyedClient(transport: GeminiTestTransport) = GeminiLiveTranslateClient(
    keyStore = GeminiApiKeyStore().apply { setKey("synthetic-key") },
    transport = transport.transport,
  )

  private fun GeminiLiveTranslateClient.waitForReconnect(transport: GeminiTestTransport, sockets: Int) {
    val deadline = System.currentTimeMillis() + 5000
    while (transport.sockets.size < sockets && System.currentTimeMillis() < deadline) {
      isActive // drain the serial queue
      Thread.sleep(20)
    }
    assertThat(transport.sockets).hasSize(sockets)
  }
}
