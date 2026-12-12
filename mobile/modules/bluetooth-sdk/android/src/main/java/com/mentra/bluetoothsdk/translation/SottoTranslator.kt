package com.mentra.bluetoothsdk.translation

import android.content.Context
import com.mentra.bluetoothsdk.BuildConfig
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** True only for the build whose application id was configured as offline Easy2See. */
internal fun isOfflineSottoAppId(
  packageName: String,
  configuredAppId: String = BuildConfig.EASY2SEE_OFFLINE_APP_ID,
): Boolean = configuredAppId.isNotEmpty() && packageName == configuredAppId

internal fun Context.isEasy2SeeOfflineApp(): Boolean = isOfflineSottoAppId(packageName)

/** Base assets first (fused universal APK), then the install-time AI pack split. */
internal fun Context.openBundledModel(asset: String): InputStream = try {
  assets.open(asset)
} catch (missing: IOException) {
  createPackageContext(packageName, 0).assets.open(asset)
}

/** Publish only complete assets. Both model loaders run on workers, never at app startup. */
internal fun File.installBundledModel(openAsset: () -> InputStream) {
  if (isFile) return
  val directory = requireNotNull(parentFile)
  if (!directory.isDirectory) check(directory.mkdirs() || directory.isDirectory)
  val stage = File.createTempFile(name, ".part", directory)
  try {
    openAsset().use { input -> stage.outputStream().use { input.copyTo(it, 256 * 1024) } }
    check(stage.renameTo(this)) { "Could not publish bundled model" }
  } finally {
    stage.delete()
  }
}

internal fun File.matchesSha256(expected: String, checkActive: () -> Unit = {}): Boolean {
  val digest = MessageDigest.getInstance("SHA-256")
  inputStream().use { input ->
    val buffer = ByteArray(128 * 1024)
    while (true) {
      checkActive()
      val read = input.read(buffer)
      if (read == -1) break
      digest.update(buffer, 0, read)
    }
  }
  return digest.digest().joinToString("") { "%02x".format(it.toInt() and 255) } == expected
}

