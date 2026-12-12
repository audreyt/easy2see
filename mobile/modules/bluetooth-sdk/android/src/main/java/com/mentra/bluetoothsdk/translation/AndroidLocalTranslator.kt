package com.mentra.bluetoothsdk.translation

import com.google.android.gms.tasks.Task
import com.google.mlkit.common.model.DownloadConditions
import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.prompt.Generation
import com.google.mlkit.genai.prompt.GenerativeModel
import com.google.mlkit.genai.prompt.TextPart
import com.google.mlkit.genai.prompt.generateContentRequest
import com.google.mlkit.nl.translate.TranslateLanguage
import com.google.mlkit.nl.translate.Translation
import com.google.mlkit.nl.translate.Translator
import com.google.mlkit.nl.translate.TranslatorOptions
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** The multilingual GGUF uses the same English recognizer as Sotto. */
internal enum class LocalTranslationDirection(
  val sourceTag: String,
  val targetTag: String,
  /** Primary Sherpa model folder name in `STTModelManager`. */
  val sttModelCode: String,
  /** Optional legacy fallback folder name if the replacement has not migrated yet. */
  val legacySttModelCode: String? = null,
) {
  EN_TO_ZH_TW("en-US", "zh-TW", sttModelCode = "en-kroko", legacySttModelCode = "en"),
  EN_TO_MULTILINGUAL("en-US", "", sttModelCode = "en-kroko", legacySttModelCode = "en"),
  ZH_TO_EN("zh-TW", "en", sttModelCode = "zh"),
  ;

  companion object {
    /** Maps a requested target wire tag to the local EN <-> zh-TW direction, or null if unsupported. */
    fun forTarget(wireTag: String?): LocalTranslationDirection? {
      val clean = wireTag?.trim()?.replace('_', '-')?.lowercase(Locale.ROOT) ?: return null
      if (clean.isEmpty()) return null
      val parts = clean.split('-')
      if (parts.first() == "en") return ZH_TO_EN
      if (parts.first() == "zh" && parts.drop(1).any { it in TRADITIONAL_MARKERS }) {
        return EN_TO_ZH_TW
      }
      return null
    }

    private val TRADITIONAL_MARKERS = setOf("hant", "tw", "hk", "mo")
  }
}

/** Deterministic boundary for on-device text translation backends. */
internal interface LocalTextTranslator : AutoCloseable {
  val name: String
  /** Prefer a longer partial debounce for slower generative backends (Gemini Nano). */
  val preferredPartialDebounceMs: Long get() = 350L
  suspend fun prepare(direction: LocalTranslationDirection): Boolean
  suspend fun translate(text: String, direction: LocalTranslationDirection): String?
}

/**
 * Tier 1: Gemini Nano via Android AICore (`com.google.mlkit:genai-prompt:1.0.0`).
 * Zero APK bloat and native Taiwan Traditional Chinese phrasing on AICore devices
 * (e.g. Pixel 11 Pro Fold); cleanly reports unavailable on other devices.
 */
