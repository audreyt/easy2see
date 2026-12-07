package com.mentra.bluetoothsdk.utils

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

/** Two coverage planes quantized to the G2's exact four-bit waveguide levels. */
internal object G2TwoToneCaptionRenderer {
  const val canvasWidth = 576
  const val canvasHeight = 288
  const val defaultBoxX = 88
  const val defaultBoxY = 44
  const val defaultBoxWidth = 400
  const val defaultBoxHeight = 200
  const val tileWidth = 200
  const val tileHeight = 100
  const val maxBrightnessLevel = 15
  const val defaultDimLevel = 7
  const val defaultFontSize = 24f
  const val splitHairlineYOffsetFromSeam = 2

  enum class LayoutMode(val wireValue: String) {
    INLINE("inline"), SPLIT_BILINGUAL("split_bilingual")
  }

  class Input(
    val current: String,
    spokenChars: Int,
    val upcoming: String = "",
    val secondary: String = "",
    val layout: LayoutMode = LayoutMode.INLINE,
    width: Int = defaultBoxWidth,
    height: Int = defaultBoxHeight,
    dimLevel: Int = defaultDimLevel,
    fontSize: Float = defaultFontSize,
  ) {
    val spokenChars = spokenChars.coerceIn(0, current.length)
    val width = width.coerceIn(20, defaultBoxWidth)
    val height = height.coerceIn(20, defaultBoxHeight)
    val dimLevel = dimLevel.coerceIn(1, 14)
    val fontSize = fontSize.coerceIn(12f, 40f)
  }

  data class WrappedLine(
    val text: String,
    val isCurrent: Boolean,
    val spokenUTF16: Int,
    val startsUpcomingSection: Boolean = false,
    val startsUpcomingClause: Boolean = false,
  )

  data class PlacedLine(
    val line: WrappedLine,
    val topY: Float,
    val baselineY: Float,
    val band: Int,
  )

  data class RenderOutput(
    val width: Int,
    val height: Int,
    val grayscalePixels: ByteArray,
    val nibbles: ByteArray,
    val allLines: List<WrappedLine>,
    val visibleLines: List<PlacedLine>,
    val windowStart: Int,
  )

  data class LayoutOutput(
    val allLines: List<WrappedLine>,
    val visible: List<PlacedLine>,
    val windowStart: Int,
  )

  /** Metrics and shaped advances can be supplied without constructing Android graphics. */
  interface TextMeasurer {
    val size: Float
    val ascent: Float
    val descent: Float
    fun measure(text: String): Float
  }

  fun containsTibetan(text: String) = text.any { it in '\u0F00'..'\u0FFF' }

  fun secondaryFontSize(primarySize: Float) = (primarySize * 0.92f).roundToInt().toFloat().coerceIn(12f, 22f)

  fun makeCoverageLUT(targetLevel: Int): ByteArray {
    val target = targetLevel.coerceIn(1, 15)
    val minActive = if (targetLevel >= 6) 2 else 1
    return ByteArray(256) { alpha ->
      if (alpha < 36) 0 else min(targetLevel, max(minActive, ((alpha / 255.0).pow(0.72) * target).roundToInt())).toByte()
    }
  }

  fun wrapParagraph(line: WrappedLine, font: TextMeasurer, maxWidth: Float): List<WrappedLine> =
    G2CaptionWrapping.wrap(line, font, maxWidth)

  fun layout(input: Input, primary: TextMeasurer, secondary: TextMeasurer = primary): LayoutOutput =
    when (input.layout) {
      LayoutMode.INLINE -> G2CaptionInlineLayout.layout(input, primary)
      LayoutMode.SPLIT_BILINGUAL -> G2CaptionSplitLayout.layout(input, primary, secondary)
    }

  fun render(input: Input, context: Context? = null, tibetanTypeface: Typeface? = null): RenderOutput {
    val monlam = tibetanTypeface ?: context?.let(G2CaptionFonts::loadMonlam)
    val primaryText = when (input.layout) {
      LayoutMode.INLINE -> input.current + "\n" + input.upcoming
      LayoutMode.SPLIT_BILINGUAL -> input.current
    }
    val primary = G2CaptionFonts.paint(primaryText, input.fontSize, 600, monlam)
    val secondary = when (input.layout) {
      LayoutMode.INLINE -> primary
      LayoutMode.SPLIT_BILINGUAL -> G2CaptionFonts.paint(input.secondary, secondaryFontSize(input.fontSize), 500, monlam)
    }
    val placed = layout(input, G2CaptionFonts.measurer(primary), G2CaptionFonts.measurer(secondary))
    fun pass(spoken: Boolean): IntArray {
      val bitmap = Bitmap.createBitmap(input.width, input.height, Bitmap.Config.ARGB_8888)
      val canvas = Canvas(bitmap)
      for (item in placed.visible) {
        val line = item.line
        val spokenLen = line.spokenUTF16.coerceIn(0, line.text.length)
        val start = if (spoken) 0 else spokenLen
        val end = if (spoken) spokenLen else line.text.length
        if (start == end) continue
        val paint = if (input.layout == LayoutMode.SPLIT_BILINGUAL && item.band == 0) secondary else primary
        val clip = G2CaptionClip.bounds(input, item)
        canvas.save()
        canvas.clipRect(0f, clip.first, input.width.toFloat(), clip.second)
        // Shape each brightness range with the complete line as context (Tibetan conjuncts).
        val x = 4f + paint.measureText(line.text, 0, start)
        canvas.drawTextRun(line.text, start, end, 0, line.text.length, x, item.baselineY, false, paint)
        canvas.restore()
      }
      val pixels = IntArray(input.width * input.height)
      bitmap.getPixels(pixels, 0, input.width, 0, 0, input.width, input.height)
      bitmap.recycle()
      return pixels
    }
    val spoken = pass(true)
    val unsaid = pass(false)
    val brightLUT = makeCoverageLUT(15)
    val dimLUT = makeCoverageLUT(input.dimLevel)
    val nibbles = ByteArray(spoken.size) { i ->
      max(brightLUT[Color.alpha(spoken[i])].toInt(), dimLUT[Color.alpha(unsaid[i])].toInt()).toByte()
    }
    if (input.layout == LayoutMode.SPLIT_BILINGUAL && input.height > 100 &&
      (input.current.isNotEmpty() || input.secondary.isNotEmpty())) {
      val inset = min(4, max(0, (input.width - 4) / 2))
      val level = min(3, max(1, input.dimLevel / 2)).toByte()
      for (x in inset until input.width - inset) {
        val i = (tileHeight - splitHairlineYOffsetFromSeam) * input.width + x
        nibbles[i] = max(nibbles[i].toInt(), level.toInt()).toByte()
      }
    }
    return RenderOutput(input.width, input.height, ByteArray(nibbles.size) { (nibbles[it] * 17).toByte() },
      nibbles, placed.allLines, placed.visible, placed.windowStart)
  }
}
