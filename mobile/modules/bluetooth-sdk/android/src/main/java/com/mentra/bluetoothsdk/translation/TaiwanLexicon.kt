package com.mentra.bluetoothsdk.translation

import com.mentra.bluetoothsdk.BluetoothSdkException
import com.mentra.bluetoothsdk.BuildConfig
import java.io.File
import java.util.Locale
import kotlinx.coroutines.CancellationException

/** Thrown when a validated glossary was persisted to disk, but live session publication failed. */
internal class TranslationLexiconRefreshException(cause: Throwable) :
  RuntimeException("Saved glossary could not be published to active translation session.", cause)

/** Protect names in the translation only. Match each complete ASR revision from scratch. */
internal class TaiwanLexicon private constructor(
  private val terms: Map<String, String>,
  private val canonicalEntries: List<Pair<String, String>> = emptyList(),
) {
  companion object {
    const val MAX_BYTES = 65536
    const val REFRESH_FAILED_ERROR_CODE = "LEXICON_REFRESH_FAILED"
    const val SAVE_FAILED_ERROR_CODE = "LEXICON_SAVE_FAILED"
    private const val FILE = "translation-lexicon.txt"
    private val spaces = Regex("\\s+")
    private val marker = Regex("\\[NAME_(\\d+)]")

    fun parse(text: String): TaiwanLexicon {
      require(text.toByteArray(Charsets.UTF_8).size <= MAX_BYTES) { "Glossary exceeds 64 KiB" }
      val entries = mutableMapOf<String, String>()
      val canonical = mutableListOf<Pair<String, String>>()
      text.removePrefix("\uFEFF").lineSequence().forEachIndexed { index, raw ->
        val line = raw.trim()
        require('\u0000' !in line) { "Line ${index + 1}: invalid character" }
        if (line.isEmpty() || line.startsWith('#')) return@forEachIndexed
        val parts = line.split("=>", limit = 3).map(String::trim)
        require(parts.size == 2 && parts.none(String::isEmpty)) { "Line ${index + 1}: expected source => translation" }
        val source = spaces.replace(parts[0], " ")
        val key = source.lowercase(Locale.ROOT)
        require(entries.put(key, parts[1]) == null) { "Line ${index + 1}: duplicate source" }
        canonical.add(source to parts[1])
      }
      val lexicon = TaiwanLexicon(entries, canonical)
      require(lexicon.canonicalText().toByteArray(Charsets.UTF_8).size <= MAX_BYTES) {
        "Glossary exceeds 64 KiB"
      }
      return lexicon
    }

    fun read(dir: File): String {
      val file = File(dir, FILE)
      return if (file.exists()) file.readText() else BuildConfig.DEFAULT_TRANSLATION_LEXICON
    }

    fun save(dir: File, text: String): TaiwanLexicon {
      val lexicon = parse(text)
      val staged = File.createTempFile("lexicon-", ".tmp", dir)
      try {
        staged.writeText(text)
        check(staged.renameTo(File(dir, FILE))) { "Could not save glossary" }
      } finally {
        staged.delete()
      }
      return lexicon
    }

    /**
     * Persist first, then publish into the active session. Distinguishes persistence
     * failures (previous glossary unchanged) from post-save publication failures.
     */
    internal fun saveAndPublish(
      dir: File,
      text: String,
      publish: (TaiwanLexicon) -> Unit,
    ): TaiwanLexicon {
      val lexicon = save(dir, text)
      try {
        publish(lexicon)
      } catch (e: CancellationException) {
        throw e
      } catch (t: Throwable) {
        throw TranslationLexiconRefreshException(t)
      }
      return lexicon
    }

    /**
     * Persist and publish the glossary for native module bridges. Always returns [Unit]
     * (never an unbridged object) and maps failures to sanitized [BluetoothSdkException]
     * codes with no filesystem paths, glossary terms, or raw causes attached.
     */
    internal fun saveAndPublishForBridge(
      dir: File,
      text: String,
      publish: (TaiwanLexicon) -> Unit,
    ) {
      try {
        saveAndPublish(dir, text, publish)
      } catch (e: CancellationException) {
        throw e
      } catch (_: TranslationLexiconRefreshException) {
        // Sanitized: never include filesystem paths or glossary terms in bridge errors.
        throw BluetoothSdkException(
          REFRESH_FAILED_ERROR_CODE,
          "Saved glossary could not refresh the active translation session.",
        )
      } catch (_: Throwable) {
        throw BluetoothSdkException(
          SAVE_FAILED_ERROR_CODE,
          "Could not save the glossary on this device.",
        )
      }
    }
  }

  fun canonicalText(): String =
    canonicalEntries.joinToString("") { "${it.first} => ${it.second}\n" }

  private val pattern = if (terms.isEmpty()) null else terms.keys.sortedByDescending { it.length }
    .joinToString("|") { name -> name.split(' ').joinToString("\\s+") { Regex.escape(it) } }
    .let { Regex("(?<![\\p{L}\\p{N}_])(?:$it)(?![\\p{L}\\p{N}_])", RegexOption.IGNORE_CASE) }

  fun translate(text: String, infer: (String) -> String?): String? {
    if (pattern == null) return infer(text)
    val matches = pattern.findAll(text).toList()
    if (matches.isEmpty()) return infer(text)
    val names = matches.map { match ->
      terms.getValue(spaces.replace(match.value, " ").lowercase(Locale.ROOT))
    }
    if (matches.singleOrNull()?.value == text) return names.single()

    // Keep the sentence intact for natural word order. Never expose a lost,
    // duplicated or invented placeholder if the model rewrites the markup.
    if (!marker.containsMatchIn(text)) {
      var index = 0
      val masked = pattern.replace(text) { "[NAME_${index++}]" }
      val result = infer(masked) ?: return null
      val ids = marker.findAll(result).map { it.groupValues[1].toIntOrNull() }.toList()
      if (ids.size == names.size && ids.toSet() == names.indices.toSet()) {
        return marker.replace(result) { names[it.groupValues[1].toInt()] }
      }
    }
    val result = StringBuilder()
    var start = 0
    for ((i, match) in matches.withIndex()) {
      val before = text.substring(start, match.range.first).trim()
      if (before.isNotEmpty()) result.append(infer(before) ?: return null)
      result.append(names[i])
      start = match.range.last + 1
    }
    val tail = text.substring(start).trim()
    if (tail.isNotEmpty()) result.append(infer(tail) ?: return null)
    return result.toString()
  }
}
