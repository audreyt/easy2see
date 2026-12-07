package com.mentra.bluetoothsdk.utils

import android.content.Context
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import java.util.Locale

/** Per-render paints; no SDK bootstrap or global Context is required. */
internal object G2CaptionFonts {
  const val MONLAM_ASSET = "fonts/MonlamTBslim-bitmap-1bit-16-24-32px.ttf"

  fun loadMonlam(context: Context): Typeface? = try {
    Typeface.createFromAsset(context.assets, MONLAM_ASSET)
  } catch (_: RuntimeException) {
    // Missing/unreadable assets are an expected boundary failure for SDK hosts.
    null
  }

  fun chinesePaint(size: Float, weight: Int): Paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
    color = Color.WHITE
    typeface = Typeface.create(Typeface.DEFAULT, weight, false)
    textSize = size
    textLocale = Locale.forLanguageTag("zh-Hant-TW")
    isSubpixelText = false
    isLinearText = false
    fontFeatureSettings = "'liga' 0, 'clig' 0"
  }

  fun paint(text: String, size: Float, weight: Int, tibetanTypeface: Typeface?): Paint {
    val paint = chinesePaint(size, weight)
    if (G2TwoToneCaptionRenderer.containsTibetan(text)) {
      paint.textLocale = Locale.forLanguageTag("bo")
      paint.fontFeatureSettings = null
      if (tibetanTypeface != null) {
        paint.typeface = tibetanTypeface
        paint.textSize = 16f
        paint.flags = Paint.EMBEDDED_BITMAP_TEXT_FLAG
      } else {
        paint.typeface = Typeface.create("serif", Typeface.NORMAL)
        paint.textSize = size.coerceIn(12f, 22f)
      }
    }
    return paint
  }

  fun measurer(paint: Paint): G2TwoToneCaptionRenderer.TextMeasurer =
    object : G2TwoToneCaptionRenderer.TextMeasurer {
      override val size = paint.textSize
      override val ascent = -paint.fontMetrics.ascent
      override val descent = paint.fontMetrics.descent
      override fun measure(text: String) = paint.measureText(text)
    }
}
