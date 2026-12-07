package com.mentra.bluetoothsdk.translation

/** Removes cross-script BPE glitches without changing non-Tibetan translations. */
object GeminiTibetanSanitizer {
  fun sanitize(text: String, targetLanguage: String): String {
    if (!GeminiTranslationConfig.isTibetanLanguage(targetLanguage) || text.isEmpty()) return text
    val scalars = text.codePoints().toArray()
    val kept = StringBuilder()
    var i = 0
    while (i < scalars.size) {
      val scalar = scalars[i]
      when {
        tibetan(scalar) || common(scalar) -> { kept.appendCodePoint(scalar); i++ }
        asciiLetter(scalar) -> {
          val start = i
          while (i < scalars.size && asciiLetter(scalars[i])) i++
          val embedded = start > 0 && tibetan(scalars[start - 1]) &&
            i < scalars.size && tibetan(scalars[i]) && i - start <= 3 &&
            (start until i).all { scalars[it] in 0x61..0x7a }
          if (!embedded) for (n in start until i) kept.appendCodePoint(scalars[n])
        }
        else -> i++
      }
    }
    return kept.toString().replace(Regex(" +"), " ").trim()
  }

  private fun tibetan(v: Int) = v in 0x0f00..0x0fff
  private fun asciiLetter(v: Int) = v in 0x41..0x5a || v in 0x61..0x7a
  private fun common(v: Int) = v == 0x20 || v == 0x0a || v == 0x09 ||
    v in 0x30..0x39 || v in 0x21..0x2f || v in 0x3a..0x40 ||
    v in 0x5b..0x60 || v in 0x7b..0x7e || v in 0x2000..0x206f ||
    v in 0x3000..0x303f || v in 0x4e00..0x9fff || v in 0x3400..0x4dbf ||
    v in 0xff00..0xffef
}
