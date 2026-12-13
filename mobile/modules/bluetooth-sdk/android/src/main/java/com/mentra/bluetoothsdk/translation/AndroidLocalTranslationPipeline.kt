package com.mentra.bluetoothsdk.translation

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.mentra.bluetoothsdk.stt.SherpaOnnxTranscriber
import java.io.File
import java.util.Locale
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex

/**
 * Maps a verbatim BCP-47 wire target to the offline picker/model key. The wire tag itself
 * is never rewritten for display: events keep [wire] exactly as requested.
 */
internal fun normalizeOfflineTarget(wire: String): String {
  val tag = wire.trim().replace('_', '-').lowercase(Locale.ROOT)
  return when (val code = tag.substringBefore('-')) {
    "zh" -> if (LocalTranslationDirection.forTarget(tag) == LocalTranslationDirection.EN_TO_ZH_TW) "zh-TW" else "zh-CN"
    "nb" -> "no"
    "fil" -> "tl"
    "iw" -> "he"
    "in" -> "id"
    else -> code
  }
}

/** Boundary between [AndroidTranslationSession] and the Android local EN <-> zh-TW pipeline. */
internal interface LocalTranslationPipelineClient : AutoCloseable {
  var onEvent: ((Map<String, Any>) -> Unit)?
  var onUnavailable: ((String) -> Unit)?
  /** Returns null if the target is unsupported locally, else availability + reason. */
  fun probe(targetWireTag: String): GeminiTranslationConfig.ProbeDecision?
  /**
   * Start local EN <-> zh-TW speech + translation.
   * When [secondaryFallback] is true (running behind Gemini Live), failures are logged
   * and NEVER reported via [onUnavailable] so Gemini's reconnect loop stays alive.
   */
  fun start(targetWireTag: String, secondaryFallback: Boolean): Boolean
  fun updateLexicon(lexicon: TaiwanLexicon) {}
  fun acceptAudio(pcm: ByteArray)
  fun shutdown()
}

/** Speech recognizer front-end boundary so pipeline logic is deterministically unit-testable. */
internal interface LocalSpeechInput : AutoCloseable {
  interface Listener {
    fun onPartial(text: String)
    fun onFinal(text: String)
  }

  fun hasModel(direction: LocalTranslationDirection): Boolean
  fun start(direction: LocalTranslationDirection, listener: Listener): Boolean
  fun acceptAudio(pcm: ByteArray)
  fun stop()
}

/** Locates Sherpa-ONNX models managed by `STTModelManager` under `<filesDir>/stt_models/`. */
internal class AndroidLocalModelLocator(
  private val modelsRoot: File,
) {
  constructor(context: Context) : this(File(context.applicationContext.filesDir, "stt_models"))

  fun resolveModelDir(direction: LocalTranslationDirection): File? {
    if (direction != LocalTranslationDirection.ZH_TO_EN) {
      val fast = File(modelsRoot, "en-zipformer-320")
      if (isValidSherpaDir(fast)) return fast
    }
    val candidates = listOfNotNull(direction.sttModelCode, direction.legacySttModelCode)
    for (code in candidates) {
      val dir = File(modelsRoot, code)
      if (isValidSherpaDir(dir)) return dir
    }
    return null
  }

  private fun isValidSherpaDir(dir: File): Boolean {
    if (!dir.isDirectory) return false
    val tokens = File(dir, "tokens.txt")
    if (!tokens.isFile || !tokens.canRead() || tokens.length() <= 0L) return false
    val hasCtc = listOf("model.int8.onnx", "model.onnx").any { readable(File(dir, it)) }
    if (hasCtc) return true
    val hasEncoder = listOf("encoder.int8.onnx", "encoder.onnx").any { readable(File(dir, it)) }
    val hasDecoder = listOf("decoder.int8.onnx", "decoder.onnx").any { readable(File(dir, it)) }
    val hasJoiner = listOf("joiner.int8.onnx", "joiner.onnx").any { readable(File(dir, it)) }
    return hasEncoder && hasDecoder && hasJoiner
  }

  private fun readable(file: File): Boolean = file.isFile && file.canRead() && file.length() > 0L
}