internal class GeminiNanoTranslator(
  private val log: (String) -> Unit = {},
) : LocalTextTranslator {
  override val name = "gemini-nano"
  override val preferredPartialDebounceMs = 800L

  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
  @Volatile private var model: GenerativeModel? = null
  @Volatile private var downloadStarted = false
  @Volatile private var available = false

  private fun clientOrNull(): GenerativeModel? {
    model?.let { return it }
    return try {
      Generation.getClient().also { model = it }
    } catch (t: Throwable) {
      log("AndroidLocalTranslate: Gemini Nano client unavailable (${t.javaClass.simpleName})")
      null
    }
  }

  override suspend fun prepare(direction: LocalTranslationDirection): Boolean {
    val client = clientOrNull() ?: return false
    return try {
      when (val status = client.checkStatus()) {
        FeatureStatus.AVAILABLE -> {
          available = true
          try { client.warmup() } catch (_: Throwable) {}
          log("AndroidLocalTranslate: Gemini Nano AVAILABLE (warmed up)")
          true
        }
        FeatureStatus.DOWNLOADABLE -> {
          available = false
          if (!downloadStarted) {
            downloadStarted = true
            log("AndroidLocalTranslate: Gemini Nano DOWNLOADABLE; starting background download")
            scope.launch {
              try {
                client.download().collect { /* progress handled by AICore */ }
                available = client.checkStatus() == FeatureStatus.AVAILABLE
                log("AndroidLocalTranslate: Gemini Nano download finished available=$available")
              } catch (e: CancellationException) {
                throw e
              } catch (t: Throwable) {
                log("AndroidLocalTranslate: Gemini Nano download failed (${t.javaClass.simpleName})")
              }
            }
          }
          false
        }
        FeatureStatus.DOWNLOADING -> {
          available = false
          log("AndroidLocalTranslate: Gemini Nano DOWNLOADING; deferring to fallback")
          false
        }
        else -> {
          available = false
          log("AndroidLocalTranslate: Gemini Nano status=$status (unavailable)")
          false
        }
      }
    } catch (e: CancellationException) {
      throw e
    } catch (t: Throwable) {
      available = false
      log("AndroidLocalTranslate: Gemini Nano status check failed (${t.javaClass.simpleName})")
      false
    }
  }

  override suspend fun translate(text: String, direction: LocalTranslationDirection): String? {
    if (!available) return null
    val client = clientOrNull() ?: return null
    val prompt = buildPrompt(text, direction)
    return try {
      val request = generateContentRequest(TextPart(prompt)) {
        temperature = 0f
        maxOutputTokens = 256
        candidateCount = 1
      }
      val raw = client.generateContent(request).candidates.firstOrNull()?.text ?: return null
      cleanModelOutput(raw, direction)
    } catch (e: CancellationException) {
      throw e
    } catch (t: Throwable) {
      log("AndroidLocalTranslate: Gemini Nano translate failed (${t.javaClass.simpleName})")
      null
    }
  }

  override fun close() {
    scope.cancel()
    try { model?.close() } catch (_: Throwable) {}
    model = null
    available = false
  }

  companion object {
    internal fun buildPrompt(text: String, direction: LocalTranslationDirection): String = when (direction) {
      LocalTranslationDirection.EN_TO_ZH_TW ->
        "Translate the following English speech transcript into natural Taiwan Traditional Chinese (繁體中文). Output ONLY the translation without quotes or explanation.\n\n$text"
      LocalTranslationDirection.ZH_TO_EN ->
        "Translate the following Mandarin Chinese speech transcript into natural English. Output ONLY the translation without quotes or explanation.\n\n$text"
      LocalTranslationDirection.EN_TO_MULTILINGUAL -> error("Multilingual targets require the bundled translator")
    }

    internal fun cleanModelOutput(raw: String, direction: LocalTranslationDirection): String? {
      val cleaned = raw.trim()
        .removePrefix("\"").removeSuffix("\"")
        .removePrefix("「").removeSuffix("」")
        .trim()
      if (cleaned.isEmpty()) return null
      return if (direction == LocalTranslationDirection.EN_TO_ZH_TW) {
        // Safety net: ensure Taiwan Traditional Chinese even if Nano emits a Simplified glyph.
        OpenCcS2Twp.convert(cleaned)
      } else {
        cleaned
      }
    }
  }
}

/**
 * Tier 2: Google ML Kit Translate (`com.google.mlkit:translate:17.0.3`) + bundled
 * Apache-2.0 OpenCC `s2twp` (`zh-Hans` -> `zh-TW`). Works on all Android devices
 * completely offline once the ~30 MB `en`/`zh` translation models are cached.
 */
