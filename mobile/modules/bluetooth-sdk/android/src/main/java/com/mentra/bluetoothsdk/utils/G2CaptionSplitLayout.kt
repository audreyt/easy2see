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

/** Tail-anchored dim source above the divider and bright translation below it. */
internal object G2CaptionSplitLayout {
  fun layout(input: Input, primary: TextMeasurer, secondary: TextMeasurer): LayoutOutput {
    val width = max(16f, input.width - 8f)
    fun wrap(text: String, font: TextMeasurer, current: Boolean): List<WrappedLine> =
      text.split(Regex("[\\n\\r\\u000B\\u000C\\u0085\\u2028\\u2029]"))
        .map { it.trim() }.filter { it.isNotEmpty() }.flatMap {
          G2CaptionWrapping.wrap(WrappedLine(it, current, if (current) it.length else 0), font, width)
        }
    val source = wrap(input.secondary, secondary, false)
    val target = wrap(input.current, primary, true)
    val twoBands = input.height > 100
    val topHeight = if (twoBands) 100f else floor(input.height / 2f)
    val placed = mutableListOf<PlacedLine>()
    // Keep the two bands' asymmetric baseline/inset policies explicit.
    if (source.isNotEmpty() && topHeight >= 20) {
      val bo = G2TwoToneCaptionRenderer.containsTibetan(input.secondary)
      val size = secondary.size
      val ascent = secondary.ascent
      val descent = secondary.descent
      val ink = if (bo) min(29f, ceil(ascent + descent)) else min(ceil(ascent + descent), ceil(size * 1.16f))
      val step = if (bo) 30f else ceil(size * 1.25f)
      val clearance = if (twoBands) 3f else 2f
      val inset = if (twoBands) (if (bo) 2f else 4f) else 1f
      val bottomMargin = if (twoBands) (if (bo) 3f else 4f) else 1f
      val region = max(16f, topHeight - clearance - inset - bottomMargin)
      val cap = min(3, max(1, floor((topHeight - clearance) / max(16f, step)).toInt()))
      val lines = source.takeLast(cap)
      val count = lines.size
      val lineInk = min(ink, floor(region / max(1, count)))
      val gap = if (count > 1) min(if (bo) 2f else 5f,
        max(if (bo) 1f else 2f, floor((region - count * lineInk) / (count - 1)))) else 0f
      val total = count * lineInk + max(0, count - 1) * gap
      val bottom = topHeight - clearance - bottomMargin
      var y = max(inset, bottom - total)
      val baselineOffset = if (bo) min(ceil(ascent), max(1f, lineInk - ceil(descent * 0.72f)))
        else min(ceil(size * 0.92f), max(1f, lineInk - max(4f, floor(descent * 0.8f))))
      val maxBaseline = if (bo) topHeight - clearance - ceil(descent * 0.72f) else bottom
      for (line in lines) {
        placed += PlacedLine(line, y, min(maxBaseline, y + baselineOffset), 0)
        y += lineInk + gap
      }
    }
    val height = input.height - topHeight
    if (target.isNotEmpty() && height >= 20) {
      val bo = G2TwoToneCaptionRenderer.containsTibetan(input.current)
      val size = if (bo) primary.size else input.fontSize
      val ascent = primary.ascent
      val descent = primary.descent
      val ink = if (bo) min(29f, ceil(ascent + descent)) else min(ceil(ascent + descent), ceil(size * 1.16f))
      val step = if (bo) 30f else ceil(size * 1.25f)
      val inset = if (twoBands) 4f else 2f
      val region = max(16f, height - inset - 2)
      val cap = min(3, max(1, floor(height / max(16f, step)).toInt()))
      val lines = target.takeLast(cap)
      val count = lines.size
      val lineInk = min(ink, floor(region / max(1, count)))
      val gap = if (count > 1) min(if (bo) 2f else 4f,
        max(if (bo) 1f else 2f, floor((region - count * lineInk) / (count - 1)))) else 0f
      val baselineOffset = if (bo) min(ceil(ascent), max(1f, lineInk - ceil(descent * 0.72f)))
        else min(ceil(size * 0.92f), max(1f, lineInk - max(4f, floor(descent * 0.8f))))
      var y = topHeight + inset
      val maxBaseline = topHeight + height - if (bo) ceil(descent * 0.72f) else max(4f, floor(descent * 0.8f))
      for (line in lines) {
        placed += PlacedLine(line, y, min(maxBaseline, y + baselineOffset), 1)
        y += lineInk + gap
      }
    }
    return LayoutOutput(source + target, placed, 0)
  }
}