/**
 * Dedicated [SherpaOnnxTranscriber] instance for local translation, independent of Captions'
 * shared transcription holder so Captions and Translation never contend on a single session.
 */
internal class SherpaLocalSpeechInput(
  private val context: Context,
  private val locator: AndroidLocalModelLocator = AndroidLocalModelLocator(context),
  private val log: (String) -> Unit = {},
) : LocalSpeechInput {
  private val lock = Any()
  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
  @Volatile private var transcriber: SherpaOnnxTranscriber? = null
  private var loadJob: Job? = null
  private var generation = 0L

  override fun hasModel(direction: LocalTranslationDirection): Boolean =
    locator.resolveModelDir(direction) != null

  override fun start(direction: LocalTranslationDirection, listener: LocalSpeechInput.Listener): Boolean {
    val modelDir = locator.resolveModelDir(direction) ?: return false
    val gen: Long
    val old: SherpaOnnxTranscriber?
    synchronized(lock) {
      generation++
      gen = generation
      loadJob?.cancel()
      loadJob = null
      old = transcriber
      transcriber = null
    }
    old?.shutdown()

    val next = SherpaOnnxTranscriber(
      context.applicationContext,
      initialModelPath = modelDir.absolutePath,
      initialModelLanguage = direction.sourceTag,
    )
    val nano = File(context.filesDir, "models/${NanoFinalPass.NAME}")
    val bundled = context.isEasy2SeeOfflineApp()
    if (direction != LocalTranslationDirection.ZH_TO_EN && (bundled || nano.isFile)) {
      next.finalPassFactory = {
        if (bundled) nano.installBundledModel { context.openBundledModel("models/${nano.name}") }
        NanoFinalPass.open(context, nano, log)
      }
    }
    next.setTranscriptListener(object : SherpaOnnxTranscriber.TranscriptListener {
      override fun onPartialResult(text: String, language: String) {
        if (generation == gen) listener.onPartial(text)
      }
      override fun onFinalResult(text: String, language: String) {
        if (generation == gen) listener.onFinal(text)
      }
    })
    synchronized(lock) {
      if (generation != gen) {
        next.shutdown()
        return false
      }
      transcriber = next
      loadJob = scope.launch {
        log("AndroidLocalTranslate: loading Sherpa model ${modelDir.name} for ${direction.sourceTag} -> ${direction.targetTag}")
        try {
          next.initialize()
        } finally {
          val stale = synchronized(lock) { generation != gen || transcriber !== next }
          if (stale) {
            log("AndroidLocalTranslate: releasing Sherpa model ${modelDir.name} stopped during load")
            next.shutdown()
          } else if (next.isInitialized()) {
            log("AndroidLocalTranslate: speech ready")
          }
        }
      }
    }
    return true
  }

  override fun acceptAudio(pcm: ByteArray) {
    transcriber?.acceptAudio(pcm)
  }

  override fun stop() {
    val old: SherpaOnnxTranscriber?
    synchronized(lock) {
      generation++
      loadJob?.cancel()
      loadJob = null
      old = transcriber
      transcriber = null
    }
    old?.shutdown()
  }

  override fun close() {
    stop()
    scope.cancel()
  }
}

/**
 * Android on-device EN <-> zh-TW translation pipeline:
 *   glasses/phone PCM -> [LocalSpeechInput] (Sherpa) -> coalesced partials + immediate finals
 *   -> Sotto when provisioned for EN -> zh-TW, otherwise Gemini Nano -> ML Kit + OpenCC s2twp
 *   -> `local_translation` events (`provider: "android-local"`).
 */
