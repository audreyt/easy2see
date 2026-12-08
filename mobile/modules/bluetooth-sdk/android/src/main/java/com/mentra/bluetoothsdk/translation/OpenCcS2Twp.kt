package com.mentra.bluetoothsdk.translation

import java.io.BufferedReader
import java.io.InputStreamReader
import java.util.zip.GZIPInputStream

/**
 * Pure-Kotlin OpenCC `s2twp` converter (Simplified Chinese -> Taiwan Traditional
 * Chinese with Taiwan phrases and standard character variants).
 *
 * Loads packed Apache-2.0 upstream BYVoid/OpenCC tables from classpath resources
 * (`opencc/st.tsv.gz` for Stage 1 STPhrases+STCharacters, `opencc/tw.tsv.gz` for
 * Stage 2 TWPhrases+TWVariantsPhrases+TWVariants) so both Android runtime and
 * JVM unit tests run the exact same deterministic two-stage greedy longest-match
 * conversion.
 */
internal object OpenCcS2Twp {
  private class Stage(
    private val map: Map<String, String>,
    private val maxKeyLen: Int,
    private val firstChars: BooleanArray,
  ) {
    fun convert(input: String): String {
      if (input.isEmpty() || map.isEmpty()) return input
      val out = StringBuilder(input.length)
      var i = 0
      val n = input.length
      while (i < n) {
        val ch = input[i]
        if (!firstChars[ch.code]) {
          out.append(ch)
          i++
          continue
        }
        var matched = false
        val limit = minOf(maxKeyLen, n - i)
        for (len in limit downTo 1) {
          val replacement = map[input.substring(i, i + len)]
          if (replacement != null) {
            out.append(replacement)
            i += len
            matched = true
            break
          }
        }
        if (!matched) {
          out.append(ch)
          i++
        }
      }
      return out.toString()
    }
  }

  private val stage1: Stage by lazy { loadStage("/opencc/st.tsv.gz") }
  private val stage2: Stage by lazy { loadStage("/opencc/tw.tsv.gz") }

  private fun loadStage(resourcePath: String): Stage {
    val stream = OpenCcS2Twp::class.java.getResourceAsStream(resourcePath)
      ?: throw IllegalStateException("Missing OpenCC resource: $resourcePath")
    val map = HashMap<String, String>(65536)
    val firstChars = BooleanArray(65536)
    var maxLen = 0
    GZIPInputStream(stream).use { gz ->
      BufferedReader(InputStreamReader(gz, Charsets.UTF_8)).use { reader ->
        var line = reader.readLine()
        while (line != null) {
          val tab = line.indexOf('\t')
          if (tab > 0 && tab + 1 < line.length) {
            val key = line.substring(0, tab)
            val value = line.substring(tab + 1)
            map[key] = value
            firstChars[key[0].code] = true
            if (key.length > maxLen) maxLen = key.length
          }
          line = reader.readLine()
        }
      }
    }
    return Stage(map, maxLen, firstChars)
  }

  fun convert(text: String): String {
    if (text.isEmpty()) return text
    return stage2.convert(stage1.convert(text))
  }
}
