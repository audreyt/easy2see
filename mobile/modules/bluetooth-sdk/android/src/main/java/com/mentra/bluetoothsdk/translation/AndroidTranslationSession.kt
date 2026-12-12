package com.mentra.bluetoothsdk.translation

/** The session operations shared by the device client and deterministic lifecycle tests. */
internal interface TranslationSessionClient : AutoCloseable {
  var onEvent: ((Map<String, Any>) -> Unit)?
  var onUnavailable: (() -> Unit)?
  var onFallbackStateChanged: ((Boolean) -> Unit)?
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
   * For EN <-> zh-TW, [onFallbackStateChanged] spins up the Android local AI pipeline while
   * Gemini reconnects (and shuts it down when Gemini recovers).
   */
  override var onUnavailable: (() -> Unit)? = null
    set(value) {
      field = value
      client.onRejected = value
    }
  override var onFallbackStateChanged: ((Boolean) -> Unit)?
    get() = client.onFallbackStateChanged
    set(value) { client.onFallbackStateChanged = value }
  override fun configure(engine: TranslationEngineMode, pairs: List<Map<String, String>>) =
    client.configure(engine, pairs)
  override fun acceptAudio(pcm: ByteArray) = client.acceptAudio(pcm)
  override fun shutdown() = client.shutdown()
  override fun close() = client.close()
}

/**
 * Coordinates Gemini cloud translation and Android's on-device EN <-> zh-TW local AI
 * pipeline (Sherpa + Tier 1 Gemini Nano AICore / Tier 2 ML Kit Translate + OpenCC s2twp).
 *
 * Control calls are serialized by the host. Client callbacks never enter a control lock:
 * the wire client's executor can call them while configure/shutdown waits for that executor.
 */
