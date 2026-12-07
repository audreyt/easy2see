package com.mentra.bluetoothsdk.utils

import java.text.BreakIterator
import java.util.Locale

/** UTF-16 wrapping with composed-character boundaries and hanging punctuation. */
internal object G2CaptionWrapping {
  private val noStart = "，。、；：！？）」』》】〕〉…—·.,!?;:)]}།༎་".toSet()
  private val noEnd = "（「『《【〔〈([{".toSet()

  fun wrap(
    source: G2TwoToneCaptionRenderer.WrappedLine,
    font: G2TwoToneCaptionRenderer.TextMeasurer,
    maxWidth: Float,
  ): List<G2TwoToneCaptionRenderer.WrappedLine> {
    val text = source.text
    if (text.isBlank()) return emptyList()
    val characters = BreakIterator.getCharacterInstance(Locale.ROOT).apply { setText(text) }
    val breaks = BreakIterator.getLineInstance(Locale.forLanguageTag(
      if (G2TwoToneCaptionRenderer.containsTibetan(text)) "bo" else "zh-Hant-TW"
    )).apply { setText(text) }
    val out = mutableListOf<G2TwoToneCaptionRenderer.WrappedLine>()
    var start = 0
    while (start < text.length) {
      if (start > 0) while (start < text.length && text[start] == ' ') start++
      if (start == text.length) break
      var end = characters.following(start)
      var next = characters.following(end)
      while (next != BreakIterator.DONE && font.measure(text.substring(start, next)) <= maxWidth) {
        end = next
        next = characters.following(end)
      }
      // Prefer language word boundaries, unless a single word exceeds the entire row.
      if (end < text.length && !text[end].isWhitespace() && !breaks.isBoundary(end)) {
        val wordEnd = breaks.preceding(end)
        if (wordEnd > start) end = wordEnd
      }
      if (end < text.length && text[end] in noStart) {
        val extended = characters.following(end)
        if (font.measure(text.substring(start, extended)) <= maxWidth + 6) {
          end = extended
        } else {
          val prev = characters.preceding(end)
          if (prev > start && text[prev] !in noEnd) end = prev
        }
      }
      if (end < text.length) {
        val last = characters.preceding(end)
        if (last > start && text[last] in noEnd) end = last
      }
      if (end <= start) end = characters.following(start)
      out += source.copy(
        text = text.substring(start, end),
        spokenUTF16 = if (source.isCurrent) (source.spokenUTF16 - start).coerceIn(0, end - start) else 0,
        startsUpcomingSection = out.isEmpty() && source.startsUpcomingSection,
        startsUpcomingClause = out.isEmpty() && source.startsUpcomingClause,
      )
      start = end
    }
    return out
  }
}
