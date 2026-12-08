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

  @Test fun `rejection and lifecycle logs carry server codes without leaking key bytes`() {
    val closeLogs = mutableListOf<String>()
    val closeTransport = GeminiTestTransport()
    keyedClient(closeTransport, closeLogs::add).use { client ->
      client.configure(TranslationEngineMode.AUTO, listOf(mapOf("target" to "zh-TW")))
      closeTransport.sockets.single().open()
      closeTransport.sockets.single().closing(1008, "API key not valid: synthetic-key\nextra")
      client.isActive
    }
    assertThat(closeLogs).anyMatch { it.contains("configure engine=auto target=zh-TW keyLen=13") }
    assertThat(closeLogs).anyMatch { it.contains("WS open target=zh-TW") }
    assertThat(closeLogs).anyMatch { it.contains("WS closing code=1008 reason=API key not valid: [redacted] extra") }
    assertThat(closeLogs).anyMatch { it.contains("WS rejected (close=1008)") }
    assertThat(closeLogs.none { it.contains("synthetic-key") }).isTrue()

    val httpLogs = mutableListOf<String>()
    val httpTransport = GeminiTestTransport()
    keyedClient(httpTransport, httpLogs::add).use { client ->
      client.configure(TranslationEngineMode.AUTO, listOf(mapOf("target" to "zh-TW")))
      httpTransport.sockets.single().refuse(403, """{"error":{"message":"Forbidden for synthetic-key"}}""")
      client.isActive
    }
    assertThat(httpLogs).anyMatch { it.contains("WS failure http=403") && it.contains("[redacted]") }
    assertThat(httpLogs).anyMatch { it.contains("WS rejected (http=403)") }
    assertThat(httpLogs.none { it.contains("synthetic-key") }).isTrue()
  }

  @Test fun `inactivity close 1008 after setupComplete reconnects cleanly without reporting unavailable`() {
    val transport = GeminiTestTransport()
    keyedClient(transport).use { client ->
      val session = GeminiSessionClient(client)
      var unavailable = 0
      session.onUnavailable = { unavailable++ }
      session.configure(TranslationEngineMode.AUTO, listOf(mapOf("target" to "zh-TW")))
      val first = transport.sockets.single()
      first.open()
      first.receive("""{"setupComplete":{}}""")
      first.receive("""{"sessionResumptionUpdate":{"resumable":true,"newHandle":"stale-handle"}}""")
      client.isActive
      assertThat(client.isWebSocketReady).isTrue()
      assertThat(client.storedResumeHandle).isEqualTo("stale-handle")

      first.closing(1008, "Session closed due to client inactivity.")
      client.waitForReconnect(transport, 2)
      val second = transport.sockets.last()
      second.open()
      second.receive("""{"setupComplete":{}}""")
      client.isActive

      assertThat(unavailable).isZero()
      assertThat(client.isWebSocketReady).isTrue()
      assertThat(client.storedResumeHandle).isNull()
      // Fresh reconnect must not re-send the inactivity-closed session's handle.
      val setup = org.json.JSONObject(second.sent.single()).getJSONObject("setup")
      assertThat(setup.getJSONObject("sessionResumption").has("handle")).isFalse()
    }
  }

  @Test fun `modelTurn audio chunks are skipped cleanly while outputTranscription streams`() {
    val transport = GeminiTestTransport()
    keyedClient(transport).use { client ->
      val events = mutableListOf<Map<String, Any>>()
      client.onEvent = events::add
      client.configure(TranslationEngineMode.AUTO, listOf(mapOf("target" to "zh-TW")))
      client.injectServerMessageForTesting(org.json.JSONObject("""{"setupComplete":{}}"""))
      client.injectServerMessageForTesting(org.json.JSONObject(
        """{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"AAAAAAAAAAAAAAAA"}}]}}}"""
      ))
      assertThat(events).isEmpty()
      client.injectServerMessageForTesting(org.json.JSONObject(
        """{"serverContent":{"inputTranscription":{"text":"Hello","languageCode":"en"}}}"""
      ))
      client.injectServerMessageForTesting(org.json.JSONObject(
        """{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"BBBBBBBBBBBBBBBB"}}]},"outputTranscription":{"text":"你好"}}}"""
      ))
      client.injectServerMessageForTesting(org.json.JSONObject("""{"serverContent":{"turnComplete":true}}"""))
      assertThat(events).hasSize(3)
      assertThat(events.map { it["isFinal"] }).containsExactly(false, false, true)
      assertThat(events.last()["text"]).isEqualTo("你好")
      assertThat(events.last()["originalText"]).isEqualTo("Hello")
    }
  }

  private fun keyedClient(transport: GeminiTestTransport, log: (String) -> Unit = {}) = GeminiLiveTranslateClient(
    keyStore = GeminiApiKeyStore().apply { setKey("synthetic-key") },
    transport = transport.transport,
    log = log,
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
