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

  @Test fun `a Sotto installation without additional models only starts English to Taiwan Mandarin`() {
    val local = FakeLocalPipeline()
    val offline = AndroidTranslationSession(store, { error("Cloud client opened") }, events::add,
      unavailable::add, { local }, sottoOnly = true, bundledTargets = emptySet())
    store.setKey("previous-key")
    assertThat(offline.setKey("ignored")["configured"]).isEqualTo(false)
    assertThat(store.resolveKey()).isEqualTo("previous-key")
    offline.setTranslation(true, pairs, "auto")
    offline.setTranslation(true, pairs, "tibetan_in")
    offline.setTranslation(true, listOf(mapOf("target" to "en")), "local")
    assertThat(local.starts).isEmpty()
    assertThat(unavailable).hasSize(3)
    offline.setTranslation(true, pairs, "local")
    assertThat(local.starts).containsExactly("zh-TW" to false)
    offline.close()
  }

  @Test fun `bundled Mandarin speech permits local English output and never opens cloud`() {
    val local = FakeLocalPipeline()
    val offline = AndroidTranslationSession(store, { error("Cloud client opened") }, events::add,
      unavailable::add, { local }, sottoOnly = true, bundledTargets = setOf("en"))
    val english = listOf(mapOf("target" to "en"))
    offline.setTranslation(true, english, "auto")
    offline.setTranslation(true, listOf(mapOf("target" to "xx")), "local")
    assertThat(local.starts).isEmpty()
    offline.setTranslation(true, english, "local")
    assertThat(local.starts).containsExactly("en" to false)
    offline.close()
  }

  @Test fun `regional BCP-47 wire tags probe available and reach the local pipeline verbatim`() {
    // extraTargets/bundledTargets hold normalized picker keys (nb-NO -> no, fil-PH -> tl,
    // iw-IL -> he, in-ID -> id); the tag handed to the pipeline must stay exactly as sent.
    val pickerKeys = setOf("fr", "es", "en", "bo", "no", "tl", "he", "id", "zh-CN")
    val local = FakeLocalPipeline(pickerKeys)
    val offline = AndroidTranslationSession(store, { error("Cloud client opened") }, events::add,
      unavailable::add, { local }, sottoOnly = true, bundledTargets = pickerKeys)
    val wires = listOf("fr-FR", "es-ES", "en-US", "bo-IN", "nb-NO", "fil-PH", "iw-IL", "in-ID",
      "zh-Hant-TW", "zh-TW", "zh-CN")
    for (wire in wires) {
      val pairs = listOf(mapOf("target" to wire))
      assertThat(offline.probe(pairs, "local", false)["available"])
        .describedAs("probe available for $wire").isEqualTo(true)
      offline.setTranslation(true, pairs, "local")
      assertThat(local.starts.last()).describedAs("start tag for $wire").isEqualTo(wire to false)
    }
    assertThat(local.starts.map { it.first }).containsExactly(*wires.toTypedArray())
    assertThat(unavailable).isEmpty()
    offline.updateLexicon(TaiwanLexicon.parse("Tenzin => 丹增"))
    assertThat(local.lexicons.single().canonicalText()).isEqualTo("Tenzin => 丹增\n")
    offline.close()
  }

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

  @Test fun `local EN and zh-TW run on-device and auto falls back seamlessly on Gemini outage or refusal`() {
    val local = FakeLocalPipeline()
    val hybrid = AndroidTranslationSession(store, { fake }, events::add, unavailable::add, { local })

    // 1. Strict local mode supports EN <-> zh-TW, rejects unsupported targets.
    assertThat(hybrid.probe(listOf(mapOf("source" to "*", "target" to "zh-TW")), "local", online = false))
      .isEqualTo(mapOf("available" to true, "reason" to "android-local"))
    assertThat(hybrid.probe(listOf(mapOf("source" to "*", "target" to "en")), "local", online = false))
      .isEqualTo(mapOf("available" to true, "reason" to "android-local"))
    assertThat(hybrid.probe(listOf(mapOf("source" to "*", "target" to "ja")), "local", online = true))
      .isEqualTo(mapOf("available" to false, "reason" to "android-local-translation-unavailable"))
    assertThat(hybrid.probe(listOf(mapOf("source" to "*", "target" to "bo-IN")), "local", online = true))
      .isEqualTo(mapOf("available" to false, "reason" to "android-local-translation-unavailable"))

    // 2. Unkeyed auto runs local AI for EN <-> zh-TW, keeps Tibetan / other targets Gemini-only.
    assertThat(hybrid.probe(listOf(mapOf("source" to "*", "target" to "zh-TW")), "auto", online = false))
      .isEqualTo(mapOf("available" to true, "reason" to "android-local"))
    assertThat(hybrid.probe(listOf(mapOf("source" to "*", "target" to "bo-IN")), "auto", online = true))
      .isEqualTo(mapOf("available" to false, "reason" to "gemini-no-key"))
    assertThat(hybrid.probe(listOf(mapOf("source" to "*", "target" to "ja")), "auto", online = true))
      .isEqualTo(mapOf("available" to false, "reason" to "gemini-no-key"))

    hybrid.setTranslation(true, pairs, "auto")
    assertThat(fake.configurations).isEmpty()
    assertThat(local.starts).containsExactly("zh-TW" to false)
    assertThat(hybrid.needsMicrophone).isTrue()
    hybrid.acceptAudio(byteArrayOf(7, 8))
    assertThat(local.audio.single()).containsExactly(7, 8)
    local.onEvent?.invoke(mapOf("text" to "你好", "provider" to "android-local", "isFinal" to true))
    assertThat(events.last()["text"]).isEqualTo("你好")

    // 3. Saving a key promotes auto to Gemini Live, with local fallback armed on outage.
    hybrid.setKey("synthetic-key")
    assertThat(fake.configurations).containsExactly(TranslationEngineMode.AUTO to pairs)
    assertThat(local.stops).isGreaterThanOrEqualTo(1)

    // 4. Transient Gemini outage (fallback=true) starts local as secondary; recovery stops it.
    fake.onFallbackStateChanged?.invoke(true)
    assertThat(local.starts.last()).isEqualTo("zh-TW" to true)
    // Secondary local pipeline failures must NEVER kill Gemini's reconnect loop.
    assertThat(local.onUnavailable).isNull()
    hybrid.acceptAudio(byteArrayOf(9, 10))
    assertThat(fake.audio.last()).containsExactly(9, 10)
    assertThat(local.audio.last()).containsExactly(9, 10)

    val stopsBeforeRecovery = local.stops
    fake.onFallbackStateChanged?.invoke(false)
    assertThat(local.stops).isEqualTo(stopsBeforeRecovery + 1)

    // 5. Permanent Gemini refusal (1007/1008/401/403) hands over seamlessly to local AI for zh-TW.
    fake.onUnavailable?.invoke()
    assertThat(unavailable).isEmpty()
    assertThat(hybrid.needsMicrophone).isTrue()
    assertThat(local.starts.last()).isEqualTo("zh-TW" to false)

    // 6. Permanent Gemini refusal on Tibetan still reports gemini-unavailable.
    hybrid.setTranslation(true, listOf(mapOf("source" to "*", "target" to "bo-IN")), "auto")
    fake.onUnavailable?.invoke()
    assertThat(unavailable).containsExactly("gemini-unavailable")
    hybrid.close()
  }

  @Test fun `missing local Sherpa model reports reason in standalone mode but stays silent in secondary fallback`() {
    val local = FakeLocalPipeline().apply { modelAvailable = false }
    val hybrid = AndroidTranslationSession(store, { fake }, events::add, unavailable::add, { local })

    assertThat(hybrid.probe(pairs, "local", online = false))
      .isEqualTo(mapOf("available" to false, "reason" to "local-stt-model-missing"))
    hybrid.setTranslation(true, pairs, "local")
    assertThat(unavailable).containsExactly("local-stt-model-missing")
    unavailable.clear()

    // With a Gemini key, a missing local model during Gemini fallback must NOT emit unavailable.
    store.setKey("synthetic-key")
    hybrid.setTranslation(true, pairs, "auto")
    fake.onFallbackStateChanged?.invoke(true)
    assertThat(unavailable).isEmpty()
    assertThat(hybrid.needsMicrophone).isTrue()
    hybrid.close()
  }

  @Test fun `Gemini reject with missing local Sherpa model emits local-stt-model-missing exactly once`() {
    val missingSpeech = object : LocalSpeechInput {
      override fun hasModel(direction: LocalTranslationDirection) = false
      override fun start(direction: LocalTranslationDirection, listener: LocalSpeechInput.Listener) = false
      override fun acceptAudio(pcm: ByteArray) {}
      override fun stop() {}
      override fun close() {}
    }
    val noopTranslator = object : LocalTextTranslator {
      override val name = "noop"
      override suspend fun prepare(direction: LocalTranslationDirection) = true
      override suspend fun translate(text: String, direction: LocalTranslationDirection) = null
      override fun close() {}
    }
    val realLocal = AndroidLocalTranslationPipeline(missingSpeech, noopTranslator)
    val hybrid = AndroidTranslationSession(store, { fake }, events::add, unavailable::add, { realLocal })

    store.setKey("synthetic-key")
    hybrid.setTranslation(true, listOf(mapOf("source" to "*", "target" to "en")), "auto")
    // Permanent Gemini refusal when zh Sherpa model isn't downloaded yet must emit a single
    // local-stt-model-missing reason (never doubled or overwritten by gemini-unavailable) so
    // LocalMiniappRuntime downloads the model and recovers via onLocalModelReady().
    fake.onUnavailable?.invoke()
    assertThat(unavailable).containsExactly("local-stt-model-missing")
    assertThat(hybrid.needsMicrophone).isFalse()
    hybrid.close()
  }

  private class FakeClient : TranslationSessionClient {
    override var onEvent: ((Map<String, Any>) -> Unit)? = null
    override var onUnavailable: (() -> Unit)? = null
    override var onFallbackStateChanged: ((Boolean) -> Unit)? = null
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

  private class FakeLocalPipeline(private val extraTargets: Set<String> = emptySet()) : LocalTranslationPipelineClient {
    override var onEvent: ((Map<String, Any>) -> Unit)? = null
    override var onUnavailable: ((String) -> Unit)? = null
    var modelAvailable = true
    val starts = mutableListOf<Pair<String, Boolean>>()
    val lexicons = mutableListOf<TaiwanLexicon>()
    val audio = mutableListOf<ByteArray>()
    var stops = 0
    var closed = false
    override fun probe(targetWireTag: String): GeminiTranslationConfig.ProbeDecision? {
      // Mirror the real pipeline: normalized picker keys gate availability, while the
      // verbatim wire tag is what start() records above.
      if (targetWireTag !in extraTargets && normalizeOfflineTarget(targetWireTag) !in extraTargets &&
          LocalTranslationDirection.forTarget(targetWireTag) == null) return null
      return if (modelAvailable) GeminiTranslationConfig.ProbeDecision(true, "android-local")
      else GeminiTranslationConfig.ProbeDecision(false, "local-stt-model-missing")
    }
    override fun start(targetWireTag: String, secondaryFallback: Boolean): Boolean {
      if (probe(targetWireTag)?.available != true) return false
      starts.add(targetWireTag to secondaryFallback)
      return true
    }
    override fun updateLexicon(lexicon: TaiwanLexicon) { lexicons.add(lexicon) }
    override fun acceptAudio(pcm: ByteArray) { audio.add(pcm.copyOf()) }
    override fun shutdown() { stops++ }
    override fun close() { closed = true }
  }
}