internal class AndroidTranslationSession(
  private val keyStore: GeminiApiKeyStore,
  private val createClient: () -> TranslationSessionClient,
  private val onEvent: (Map<String, Any>) -> Unit,
  private val onUnavailable: (String) -> Unit,
  private val createLocalPipeline: (() -> LocalTranslationPipelineClient)? = null,
  private val log: (String) -> Unit = {},
  private val sottoOnly: Boolean = false,
  private val bundledTargets: Set<String> = SottoTranslator.targets.keys,
) : AutoCloseable {
  private var client: TranslationSessionClient? = null
  @Volatile private var localPipeline: LocalTranslationPipelineClient? = null
  private val localLock = Any()
  private var pairs: List<Map<String, String>> = emptyList()
  private var engine = TranslationEngineMode.LOCAL
  private var requested = false
  @Volatile private var generation = 0L
  @Volatile private var audioClient: TranslationSessionClient? = null
  @Volatile private var localAudioActive = false
  val needsMicrophone: Boolean get() = audioClient != null || localAudioActive

  private fun localOrNull(): LocalTranslationPipelineClient? {
    if (createLocalPipeline == null) return null
    return synchronized(localLock) {
      localPipeline ?: createLocalPipeline.invoke().also { localPipeline = it }
    }
  }

  private fun firstTarget(pairs: List<Map<String, String>>): String? {
    val wire = pairs.firstNotNullOfOrNull { it["target"]?.trim()?.takeIf(String::isNotEmpty) } ?: return null
    if (!sottoOnly) return wire
    // The host expands picker codes to BCP-47 (e.g. fr-FR, bo-IN, en-US).
    val tag = wire.replace('_', '-').lowercase()
    return when (val code = tag.substringBefore('-')) {
      "zh" -> if (LocalTranslationDirection.forTarget(tag) == LocalTranslationDirection.EN_TO_ZH_TW) "zh-TW" else "zh-CN"
      "nb" -> "no"
      "fil" -> "tl"
      "iw" -> "he"
      "in" -> "id"
      else -> code
    }
  }

  fun probe(pairs: List<Map<String, String>>, engine: String?, online: Boolean): Map<String, Any> {
    val verdict = verdict(pairs, TranslationEngineMode.fromWireValue(engine), online)
    return mapOf("available" to verdict.available, "reason" to verdict.reason)
  }

  private fun verdict(
    pairs: List<Map<String, String>>,
    engine: TranslationEngineMode,
    online: Boolean,
  ): GeminiTranslationConfig.ProbeDecision {
    val target = firstTarget(pairs)
    if (sottoOnly && (engine != TranslationEngineMode.LOCAL || target == null ||
        (target != "zh-TW" && target !in bundledTargets))) {
      return GeminiTranslationConfig.ProbeDecision(false, "android-local-translation-unavailable")
    }
    if (engine == TranslationEngineMode.LOCAL) {
      if (target != null) {
        localOrNull()?.probe(target)?.let { return it }
      }
      return GeminiTranslationConfig.ProbeDecision(false, "android-local-translation-unavailable")
    }
    if (target == null) {
      return GeminiTranslationConfig.ProbeDecision(false, "no-target")
    }
    val hasKey = keyStore.status().configured
    val geminiVerdict = GeminiTranslationConfig.geminiProbeDecision(
      engine.wireValue, hasKey, online, pairs,
    )
    if (geminiVerdict != null) return geminiVerdict
    // AUTO without a Gemini key: use Android local AI when the target is EN <-> zh-TW.
    if (engine == TranslationEngineMode.AUTO && !GeminiTranslationConfig.isTibetanLanguage(target)) {
      localOrNull()?.probe(target)?.let { return it }
    }
    return GeminiTranslationConfig.ProbeDecision(false, "gemini-no-key")
  }

  fun setTranslation(active: Boolean, pairs: List<Map<String, String>>, engine: String?) {
    generation++
    audioClient = null
    stopLocalPipeline()
    client?.onEvent = null
    client?.onUnavailable = null
    client?.onFallbackStateChanged = null
    client?.shutdown()
    requested = active
    this.pairs = if (active) pairs.map { it.toMap() } else emptyList()
    this.engine = if (active) TranslationEngineMode.fromWireValue(engine) else TranslationEngineMode.LOCAL
    if (!active) return

    val target = firstTarget(this.pairs)
    // Let the live client own network recovery once a credential and target are valid.
    val verdict = verdict(this.pairs, this.engine, online = true)
    if (!verdict.available) {
      onUnavailable(verdict.reason)
      return
    }

    val sessionGeneration = generation
    if (verdict.reason == "android-local" && target != null) {
      if (!startLocalPipeline(target, secondaryFallback = false, sessionGeneration = sessionGeneration)) {
        onUnavailable(localFailureReason(target, "android-local-translation-unavailable"))
      }
      return
    }

    val next = client ?: createClient().also { client = it }
    next.onEvent = { if (generation == sessionGeneration) onEvent(it) }
    val supportsLocalFallback = this.engine == TranslationEngineMode.AUTO &&
      target != null &&
      LocalTranslationDirection.forTarget(target) != null &&
      createLocalPipeline != null

    if (supportsLocalFallback && target != null) {
      next.onFallbackStateChanged = { useLocalFallback ->
        if (generation == sessionGeneration) {
          if (useLocalFallback) {
            startLocalPipeline(target, secondaryFallback = true, sessionGeneration = sessionGeneration)
          } else {
            stopLocalPipeline()
          }
        }
      }
      next.onUnavailable = {
        if (generation == sessionGeneration) {
          // Permanent Gemini refusal (1007/1008/401/403): hand over seamlessly to local AI
          // for EN <-> zh-TW instead of dropping the user into silence.
          audioClient = null
          val localRunning = localAudioActive ||
            startLocalPipeline(target, secondaryFallback = false, sessionGeneration = sessionGeneration)
          if (localRunning) {
            log("LocalTranslation: Gemini rejected; continuing with Android local AI for target=$target")
          } else {
            onUnavailable(localFailureReason(target, "gemini-unavailable"))
          }
        }
      }
    } else {
      next.onFallbackStateChanged = null
      next.onUnavailable = {
        if (generation == sessionGeneration) onUnavailable("gemini-unavailable")
      }
    }

    if (next.configure(this.engine, this.pairs)) {
      audioClient = next
    } else if (supportsLocalFallback && target != null &&
      startLocalPipeline(target, secondaryFallback = false, sessionGeneration = sessionGeneration)
    ) {
      log("LocalTranslation: Gemini configure failed; using Android local AI for target=$target")
    } else {
      onUnavailable(
        if (supportsLocalFallback && target != null) localFailureReason(target, "gemini-unavailable")
        else "gemini-unavailable",
      )
    }
  }

  private fun localFailureReason(target: String, fallbackReason: String): String =
    localOrNull()?.probe(target)?.takeIf { !it.available }?.reason ?: fallbackReason

  private fun startLocalPipeline(
    target: String,
    secondaryFallback: Boolean,
    sessionGeneration: Long,
  ): Boolean {
    val local = localOrNull() ?: return false
    return synchronized(localLock) {
      if (generation != sessionGeneration) return@synchronized false
      if (localAudioActive) return@synchronized true
      local.onEvent = { event -> if (generation == sessionGeneration) onEvent(event) }
      local.onUnavailable = if (secondaryFallback) {
        null
      } else {
        { reason -> if (generation == sessionGeneration) onUnavailable(reason) }
      }
      val started = local.start(target, secondaryFallback)
      localAudioActive = started
      started
    }
  }

  private fun stopLocalPipeline() {
    synchronized(localLock) {
      localAudioActive = false
      localPipeline?.onEvent = null
      localPipeline?.onUnavailable = null
      localPipeline?.shutdown()
    }
  }

  fun setKey(raw: String): Map<String, Any> {
    if (sottoOnly) return keyStatus()
    val status = keyStore.setKey(raw)
    if (requested && engine != TranslationEngineMode.LOCAL && pairs.isNotEmpty()) {
      setTranslation(true, pairs, engine.wireValue)
    }
    return statusDictionary(status)
  }

  fun keyStatus(): Map<String, Any> =
    if (sottoOnly) mapOf("configured" to false, "source" to "none") else statusDictionary(keyStore.status())

  // The existing JS contract calls the platform secure key store "keychain".
  // Android still stores the credential in Keystore; the wire client is unchanged.
  private fun statusDictionary(status: GeminiApiKeyStore.Status): Map<String, Any> =
    mapOf("configured" to status.configured, "source" to if (status.configured) "keychain" else "none")

  /** Both glasses LC3 decode and phone recording already produce 16 kHz mono PCM16. */
  @Synchronized
  fun acceptAudio(pcm: ByteArray) {
    audioClient?.acceptAudio(pcm)
    if (localAudioActive) localPipeline?.acceptAudio(pcm)
  }

  // Finish any in-flight PCM call before closing the client's terminal executor.
  @Synchronized
  override fun close() {
    setTranslation(false, emptyList(), null)
    client?.close()
    client = null
    synchronized(localLock) {
      localPipeline?.close()
      localPipeline = null
    }
  }
}
