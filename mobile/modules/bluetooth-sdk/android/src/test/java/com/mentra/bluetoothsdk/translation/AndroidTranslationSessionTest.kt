package com.mentra.bluetoothsdk.translation

import org.assertj.core.api.Assertions.assertThat
import org.junit.Test

class AndroidTranslationSessionTest {
  private val pairs = listOf(mapOf("source" to "*", "target" to "zh-TW"))
  private val store = GeminiApiKeyStore()
  private val fake = FakeClient()
  private val events = mutableListOf<Map<String, Any>>()
  private val unavailable = mutableListOf<String>()
  private val session = AndroidTranslationSession(store, { fake }, events::add, unavailable::add)

  @Test fun `probe resolves Android engine key language and network combinations`() {
    data class Case(val engine: String, val key: Boolean, val online: Boolean, val target: String,
      val available: Boolean, val reason: String)
    val cases = listOf(
      Case("auto", true, true, "zh-TW", true, "gemini-live"),
      Case("auto", true, false, "zh-TW", true, "gemini-live"),
      Case("auto", false, true, "zh-TW", false, "gemini-no-key"),
      Case("auto", true, true, "bo-IN", true, "gemini-live"),
      Case("auto", false, true, "bo-IN", false, "gemini-no-key"),
      Case("auto", true, false, "bo-IN", false, "gemini-offline"),
      Case("tibetan_in", true, true, "zh-TW", true, "gemini-live"),
      Case("tibetan_in", false, true, "zh-TW", false, "gemini-no-key"),
      Case("tibetan_in", true, false, "zh-TW", false, "gemini-offline"),
      Case("local", true, true, "zh-TW", false, "android-local-translation-unavailable"),
      Case("local", false, true, "bo-IN", false, "android-local-translation-unavailable"),
      Case("unknown", true, true, "zh-TW", false, "android-local-translation-unavailable"),
      Case("auto", true, true, "", false, "no-target"),
      Case("tibetan_in", true, true, "", false, "no-target"),
    )
    cases.forEach {
      store.setKey(if (it.key) "synthetic-key" else "")
      assertThat(session.probe(listOf(mapOf("source" to "bo-IN", "target" to it.target)), it.engine, it.online))
        .describedAs(it.toString()).isEqualTo(mapOf("available" to it.available, "reason" to it.reason))
    }
    assertThat(session.probe(emptyList(), "auto", true))
      .isEqualTo(mapOf("available" to false, "reason" to "no-target"))
  }

  @Test fun `keyed session starts requested engine and feeds microphone PCM`() {
    store.setKey("synthetic-key")
    session.setTranslation(true, pairs, "tibetan_in")
    val pcm = byteArrayOf(1, 2, 3, 4)

    session.acceptAudio(pcm)

    assertThat(fake.configurations).containsExactly(TranslationEngineMode.TIBETAN_IN to pairs)
    assertThat(fake.audio.single()).containsExactly(*pcm)
    assertThat(session.needsMicrophone).isTrue()
    assertThat(unavailable).isEmpty()
  }

  @Test fun `saving a key reengages an active unkeyed session without restart`() {
    session.setTranslation(true, pairs, "auto")
    assertThat(unavailable).containsExactly("gemini-no-key")
    assertThat(session.needsMicrophone).isFalse()

    val status = session.setKey("synthetic-key")

    assertThat(status).isEqualTo(mapOf("configured" to true, "source" to "keychain"))
    assertThat(fake.configurations).containsExactly(TranslationEngineMode.AUTO to pairs)
    assertThat(session.needsMicrophone).isTrue()
  }

  @Test fun `stop shuts down the session and stops audio even after a key update`() {
    store.setKey("synthetic-key")
    session.setTranslation(true, pairs, "auto")

    session.setTranslation(false, emptyList(), null)
    session.setKey("replacement-key")
    session.acceptAudio(byteArrayOf(1, 2))

    assertThat(fake.stops).isEqualTo(1)
    assertThat(fake.configurations).hasSize(1)
    assertThat(fake.audio).isEmpty()
    assertThat(session.needsMicrophone).isFalse()
  }

  @Test fun `clearing a key stops audio and reports the no key reason`() {
    store.setKey("synthetic-key")
    session.setTranslation(true, pairs, "auto")

    val status = session.setKey("")

    assertThat(status).isEqualTo(mapOf("configured" to false, "source" to "none"))
    assertThat(session.keyStatus()).isEqualTo(status)
    assertThat(fake.stops).isEqualTo(1)
    assertThat(session.needsMicrophone).isFalse()
    assertThat(unavailable).containsExactly("gemini-no-key")
  }

  @Test fun `local mode never starts Gemini when a key is saved`() {
    session.setTranslation(true, pairs, "local")

    session.setKey("synthetic-key")

    assertThat(fake.configurations).isEmpty()
    assertThat(session.needsMicrophone).isFalse()
    assertThat(unavailable).containsExactly("android-local-translation-unavailable")
  }

  @Test fun `client events retain their payload and unavailable signals reach the host`() {
    store.setKey("synthetic-key")
    session.setTranslation(true, pairs, "auto")
    val event = mapOf("text" to "Hello", "originalText" to "Hi", "isFinal" to true,
      "sourceLanguage" to "en-US", "targetLanguage" to "zh-TW", "utteranceId" to "u1",
      "provider" to "gemini-live")

    fake.onEvent?.invoke(event)
    fake.onUnavailable?.invoke()

    assertThat(events).containsExactly(event)
    assertThat(unavailable).containsExactly("gemini-unavailable")
  }

  @Test fun `late callbacks from a stopped session cannot reach JavaScript`() {
    store.setKey("synthetic-key")
    session.setTranslation(true, pairs, "auto")
    val lateEvent = fake.onEvent
    val lateUnavailable = fake.onUnavailable
    session.setTranslation(false, emptyList(), null)

    lateEvent?.invoke(mapOf("text" to "stale"))
    lateUnavailable?.invoke()

    assertThat(events).isEmpty()
    assertThat(unavailable).isEmpty()
  }

  @Test fun `failed configure reports unavailable and leaves microphone released`() {
    store.setKey("synthetic-key")
    fake.starts = false

    session.setTranslation(true, pairs, "auto")

    assertThat(unavailable).containsExactly("gemini-unavailable")
    assertThat(session.needsMicrophone).isFalse()
  }

  @Test fun `close releases the client executor resource`() {
    store.setKey("synthetic-key")
    session.setTranslation(true, pairs, "auto")

    session.close()

    assertThat(fake.closed).isTrue()
    assertThat(fake.stops).isEqualTo(1)
    assertThat(session.needsMicrophone).isFalse()
  }

  private class FakeClient : TranslationSessionClient {
    override var onEvent: ((Map<String, Any>) -> Unit)? = null
    override var onUnavailable: (() -> Unit)? = null
    val configurations = mutableListOf<Pair<TranslationEngineMode, List<Map<String, String>>>>()
    val audio = mutableListOf<ByteArray>()
    var starts = true
    var stops = 0
    var closed = false
    override fun configure(engine: TranslationEngineMode, pairs: List<Map<String, String>>): Boolean {
      configurations.add(engine to pairs)
      return starts
    }
    override fun acceptAudio(pcm: ByteArray) { audio.add(pcm.copyOf()) }
    override fun shutdown() { stops++ }
    override fun close() { closed = true }
  }
}
