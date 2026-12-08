package com.mentra.bluetoothsdk.translation

/** The session operations shared by the device client and deterministic lifecycle tests. */
internal interface TranslationSessionClient : AutoCloseable {
  var onEvent: ((Map<String, Any>) -> Unit)?
  var onUnavailable: (() -> Unit)?
  fun configure(engine: TranslationEngineMode, pairs: List<Map<String, String>>): Boolean
  fun acceptAudio(pcm: ByteArray)
  fun shutdown()
}

/** Adapts the existing wire client without changing its protocol or threading. */
internal class GeminiSessionClient(private val client: GeminiLiveTranslateClient) : TranslationSessionClient {
  override var onEvent: ((Map<String, Any>) -> Unit)?
    get() = client.onEvent
    set(value) { client.onEvent = value }
  /**
   * Only a refusal is terminal. A slow handshake (over 3 s), a dropped socket or a network
   * change only puts the live session in "fallback" while it keeps reconnecting by itself.
   * iOS covers that window with Apple on-device translation; Android has none, and
   * reporting it as unavailable made the host stop the session and the microphone for
   * good (the coordinator remembers the failure), so translation never came back.
   */
  override var onUnavailable: (() -> Unit)? = null
    set(value) {
      field = value
      client.onRejected = value
    }
  override fun configure(engine: TranslationEngineMode, pairs: List<Map<String, String>>) =
    client.configure(engine, pairs)
  override fun acceptAudio(pcm: ByteArray) = client.acceptAudio(pcm)
  override fun shutdown() = client.shutdown()
  override fun close() = client.close()
}

/**
 * Android owns only Gemini translation; Apple on-device translation remains unavailable.
 * Control calls are serialized by the host. Client callbacks never enter a control lock:
 * the wire client's executor can call them while configure/shutdown waits for that executor.
 */
internal class AndroidTranslationSession(
  private val keyStore: GeminiApiKeyStore,
  private val createClient: () -> TranslationSessionClient,
  private val onEvent: (Map<String, Any>) -> Unit,
  private val onUnavailable: (String) -> Unit,
) : AutoCloseable {
  private var client: TranslationSessionClient? = null
  private var pairs: List<Map<String, String>> = emptyList()
  private var engine = TranslationEngineMode.LOCAL
  private var requested = false
  @Volatile private var generation = 0L
  @Volatile private var audioClient: TranslationSessionClient? = null
  val needsMicrophone: Boolean get() = audioClient != null

  fun probe(pairs: List<Map<String, String>>, engine: String?, online: Boolean): Map<String, Any> {
    val verdict = verdict(pairs, TranslationEngineMode.fromWireValue(engine), online)
    return mapOf("available" to verdict.available, "reason" to verdict.reason)
  }

  private fun verdict(
    pairs: List<Map<String, String>>,
    engine: TranslationEngineMode,
    online: Boolean,
  ): GeminiTranslationConfig.ProbeDecision {
    if (engine == TranslationEngineMode.LOCAL) {
      return GeminiTranslationConfig.ProbeDecision(false, "android-local-translation-unavailable")
    }
    if (pairs.none { !it["target"].isNullOrBlank() }) {
      return GeminiTranslationConfig.ProbeDecision(false, "no-target")
    }
    return GeminiTranslationConfig.geminiProbeDecision(
      engine.wireValue, keyStore.status().configured, online, pairs,
    ) ?: GeminiTranslationConfig.ProbeDecision(false, "gemini-no-key")
  }

  fun setTranslation(active: Boolean, pairs: List<Map<String, String>>, engine: String?) {
    generation++
    audioClient = null
    client?.onEvent = null
    client?.onUnavailable = null
    client?.shutdown()
    requested = active
    this.pairs = if (active) pairs.map { it.toMap() } else emptyList()
    this.engine = if (active) TranslationEngineMode.fromWireValue(engine) else TranslationEngineMode.LOCAL
    if (!active) return
    // Let the live client own network recovery once a credential and target are valid.
    val verdict = verdict(this.pairs, this.engine, online = true)
    if (!verdict.available) {
      onUnavailable(verdict.reason)
      return
    }
    val next = client ?: createClient().also { client = it }
    val sessionGeneration = generation
    next.onEvent = { if (generation == sessionGeneration) onEvent(it) }
    next.onUnavailable = {
      if (generation == sessionGeneration) onUnavailable("gemini-unavailable")
    }
    if (next.configure(this.engine, this.pairs)) audioClient = next
    else onUnavailable("gemini-unavailable")
  }

  fun setKey(raw: String): Map<String, Any> {
    val status = keyStore.setKey(raw)
    if (requested && engine != TranslationEngineMode.LOCAL && pairs.isNotEmpty()) {
      setTranslation(true, pairs, engine.wireValue)
    }
    return statusDictionary(status)
  }

  fun keyStatus(): Map<String, Any> = statusDictionary(keyStore.status())

  // The existing JS contract calls the platform secure key store "keychain".
  // Android still stores the credential in Keystore; the wire client is unchanged.
  private fun statusDictionary(status: GeminiApiKeyStore.Status): Map<String, Any> =
    mapOf("configured" to status.configured, "source" to if (status.configured) "keychain" else "none")

  /** Both glasses LC3 decode and phone recording already produce 16 kHz mono PCM16. */
  @Synchronized
  fun acceptAudio(pcm: ByteArray) { audioClient?.acceptAudio(pcm) }

  // Finish any in-flight PCM call before closing the client's terminal executor.
  @Synchronized
  override fun close() {
    setTranslation(false, emptyList(), null)
    client?.close()
    client = null
  }
}