/** One EN_TO_ZH_TW local pipeline run. Call [run] and [translate] on the pipeline's IO dispatcher. */
internal class SottoTranslator(
  private val model: File,
  private val log: (String) -> Unit,
  private val expectedSha256: String = MODELS.getValue(model.name),
  private val bundledAsset: (() -> InputStream)? = null,
  private val readLexicon: () -> String = { BuildConfig.DEFAULT_TRANSLATION_LEXICON },
  private val multilingualTarget: String? = null,
  private val bindings: () -> SottoBindings = { SottoNative },
) {
  internal data class TranslationResult(
    val text: String,
    val lexiconRevision: Long,
  )

  private data class PendingLexicon(
    val revision: Long,
    val lexicon: TaiwanLexicon,
  )

  private val ready = CompletableDeferred<Boolean>()
  private val nativeLock = Any()
  private val lexiconLock = Any()
  private var handle = 0L
  private val history = ArrayDeque<String>()
  private var lastPartial: Pair<String, String>? = null
  // Guarded by nativeLock; pendingLexicon is guarded by leaf lexiconLock so updateLexicon
  // can publish atomically with the pipeline's stateLock without blocking on inference.
  private var lexicon: TaiwanLexicon = TaiwanLexicon.parse("")
  private var lexiconOverride: TaiwanLexicon? = null
  private var pendingLexicon: PendingLexicon? = null
  private var appliedLexiconRevision: Long = 0L

  /** Hold the slot until close so a quick restart cannot load two copies of the model. */
  suspend fun run(slot: Mutex) {
    try {
      slot.withLock {
        try {
          val opened = open()
          ready.complete(opened)
          if (opened) awaitCancellation()
        } finally {
          synchronized(nativeLock) {
            if (handle != 0L) {
              val closing = handle
              handle = 0L
              attempt("close") { bindings().close(closing) }
            }
            history.clear()
            lastPartial = null
          }
        }
      }
    } finally {
      ready.cancel()
    }
  }

  // Also unblocks waiters if the launch that would have run Sotto was cancelled before dispatch.
  fun cancelPending() {
    ready.cancel()
  }

  private suspend fun open(): Boolean {
    val coroutine = currentCoroutineContext()
    val verifiedPair = attempt("verify") {
      val initial = if (multilingualTarget == null) TaiwanLexicon.parse(readLexicon()) else null
      bundledAsset?.let { model.installBundledModel(it) }
      val verified = model.matchesSha256(expectedSha256) { coroutine.ensureActive() }
      verified to initial
    } ?: return false
    val (verified, initial) = verifiedPair
    if (!verified) {
      log("AndroidLocalTranslate: backend=sotto verify failed (sha256-mismatch)")
      return false
    }

    coroutine.ensureActive()
    val opened = attempt("open") { bindings().open(model.absolutePath) } ?: return false
    if (opened == 0L) {
      log("AndroidLocalTranslate: backend=sotto open failed (zero-handle)")
      return false
    }
    synchronized(nativeLock) {
      handle = opened
      if (initial != null) lexicon = initial
      if (multilingualTarget == null) syncLexiconLocked()
    }
    log("AndroidLocalTranslate: selected backend=${if (multilingualTarget == null) "sotto" else "lmt"}")
    log("AndroidLocalTranslate: verified model=${model.name}")
    return true
  }

  private fun syncLexiconLocked() {
    val latest = synchronized(lexiconLock) { pendingLexicon } ?: return
    if (latest.revision != appliedLexiconRevision || lexiconOverride !== latest.lexicon) {
      lexiconOverride = latest.lexicon
      lexicon = latest.lexicon
      appliedLexiconRevision = latest.revision
      lastPartial = null
    }
  }

  fun updateLexicon(newLexicon: TaiwanLexicon, revision: Long = 0L) {
    if (multilingualTarget != null) return
    synchronized(lexiconLock) {
      val nextRevision = if (revision > 0L) revision else (pendingLexicon?.revision ?: 0L) + 1L
      val current = pendingLexicon
      if (current == null || nextRevision >= current.revision) {
        pendingLexicon = PendingLexicon(nextRevision, newLexicon)
      }
    }
  }

  suspend fun translate(text: String, isFinal: Boolean): String? =
    translateWithRevision(text, isFinal)?.text

  internal suspend fun translateWithRevision(text: String, isFinal: Boolean): TranslationResult? {
    if (!ready.await()) return null
    return synchronized(nativeLock) {
      if (handle == 0L) return@synchronized null
      if (multilingualTarget == null) syncLexiconLocked()
      val revision = appliedLexiconRevision
      val translated = lastPartial?.takeIf { it.first == text }?.second ?: if (multilingualTarget != null) {
        val source = if (multilingualTarget == "English") "Chinese" else "English"
        val prompt = "<|im_start|>user\nTranslate the following text from $source into $multilingualTarget:\n" +
          "$source: $text\n$multilingualTarget:<|im_end|>\n<|im_start|>assistant\n"
        attempt("translate") { bindings().translate(handle, prompt).trim() }
      } else {
        lexicon.translate(text) { source ->
          val prompt = "<|im_start|>user\nCTX:\n" + history.joinToString("\n") +
            "\n\nCUR:\n" + source + "<|im_end|>\n<|im_start|>assistant\n"
          attempt("translate") { bindings().translate(handle, prompt).trim() }
        }
      }
      if (multilingualTarget == null && isFinal) {
        if (history.size == MAX_CONTEXT_LINES) history.removeFirst()
        history.addLast(text)
      }
      // The final speech pass often confirms the very last partial verbatim.
      // Never cache a partial computed before a newer glossary revision arrived.
      val stillCurrent = multilingualTarget != null ||
        synchronized(lexiconLock) { (pendingLexicon?.revision ?: revision) == revision }
      lastPartial = if (!isFinal && !translated.isNullOrEmpty() && stillCurrent) text to translated else null
      if (translated?.isEmpty() == true) {
        log("AndroidLocalTranslate: backend=sotto translate failed (empty-output)")
      }
      translated?.takeIf(String::isNotEmpty)?.let { TranslationResult(it, revision) }
    }
  }

  private inline fun <T> attempt(operation: String, block: () -> T): T? = try {
    block()
  } catch (e: CancellationException) {
    throw e
  } catch (e: Exception) {
    log("AndroidLocalTranslate: backend=sotto $operation failed (${e.javaClass.simpleName})")
    null
  } catch (e: LinkageError) {
    log("AndroidLocalTranslate: backend=sotto $operation failed (${e.javaClass.simpleName})")
    null
  }

  companion object {
    const val SOTTO = "Sotto-EN-ZH-TW-0.6B-Q5_K_M.gguf"
    const val LMT = "LMT-60-0.6B.Q4_K_M.gguf"
    val targets = BuildConfig.OFFLINE_TARGETS.associate { it[0] to it[1] }
    private const val MAX_CONTEXT_LINES = 3
    // Prefer the low-latency model when provisioned. Only the selected file is
    // opened and verified; a failed check must not silently switch models.
    private val MODELS = linkedMapOf(
      SOTTO to "4c4fc4dc1eb08ddf1e2c27b329c48882071dfd53150bba04846fdc4e17bc671a",
      "Sotto-EN-ZH-TW-1.7B-Q5_K_M.gguf" to "f7e5c35d2dbb8674badd3321545bc21bb99a3f3443c49ae68a06dde0fe8762e6",
    )

    fun multilingual(context: Context, target: String, log: (String) -> Unit): SottoTranslator {
      val asset = "models/$LMT"
      return SottoTranslator(File(context.filesDir, asset), log,
        expectedSha256 = "743c6cdc13294b5c470ec0e89e79d64f96ef0cab94ce1285c78da4dc0f56be5c",
        bundledAsset = { context.openBundledModel(asset) }, multilingualTarget = target)
    }

    fun forApp(context: Context, log: (String) -> Unit): SottoTranslator? {
      if (context.isEasy2SeeOfflineApp()) {
        val asset = "models/${MODELS.keys.first()}"
        return SottoTranslator(File(context.filesDir, asset), log, bundledAsset = { context.openBundledModel(asset) },
          readLexicon = { TaiwanLexicon.read(context.filesDir) })
      }
      return locateModel(context.getExternalFilesDir(null))?.let {
        SottoTranslator(it, log, readLexicon = { TaiwanLexicon.read(context.filesDir) })
      }
    }

    fun locateModel(externalFilesDir: File?): File? {
      val directory = File(externalFilesDir ?: return null, "models")
      return MODELS.keys.firstNotNullOfOrNull { name -> File(directory, name).takeIf(File::isFile) }
    }
  }
}