internal class AndroidLocalTranslationPipeline(
  private val speech: LocalSpeechInput,
  private val translator: LocalTextTranslator,
  private val dispatcher: CoroutineDispatcher = Dispatchers.IO,
  private val log: (String) -> Unit = {},
  private val createSotto: () -> SottoTranslator? = { null },
  private val offlineTargets: Map<String, String> = emptyMap(),
  private val createMultilingual: (String) -> SottoTranslator? = { null },
  private val bundledModelPresent: (String) -> Boolean = { true },
  private val deliverOnMain: (() -> Unit) -> Unit = { it() },
) : LocalTranslationPipelineClient {

  constructor(context: Context, log: (String) -> Unit = {}) : this(
    speech = SherpaLocalSpeechInput(context.applicationContext, log = log),
    translator = HybridLocalTranslator(
      primary = GeminiNanoTranslator(log),
      fallback = MlKitLocalTranslator(log),
      log = log,
    ),
    log = log,
    createSotto = { SottoTranslator.forApp(context.applicationContext, log) },
    offlineTargets = if (context.isEasy2SeeOfflineApp()) SottoTranslator.targets else emptyMap(),
    createMultilingual = { target -> SottoTranslator.multilingual(context.applicationContext, target, log) },
    bundledModelPresent = { name ->
      !context.isEasy2SeeOfflineApp() || try {
        context.openBundledModel("models/$name").use { true }
      } catch (_: java.io.IOException) {
        false
      }
    },
    deliverOnMain = mainThreadDeliverer(),
  )

  @Volatile override var onEvent: ((Map<String, Any>) -> Unit)? = null
  @Volatile override var onUnavailable: ((String) -> Unit)? = null

  private val scope = CoroutineScope(SupervisorJob() + dispatcher)
  private val stateLock = Any()
  private val deliveryLock = Any()
  private val sottoSlot = Mutex()
  private val utteranceCounter = AtomicLong(0L)

  private var generation = 0L
  private var active = false
  private var secondaryFallback = false
  private var activeDirection: LocalTranslationDirection? = null
  private var activeSotto: SottoTranslator? = null
  private var activeTargetWireTag: String = ""
  private var currentUtteranceId: String = nextUtteranceId()

  private var inFlight = false
  private var inFlightPartial: TranslationJob? = null
  private var pendingPartial: TranslationJob? = null
  private var undeliveredPartial: TranslationJob? = null
  private val pendingFinals = ArrayDeque<TranslationJob>()
  private var partialDebounceJob: Job? = null
  private var prepareJob: Job? = null
  private var lastSubmittedPartialText = ""
  private var lastPreviewTranslation = ""
  private var lexiconRevision = 0L

  private data class TranslationJob(
    val sourceText: String,
    val displayOriginal: String,
    val utteranceId: String,
    val isFinal: Boolean,
    val direction: LocalTranslationDirection,
    val targetWireTag: String,
    val generation: Long,
    val sotto: SottoTranslator?,
  )

  private data class DeferredLexiconRequeue(
    val generation: Long,
    val lexiconRevision: Long,
    val job: TranslationJob,
  )

  private fun nextUtteranceId(): String = "al-${utteranceCounter.incrementAndGet()}"

  private fun directionFor(target: String): LocalTranslationDirection? {
    if (offlineTargets.isEmpty()) return LocalTranslationDirection.forTarget(target)
    val key = normalizeOfflineTarget(target)
    if (key == "zh-TW") return LocalTranslationDirection.EN_TO_ZH_TW
    if (key !in offlineTargets) return null
    return if (key == "en") LocalTranslationDirection.ZH_TO_EN else LocalTranslationDirection.EN_TO_MULTILINGUAL
  }

  override fun probe(targetWireTag: String): GeminiTranslationConfig.ProbeDecision? {
    val direction = directionFor(targetWireTag) ?: return null
    if (!speech.hasModel(direction)) {
      return GeminiTranslationConfig.ProbeDecision(false, "local-stt-model-missing")
    }
    if (offlineTargets.isNotEmpty()) {
      val model = if (direction == LocalTranslationDirection.EN_TO_ZH_TW) SottoTranslator.SOTTO else SottoTranslator.LMT
      if (!bundledModelPresent(model) ||
          (direction != LocalTranslationDirection.ZH_TO_EN && !bundledModelPresent(NanoFinalPass.NAME))) {
        return GeminiTranslationConfig.ProbeDecision(false, "local-translation-model-missing")
      }
    }
    return GeminiTranslationConfig.ProbeDecision(true, "android-local")
  }

  override fun start(targetWireTag: String, secondaryFallback: Boolean): Boolean {
    val direction = directionFor(targetWireTag) ?: return false
    if (!speech.hasModel(direction)) {
      log("AndroidLocalTranslate: missing Sherpa model ${direction.sttModelCode} for target=$targetWireTag secondary=$secondaryFallback")
      return false
    }

    val key = normalizeOfflineTarget(targetWireTag)
    val sotto = when {
      direction == LocalTranslationDirection.EN_TO_ZH_TW -> createSotto()
      offlineTargets.isNotEmpty() -> createMultilingual(offlineTargets.getValue(key))
      else -> null
    }
    if (offlineTargets.isNotEmpty() && sotto == null) return false
    val gen: Long
    synchronized(stateLock) {
      resetStateLocked()
      gen = generation
      active = true
      this.secondaryFallback = secondaryFallback
      activeDirection = direction
      activeSotto = sotto
      activeTargetWireTag = targetWireTag
      currentUtteranceId = nextUtteranceId()
    }

    val speechStarted = speech.start(direction, object : LocalSpeechInput.Listener {
      override fun onPartial(text: String) = onSpeechText(text, isFinal = false, expectedGen = gen)
      override fun onFinal(text: String) = onSpeechText(text, isFinal = true, expectedGen = gen)
    })
    if (!speechStarted) {
      shutdown()
      return false
    }

    log("AndroidLocalTranslate: started direction=$direction target=$targetWireTag secondary=$secondaryFallback")
    val job = scope.launch {
      if (sotto != null) {
        // Stay local on failure: onUnavailable can make preferLocal listeners switch to cloud.
        sotto.run(sottoSlot)
        return@launch
      }
      val ready = try {
        translator.prepare(direction)
      } catch (e: CancellationException) {
        throw e
      } catch (_: Throwable) {
        false
      }
      if (!ready) {
        var callback: ((String) -> Unit)? = null
        val shouldNotify = synchronized(stateLock) {
          val ok = active && generation == gen && !this@AndroidLocalTranslationPipeline.secondaryFallback
          if (ok) callback = onUnavailable
          ok
        }
        log("AndroidLocalTranslate: translator prepare unavailable direction=$direction secondary=$secondaryFallback")
        if (shouldNotify) callback?.invoke("android-local-translation-unavailable")
      }
    }
    synchronized(stateLock) {
      if (generation == gen) prepareJob = job else job.cancel()
    }
    return true
  }

  override fun updateLexicon(lexicon: TaiwanLexicon) {
    var deferredRequeue: DeferredLexiconRequeue? = null
    synchronized(deliveryLock) {
      synchronized(stateLock) {
        if (!active || activeDirection != LocalTranslationDirection.EN_TO_ZH_TW || activeSotto == null) return
        val nextRevision = ++lexiconRevision
        lastPreviewTranslation = ""
        activeSotto?.updateLexicon(lexicon, nextRevision)
        val pendingOrInFlight = pendingPartial?.takeIf { it.utteranceId == currentUtteranceId }
          ?: inFlightPartial?.takeIf { it.utteranceId == currentUtteranceId }
        val newestUndelivered = undeliveredPartial?.takeIf { it.utteranceId == currentUtteranceId }
        if (pendingOrInFlight != null) {
          pendingPartial = pendingOrInFlight
          lastSubmittedPartialText = pendingOrInFlight.sourceText
        } else if (newestUndelivered != null) {
          pendingPartial = null
          lastSubmittedPartialText = newestUndelivered.sourceText
          deferredRequeue = DeferredLexiconRequeue(generation, nextRevision, newestUndelivered)
        } else {
          pendingPartial = null
          lastSubmittedPartialText = ""
        }
      }
    }
    deferredRequeue?.let { req ->
      deliverOnMain {
        val shouldDrain = synchronized(stateLock) {
          if (!active || generation != req.generation || lexiconRevision != req.lexiconRevision) {
            return@synchronized false
          }
          if (undeliveredPartial !== req.job || req.job.utteranceId != currentUtteranceId) {
            return@synchronized false
          }
          if (pendingPartial != null || inFlightPartial != null) {
            return@synchronized false
          }
          pendingPartial = req.job
          lastSubmittedPartialText = req.job.sourceText
          !inFlight && partialDebounceJob == null
        }
        if (shouldDrain) drain()
      }
    }
  }

  override fun acceptAudio(pcm: ByteArray) {
    if (!active || pcm.isEmpty()) return
    speech.acceptAudio(pcm)
  }

  override fun shutdown() {
    synchronized(stateLock) {
      resetStateLocked()
    }
    speech.stop()
  }

  override fun close() {
    shutdown()
    scope.cancel()
    speech.close()
    translator.close()
  }

  private fun resetStateLocked() {
    generation++
    active = false
    secondaryFallback = false
    activeDirection = null
    activeSotto?.cancelPending()
    activeSotto = null
    activeTargetWireTag = ""
    pendingPartial = null
    undeliveredPartial = null
    pendingFinals.clear()
    partialDebounceJob?.cancel()
    partialDebounceJob = null
    prepareJob?.cancel()
    prepareJob = null
    lastSubmittedPartialText = ""
    lastPreviewTranslation = ""
    lexiconRevision = 0L
    inFlight = false
    inFlightPartial = null
  }

  private fun onSpeechText(rawText: String, isFinal: Boolean, expectedGen: Long) {
    val trimmed = rawText.trim()
    if (trimmed.isEmpty()) return
    deliverOnMain {
      handleSpeechText(trimmed, isFinal, expectedGen)
    }
  }

  private fun handleSpeechText(trimmed: String, isFinal: Boolean, expectedGen: Long) {
    val debounceMs: Long
    synchronized(deliveryLock) {
      val preview: Map<String, Any>?
      var callback: ((Map<String, Any>) -> Unit)? = null
      synchronized(stateLock) {
        if (!active || generation != expectedGen) return
        val direction = activeDirection ?: return
        if (!isFinal && trimmed == lastSubmittedPartialText) return
        val utteranceId = currentUtteranceId

        // Sherpa's zh model emits Simplified Chinese; show Taiwan Traditional in heard text too.
        val displayOriginal = if (direction == LocalTranslationDirection.ZH_TO_EN) {
          OpenCcS2Twp.convert(trimmed)
        } else {
          trimmed
        }
        val job = TranslationJob(
          sourceText = trimmed,
          displayOriginal = displayOriginal,
          utteranceId = utteranceId,
          isFinal = isFinal,
          direction = direction,
          targetWireTag = activeTargetWireTag,
          generation = expectedGen,
          sotto = activeSotto,
        )

        // Publish the recognizer's revision immediately. Keep the Chinese row
        // visible until the translator catches up with the new English.
        val corrected = lastSubmittedPartialText.isNotEmpty() && trimmed != lastSubmittedPartialText
        preview = if (job.sotto != null && (!isFinal || corrected)) {
          job.event(lastPreviewTranslation, displayOriginal, false)
        } else null
        callback = onEvent
        if (isFinal) {
          currentUtteranceId = nextUtteranceId()
          lastSubmittedPartialText = ""
          lastPreviewTranslation = ""
          partialDebounceJob?.cancel()
          partialDebounceJob = null
          pendingPartial = null
          undeliveredPartial = null
          pendingFinals.addLast(job)
          debounceMs = 0L
        } else {
          lastSubmittedPartialText = trimmed
          pendingPartial = job
          undeliveredPartial = job
          debounceMs = if (job.sotto != null) 0L else translator.preferredPartialDebounceMs
        }
      }
      preview?.let { callback?.invoke(it) }
    }

    if (debounceMs == 0L) drain() else schedulePartialDrain(expectedGen, debounceMs)
  }

  private fun isCurrentSottoPartialLocked(job: TranslationJob, outcomeRevision: Long): Boolean {
    val staleLexicon = job.direction == LocalTranslationDirection.EN_TO_ZH_TW &&
      outcomeRevision != lexiconRevision
    return job.utteranceId == currentUtteranceId &&
      !staleLexicon &&
      lastSubmittedPartialText.startsWith(job.sourceText, ignoreCase = true)
  }

  private fun TranslationJob.event(translation: String, original: String, final: Boolean): Map<String, Any> = mapOf(
    "text" to translation,
    "originalText" to original,
    "isFinal" to final,
    "sourceLanguage" to direction.sourceTag,
    "targetLanguage" to targetWireTag,
    "utteranceId" to utteranceId,
    "provider" to "android-local",
  )

  private fun schedulePartialDrain(expectedGen: Long, debounceMs: Long) {
    synchronized(stateLock) {
      if (!active || generation != expectedGen) return
      if (partialDebounceJob?.isActive == true) return
      partialDebounceJob = scope.launch {
        if (debounceMs > 0L) delay(debounceMs)
        synchronized(stateLock) { partialDebounceJob = null }
        drain()
      }
    }
  }

  private fun drain() {
    val next: TranslationJob = synchronized(stateLock) {
      if (!active || inFlight) return
      val picked = pendingFinals.removeFirstOrNull()
        ?: pendingPartial?.takeIf { partialDebounceJob == null }?.also { pendingPartial = null }
        ?: return
      inFlight = true
      inFlightPartial = picked.takeIf { !it.isFinal }
      picked
    }

    scope.launch {
      try {
        val outcome = if (next.sotto != null) {
          next.sotto.translateWithRevision(next.sourceText, next.isFinal)
        } else {
          translator.translate(next.sourceText, next.direction)?.let {
            SottoTranslator.TranslationResult(it, 0L)
          }
        }
        val translated = outcome?.text?.trim().orEmpty()
        val shouldDeliver = synchronized(stateLock) {
          if (generation == next.generation && inFlightPartial === next) {
            inFlightPartial = null
          }
          if (translated.isEmpty() || !active || generation != next.generation) {
            false
          } else if (next.sotto != null && !next.isFinal) {
            val valid = isCurrentSottoPartialLocked(next, outcome!!.lexiconRevision)
            if (valid && pendingPartial === next) {
              pendingPartial = null
            }
            valid
          } else {
            true
          }
        }
        if (shouldDeliver) {
          deliverOnMain {
            synchronized(deliveryLock) {
              var callback: ((Map<String, Any>) -> Unit)? = null
              val event = synchronized(stateLock) {
                if (!active || generation != next.generation) return@synchronized null
                val built = if (next.sotto != null && !next.isFinal) {
                  // Re-validate on the main delivery thread right before inline SDK listener
                  // dispatch so a pre-edit worker result queued behind a recognizer callback
                  // can never cross glossary publication or rewind a newer preview.
                  if (!isCurrentSottoPartialLocked(next, outcome!!.lexiconRevision)) {
                    return@synchronized null
                  }
                  lastPreviewTranslation = translated
                  if (undeliveredPartial === next) undeliveredPartial = null
                  next.event(translated, lastSubmittedPartialText, false)
                } else {
                  if (!next.isFinal && undeliveredPartial === next) undeliveredPartial = null
                  next.event(translated, next.displayOriginal, next.isFinal)
                }
                callback = onEvent
                built
              }
              if (event != null) callback?.invoke(event)
            }
          }
        }
      } catch (e: CancellationException) {
        throw e
      } catch (t: Throwable) {
        log("AndroidLocalTranslate: translation job error (${t.javaClass.simpleName})")
      } finally {
        val shouldContinue = synchronized(stateLock) {
          if (generation == next.generation) {
            inFlight = false
            if (inFlightPartial === next) inFlightPartial = null
            active && (pendingFinals.isNotEmpty() || (pendingPartial != null && partialDebounceJob == null))
          } else {
            false
          }
        }
        if (shouldContinue) drain()
      }
    }
  }
}

private fun mainThreadDeliverer(): (() -> Unit) -> Unit {
  val mainLooper = Looper.getMainLooper()
  val mainHandler = Handler(mainLooper)
  return { block ->
    if (Looper.myLooper() == mainLooper) {
      block()
    } else {
      mainHandler.post(block)
    }
  }
}
