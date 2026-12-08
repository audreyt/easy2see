package com.mentra.bluetoothsdk.translation

import android.content.Context
import com.mentra.bluetoothsdk.stt.SherpaOnnxTranscriber
import java.io.File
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
 *   -> [LocalTextTranslator] (Tier 1 Gemini Nano AICore -> Tier 2 ML Kit Translate + OpenCC s2twp)
 *   -> `local_translation` events (`provider: "android-local"`).
 */
internal class AndroidLocalTranslationPipeline(
  private val speech: LocalSpeechInput,
  private val translator: LocalTextTranslator,
  private val dispatcher: CoroutineDispatcher = Dispatchers.IO,
  private val log: (String) -> Unit = {},
) : LocalTranslationPipelineClient {

  constructor(context: Context, log: (String) -> Unit = {}) : this(
    speech = SherpaLocalSpeechInput(context.applicationContext, log = log),
    translator = HybridLocalTranslator(
      primary = GeminiNanoTranslator(log),
      fallback = MlKitLocalTranslator(log),
      log = log,
    ),
    log = log,
  )

  override var onEvent: ((Map<String, Any>) -> Unit)? = null
  override var onUnavailable: ((String) -> Unit)? = null

  private val scope = CoroutineScope(SupervisorJob() + dispatcher)
  private val stateLock = Any()
  private val utteranceCounter = AtomicLong(0L)

  private var generation = 0L
  private var active = false
  private var secondaryFallback = false
  private var activeDirection: LocalTranslationDirection? = null
  private var activeTargetWireTag: String = ""
  private var currentUtteranceId: String = nextUtteranceId()

  private var inFlight = false
  private var pendingPartial: TranslationJob? = null
  private val pendingFinals = ArrayDeque<TranslationJob>()
  private var partialDebounceJob: Job? = null
  private var prepareJob: Job? = null
  private var lastSubmittedPartialText = ""

  private data class TranslationJob(
    val sourceText: String,
    val displayOriginal: String,
    val utteranceId: String,
    val isFinal: Boolean,
    val direction: LocalTranslationDirection,
    val targetWireTag: String,
    val generation: Long,
  )

  private fun nextUtteranceId(): String = "al-${utteranceCounter.incrementAndGet()}"

  override fun probe(targetWireTag: String): GeminiTranslationConfig.ProbeDecision? {
    val direction = LocalTranslationDirection.forTarget(targetWireTag) ?: return null
    if (!speech.hasModel(direction)) {
      return GeminiTranslationConfig.ProbeDecision(false, "local-stt-model-missing")
    }
    return GeminiTranslationConfig.ProbeDecision(true, "android-local")
  }

  override fun start(targetWireTag: String, secondaryFallback: Boolean): Boolean {
    val direction = LocalTranslationDirection.forTarget(targetWireTag) ?: return false
    if (!speech.hasModel(direction)) {
      log("AndroidLocalTranslate: missing Sherpa model ${direction.sttModelCode} for target=$targetWireTag secondary=$secondaryFallback")
      return false
    }

    val gen: Long
    synchronized(stateLock) {
      resetStateLocked()
      gen = generation
      active = true
      this.secondaryFallback = secondaryFallback
      activeDirection = direction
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
      val ready = try {
        translator.prepare(direction)
      } catch (e: CancellationException) {
        throw e
      } catch (_: Throwable) {
        false
      }
      if (!ready) {
        val shouldNotify = synchronized(stateLock) { active && generation == gen && !this@AndroidLocalTranslationPipeline.secondaryFallback }
        log("AndroidLocalTranslate: translator prepare unavailable direction=$direction secondary=$secondaryFallback")
        if (shouldNotify) onUnavailable?.invoke("android-local-translation-unavailable")
      }
    }
    synchronized(stateLock) {
      if (generation == gen) prepareJob = job else job.cancel()
    }
    return true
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
    activeTargetWireTag = ""
    pendingPartial = null
    pendingFinals.clear()
    partialDebounceJob?.cancel()
    partialDebounceJob = null
    prepareJob?.cancel()
    prepareJob = null
    lastSubmittedPartialText = ""
    inFlight = false
  }

  private fun onSpeechText(rawText: String, isFinal: Boolean, expectedGen: Long) {
    val trimmed = rawText.trim()
    if (trimmed.isEmpty()) return

    val jobToSchedule: TranslationJob?
    val debounceMs: Long
    synchronized(stateLock) {
      if (!active || generation != expectedGen) return
      val direction = activeDirection ?: return
      if (!isFinal && trimmed == lastSubmittedPartialText) return
      if (!isFinal) lastSubmittedPartialText = trimmed

      val utteranceId = currentUtteranceId
      if (isFinal) {
        currentUtteranceId = nextUtteranceId()
        lastSubmittedPartialText = ""
      }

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
      )

      if (isFinal) {
        // Finals flush immediately and supersede any older pending partial.
        partialDebounceJob?.cancel()
        partialDebounceJob = null
        pendingPartial = null
        pendingFinals.addLast(job)
        jobToSchedule = null
        debounceMs = 0L
      } else {
        pendingPartial = job
        jobToSchedule = job
        debounceMs = translator.preferredPartialDebounceMs
      }
    }

    if (isFinal) {
      drain()
    } else if (jobToSchedule != null) {
      schedulePartialDrain(expectedGen, debounceMs)
    }
  }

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
      picked
    }

    scope.launch {
      try {
        val translated = translator.translate(next.sourceText, next.direction)?.trim().orEmpty()
        val stillValid = synchronized(stateLock) { active && generation == next.generation }
        if (stillValid && translated.isNotEmpty()) {
          onEvent?.invoke(
            mapOf(
              "text" to translated,
              "originalText" to next.displayOriginal,
              "isFinal" to next.isFinal,
              "sourceLanguage" to next.direction.sourceTag,
              "targetLanguage" to next.targetWireTag,
              "utteranceId" to next.utteranceId,
              "provider" to "android-local",
            ),
          )
        }
      } catch (e: CancellationException) {
        throw e
      } catch (t: Throwable) {
        log("AndroidLocalTranslate: translation job error (${t.javaClass.simpleName})")
      } finally {
        val shouldContinue = synchronized(stateLock) {
          if (generation == next.generation) {
            inFlight = false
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
