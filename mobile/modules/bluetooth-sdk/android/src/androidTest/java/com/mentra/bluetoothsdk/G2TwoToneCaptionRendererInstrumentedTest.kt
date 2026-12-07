package com.mentra.bluetoothsdk

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.fonts.SystemFonts
import android.graphics.text.TextRunShaper
import androidx.test.platform.app.InstrumentationRegistry
import com.mentra.bluetoothsdk.utils.G2CaptionFonts
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.Input
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.LayoutMode
import java.io.File
import java.util.Locale
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class G2TwoToneCaptionRendererInstrumentedTest {
  private val context = InstrumentationRegistry.getInstrumentation().targetContext
  private fun outputDirectory(): File {
    val path = InstrumentationRegistry.getArguments().getString("additionalTestOutputDir")
    return (if (path != null) File(path) else File(context.getExternalFilesDir(null), "g2-renderer"))
      .apply { check(isDirectory || mkdirs()) }
  }

  @Test fun bilingualAndTibetanFramesRespectBandsAndExportPreviews() {
    val directory = outputDirectory()
    val metrics = StringBuilder()
    for ((name, input) in G2CaptionPreviewFixtures.frames) {
      val result = G2TwoToneCaptionRenderer.render(input, context)
      assertEquals("$name visible rows", 6, result.visibleLines.size)
      for (y in listOf(99, 100)) {
        assertTrue("$name ink on seam $y", (0 until result.width).all { result.nibbles[y * result.width + it] == 0.toByte() })
      }
      val topMax = result.nibbles.take(99 * 400).maxOrNull()?.toInt()
      val bottomMax = result.nibbles.drop(101 * 400).maxOrNull()?.toInt()
      assertEquals("$name bottom brightness", 15, bottomMax)
      if (input.layout == LayoutMode.SPLIT_BILINGUAL) {
        assertEquals("$name dim source", input.dimLevel, topMax)
        assertTrue((0 until 400).all { result.nibbles[101 * 400 + it] == 0.toByte() })
        assertEquals(3, result.nibbles[98 * 400 + 4].toInt())
      } else {
        assertEquals(15, topMax)
        assertEquals(result.allLines.size - 6, result.windowStart)
      }
      for (i in result.nibbles.indices) {
        assertEquals(result.nibbles[i].toInt() * 17, result.grayscalePixels[i].toInt() and 255)
      }
      assertFalse(result.allLines.any { it.text.contains('\n') })
      metrics.appendLine("$name: all=${result.allLines.size}, visible=${result.visibleLines.size}, window=${result.windowStart}")
      result.visibleLines.forEach { metrics.appendLine("  band=${it.band} top=${it.topY} baseline=${it.baselineY} ${it.line.text}") }
      G2CaptionPreviewFixtures.export(result, File(directory, "$name.png"))
    }
    File(directory, "row-metrics.txt").writeText(metrics.toString())
  }

  @Test fun chinesePaintSelectsTaiwanGlyphsRatherThanJapaneseGlyphs() {
    val rendererPaint = G2CaptionFonts.chinesePaint(24f, 600)
    val tw = Paint(rendererPaint).apply { textLocale = Locale.forLanguageTag("zh-Hant-TW") }
    val ja = Paint(rendererPaint).apply { textLocale = Locale.JAPANESE }
    for (glyph in listOf("骨", "直")) {
      assertArrayEquals(raster(glyph, tw), raster(glyph, rendererPaint))
    }
    assertTrue("Locale must select a different regional CJK form",
      listOf("骨", "直").any { !raster(it, tw).contentEquals(raster(it, ja)) })
  }

  @Test fun measureShippedCjkWeightsAndMonlamStrike() {
    val directory = outputDirectory()
    val findings = StringBuilder()
    val cjk = SystemFonts.getAvailableFonts().filter { it.file?.name?.contains("NotoSansCJK") == true }
    findings.appendLine("Available CJK faces: " + cjk.joinToString { "${it.file?.name} index=${it.ttcIndex} style=${it.style} axes=${it.axes?.contentToString()}" })
    for (weight in listOf(400, 500, 600)) {
      val paint = G2CaptionFonts.chinesePaint(24f, weight)
      val pixels = raster("骨", paint)
      val shaped = TextRunShaper.shapeTextRun("骨", 0, 1, 0, 1, 0f, 0f, false, paint)
      val selected = shaped.getFont(0)
      findings.appendLine("CJK selected weight=$weight file=${selected.file} index=${selected.ttcIndex} style=${selected.style} axes=${selected.axes?.contentToString()}")
      findings.appendLine("CJK 骨 weight=$weight typefaceWeight=${paint.typeface.weight} fakeBold=${paint.isFakeBoldText} lit=${pixels.count { Color.alpha(it) > 0 }} alphaSum=${pixels.sumOf { Color.alpha(it).toLong() }} ascent=${-paint.fontMetrics.ascent} descent=${paint.fontMetrics.descent}")
    }
    val face = G2CaptionFonts.loadMonlam(context)
    assertNotNull("Bundled Monlam must load", face)
    val bitmapPaint = G2CaptionFonts.paint("ཀ", 24f, 600, face)
    assertTrue("Monlam must map Tibetan glyphs", bitmapPaint.hasGlyph("ཀ"))
    for ((label, paint) in listOf(
      "embedded-no-AA" to bitmapPaint,
      "outline-AA" to Paint(bitmapPaint).apply { flags = Paint.ANTI_ALIAS_FLAG },
      "outline-no-AA" to Paint(bitmapPaint).apply { flags = 0 },
    )) {
      val pixels = raster("ཀ", paint)
      findings.appendLine("Monlam $label size=${paint.textSize} lit=${pixels.count { Color.alpha(it) > 0 }} alphaSum=${pixels.sumOf { Color.alpha(it).toLong() }} alphas=${pixels.map { Color.alpha(it) }.toSet().sorted()} ascent=${-paint.fontMetrics.ascent} descent=${paint.fontMetrics.descent}")
    }
    for (spoken in listOf(0, 1)) {
      val frame = G2TwoToneCaptionRenderer.render(Input("ཀ", spoken), context)
      val target = if (spoken == 0) 7 else 15
      assertEquals(target, frame.nibbles.maxOrNull()?.toInt())
      assertTrue(frame.nibbles.count { it > 0 } > 0)
      findings.appendLine("Renderer U+0F40 brightness=$target lit=${frame.nibbles.count { it > 0 }} levels=${frame.nibbles.toSet().sorted()}")
    }
    val fallback = G2TwoToneCaptionRenderer.render(Input("ཀ", 1))
    assertEquals(15, fallback.nibbles.maxOrNull()?.toInt())
    findings.appendLine("System Tibetan fallback lit=${fallback.nibbles.count { it > 0 }}")
    File(directory, "font-findings.txt").writeText(findings.toString())
    println(findings)
  }

  private fun raster(text: String, paint: Paint): IntArray {
    val bitmap = Bitmap.createBitmap(96, 96, Bitmap.Config.ARGB_8888)
    Canvas(bitmap).drawText(text, 8f, 48f, paint)
    val pixels = IntArray(96 * 96)
    bitmap.getPixels(pixels, 0, 96, 0, 0, 96, 96)
    bitmap.recycle()
    return pixels
  }
}
