package com.mentra.bluetoothsdk.utils

import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.Input
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.LayoutOutput
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.PlacedLine
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.TextMeasurer
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.WrappedLine
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/** Stationary teleprompter rows and tail-anchored rolling translations. */
internal object G2CaptionInlineLayout {
  private val newlines = Regex("[\\n\\r\\u000B\\u000C\\u0085\\u2028\\u2029]")

  fun layout(input: Input, font: TextMeasurer): LayoutOutput {
    val width = max(16f, input.width - 8f)
    val tibetan = G2TwoToneCaptionRenderer.containsTibetan(input.current + input.upcoming)
    val current = mutableListOf<WrappedLine>()
    var offset = 0
    for (paragraph in input.current.split(newlines)) {
      if (paragraph.isNotEmpty()) {
        current += G2CaptionWrapping.wrap(WrappedLine(paragraph, true,
          (input.spokenChars - offset).coerceIn(0, paragraph.length)), font, width)
      }
      offset += paragraph.length + 1
    }
    val upcoming = input.upcoming.split(newlines).map { it.trim() }.filter { it.isNotEmpty() }
      .flatMapIndexed { index, clause ->
        G2CaptionWrapping.wrap(WrappedLine(clause, false, 0,
          index == 0 && current.isNotEmpty(), index > 0), font, width)
      }
    val all = current + upcoming
    if (all.isEmpty()) return LayoutOutput(emptyList(), emptyList(), 0)
    val inkHeight = if (tibetan) min(29f, ceil(font.ascent + font.descent))
      else min(ceil(font.ascent + font.descent), ceil(input.fontSize * 1.16f))
    val step = if (tibetan) 30f else ceil(input.fontSize * 1.25f)
    val bands = max(1, (input.height + 99) / 100)
    val heights = (0 until bands).map { min(100, input.height - it * 100).toFloat() }
    val capacities = heights.map { max(1, floor(it / max(16f, step)).toInt()) }
    val maxVisible = capacities.sum()
    var windowStart = 0
    if (input.upcoming.isEmpty() && input.spokenChars >= input.current.length && all.size > maxVisible) {
      windowStart = max(0, all.size - maxVisible)
    } else if (current.size > max(1, maxVisible - 2) && all.size > maxVisible) {
      val active = if (input.spokenChars == 0) 0 else
        current.indexOfFirst { it.spokenUTF16 < it.text.length }.let { if (it < 0) max(0, current.size - 1) else it }
      windowStart = min(max(0, active - 1), max(0, all.size - maxVisible))
    }
    val visible = all.drop(windowStart).take(maxVisible)
    val placed = mutableListOf<PlacedLine>()
    var cursor = 0
    for (band in 0 until bands) {
      if (cursor == visible.size) break
      val count = min(capacities[band], visible.size - cursor)
      val lines = visible.subList(cursor, cursor + count)
      cursor += count
      val top = band * 100f
      val height = heights[band]
      val lineInk = min(inkHeight, floor(height / max(1, count)))
      val paragraphBreak = lines.drop(1).any { it.startsUpcomingSection }
      val topInset = when {
        band > 0 && lines[0].startsUpcomingSection -> 7f
        tibetan -> if (band == 0) 2f else 3f
        paragraphBreak -> 1f
        else -> 2f
      }
      val bottomInset = if (tibetan) 3f else if (paragraphBreak) 1f else 2f
      var slack = max(0f, max(0f, height - topInset - bottomInset) - count * lineInk)
      val gaps = FloatArray(max(0, count - 1))
      if (count > 1) {
        val base = min(2f, floor(slack / (count - 1)))
        for (i in gaps.indices) gaps[i] += base
        slack -= base * (count - 1)
      }
      for (i in 1 until count) if (lines[i].startsUpcomingSection) {
        val gap = min(slack, 8f)
        gaps[i - 1] += gap
        slack -= gap
      }
      for (i in 1 until count) if (lines[i].startsUpcomingClause && !lines[i].startsUpcomingSection) {
        val gap = min(slack, 2f)
        gaps[i - 1] += gap
        slack -= gap
      }
      if (count > 1 && slack > 0) {
        val gap = min(if (tibetan) 2f else 3f, floor(slack / (count - 1)))
        for (i in gaps.indices) gaps[i] += gap
      }
      val descent = if (tibetan) ceil(font.descent * 0.72f) else max(4f, floor(font.descent * 0.8f))
      val baselineOffset = min(if (tibetan) ceil(font.ascent) else ceil(input.fontSize * 0.92f),
        max(1f, lineInk - descent))
      val maxBaseline = top + height - descent - if (tibetan) 1f else 0f
      var y = top + topInset
      for (i in lines.indices) {
        placed += PlacedLine(lines[i], y, min(maxBaseline, y + baselineOffset), band)
        y += lineInk + gaps.getOrElse(i) { 0f }
      }
    }
    return LayoutOutput(all, placed, windowStart)
  }
}