internal class MlKitLocalTranslator(
  private val log: (String) -> Unit = {},
) : LocalTextTranslator {
  override val name = "mlkit-translate"
  override val preferredPartialDebounceMs = 350L

  private val lock = Any()
  private val clients = mutableMapOf<LocalTranslationDirection, Translator>()
  private val readyDirections = mutableSetOf<LocalTranslationDirection>()

  private fun clientFor(direction: LocalTranslationDirection): Translator? = synchronized(lock) {
    clients[direction]?.let { return it }
    val (src, dst) = when (direction) {
      LocalTranslationDirection.EN_TO_ZH_TW -> TranslateLanguage.ENGLISH to TranslateLanguage.CHINESE
      LocalTranslationDirection.ZH_TO_EN -> TranslateLanguage.CHINESE to TranslateLanguage.ENGLISH
      LocalTranslationDirection.EN_TO_MULTILINGUAL -> return null
    }
    try {
      Translation.getClient(
        TranslatorOptions.Builder()
          .setSourceLanguage(src)
          .setTargetLanguage(dst)
          .build(),
      ).also { clients[direction] = it }
    } catch (t: Throwable) {
      log("AndroidLocalTranslate: ML Kit client unavailable (${t.javaClass.simpleName})")
      null
    }
  }

  override suspend fun prepare(direction: LocalTranslationDirection): Boolean {
    val client = clientFor(direction) ?: return false
    return try {
      client.downloadModelIfNeeded(DownloadConditions.Builder().build()).awaitResult()
      synchronized(lock) { readyDirections.add(direction) }
      log("AndroidLocalTranslate: ML Kit model ready direction=$direction")
      true
    } catch (e: CancellationException) {
      throw e
    } catch (t: Throwable) {
      log("AndroidLocalTranslate: ML Kit prepare failed direction=$direction (${t.javaClass.simpleName})")
      false
    }
  }

  override suspend fun translate(text: String, direction: LocalTranslationDirection): String? {
    val client = clientFor(direction) ?: return null
    val isPrepared = synchronized(lock) { direction in readyDirections }
    if (!isPrepared && !prepare(direction)) return null
    return try {
      val translated = client.translate(text).awaitResult()?.trim().orEmpty()
      if (translated.isEmpty()) return null
      if (direction == LocalTranslationDirection.EN_TO_ZH_TW) {
        // ML Kit normalizes zh-TW -> zh (Simplified); convert to Taiwan Traditional + phrases.
        OpenCcS2Twp.convert(translated)
      } else {
        translated
      }
    } catch (e: CancellationException) {
      throw e
    } catch (t: Throwable) {
      log("AndroidLocalTranslate: ML Kit translate failed (${t.javaClass.simpleName})")
      null
    }
  }

  override fun close() {
    val toClose = synchronized(lock) {
      readyDirections.clear()
      clients.values.toList().also { clients.clear() }
    }
    toClose.forEach { try { it.close() } catch (_: Throwable) {} }
  }

  private suspend fun <T> Task<T>.awaitResult(): T = suspendCancellableCoroutine { cont ->
    addOnSuccessListener { value -> if (cont.isActive) cont.resume(value) }
    addOnFailureListener { error -> if (cont.isActive) cont.resumeWithException(error) }
    addOnCanceledListener { cont.cancel() }
  }
}

/**
 * Hybrid on-device translator: prefers Tier 1 (Gemini Nano via AICore) when available,
 * and falls back seamlessly to Tier 2 (ML Kit Translate + OpenCC s2twp) on non-AICore
 * phones or whenever Tier 1 is unavailable/busy/throttled.
 */
internal class HybridLocalTranslator(
  private val primary: LocalTextTranslator,
  private val fallback: LocalTextTranslator,
  private val nowMs: () -> Long = System::currentTimeMillis,
  private val primaryCooldownMs: Long = 15_000L,
  private val log: (String) -> Unit = {},
) : LocalTextTranslator {
  override val name = "${primary.name}+${fallback.name}"

  @Volatile private var primaryReady = false
  @Volatile private var fallbackReady = false
  @Volatile private var primaryCooldownUntilMs = 0L

  override val preferredPartialDebounceMs: Long
    get() = if (primaryReady && nowMs() >= primaryCooldownUntilMs) {
      primary.preferredPartialDebounceMs
    } else {
      fallback.preferredPartialDebounceMs
    }

  override suspend fun prepare(direction: LocalTranslationDirection): Boolean {
    primaryReady = primary.prepare(direction)
    fallbackReady = fallback.prepare(direction)
    log("AndroidLocalTranslate: prepare direction=$direction ${primary.name}=$primaryReady ${fallback.name}=$fallbackReady")
    return primaryReady || fallbackReady
  }

  override suspend fun translate(text: String, direction: LocalTranslationDirection): String? {
    if (primaryReady && nowMs() >= primaryCooldownUntilMs) {
      val primaryResult = primary.translate(text, direction)
      if (!primaryResult.isNullOrBlank()) return primaryResult
      primaryCooldownUntilMs = nowMs() + primaryCooldownMs
      log("AndroidLocalTranslate: ${primary.name} returned empty/error; cooling down ${primaryCooldownMs}ms and using ${fallback.name}")
    }
    if (!fallbackReady) {
      fallbackReady = fallback.prepare(direction)
    }
    return fallback.translate(text, direction)
  }

  override fun close() {
    primary.close()
    fallback.close()
  }
}
