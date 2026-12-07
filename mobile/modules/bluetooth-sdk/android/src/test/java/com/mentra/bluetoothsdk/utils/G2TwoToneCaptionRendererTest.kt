package com.mentra.bluetoothsdk.utils

import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.Input
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.LayoutMode
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.WrappedLine
import org.assertj.core.api.Assertions.assertThat
import org.junit.Test

class G2TwoToneCaptionRendererTest {
  private val font = object : G2TwoToneCaptionRenderer.TextMeasurer {
    override val size = 24f
    override val ascent = 24f
    override val descent = 6f
    override fun measure(text: String) = text.codePointCount(0, text.length) * 12f
  }

  @Test fun clampsInputInUtf16Units() {
    val low = Input("😀甲", -4, width = 1, height = 1, dimLevel = 0, fontSize = 1f)
    val high = Input("😀甲", 99, width = 999, height = 999, dimLevel = 255, fontSize = 99f)
    assertThat(listOf(low.spokenChars, low.width, low.height, low.dimLevel)).containsExactly(0, 20, 20, 1)
    assertThat(listOf(high.spokenChars, high.width, high.height, high.dimLevel)).containsExactly(3, 400, 200, 14)
    assertThat(low.fontSize).isEqualTo(12f)
    assertThat(high.fontSize).isEqualTo(40f)
  }

  @Test fun coverageRejectsHaloAndMonotonicallyReachesTarget() {
    for (level in 1..15) {
      val lut = G2TwoToneCaptionRenderer.makeCoverageLUT(level).map { it.toInt() }
      assertThat(lut.take(36)).containsOnly(0)
      assertThat(lut[255]).isEqualTo(level)
      assertThat(lut.drop(36)).allMatch { it in 1..level }
      assertThat(lut.zipWithNext()).allMatch { it.first <= it.second }
    }
  }

  @Test fun kinsokuPreventsForbiddenStartsAndEnds() {
    for (punctuation in "，。、；：！？）」』》】〕〉…—·.,!?;:)]}།༎་") {
      val lines = G2TwoToneCaptionRenderer.wrapParagraph(WrappedLine("甲乙丙${punctuation}丁戊己庚", true, 0), font, 36f)
      assertThat(lines.map { it.text.first() }).doesNotContain(punctuation)
    }
    for (opening in "（「『《【〔〈([{") {
      val lines = G2TwoToneCaptionRenderer.wrapParagraph(WrappedLine("甲乙${opening}丙丁戊己", true, 0), font, 36f)
      assertThat(lines.map { it.text.last() }).doesNotContain(opening)
    }
  }

  @Test fun spokenOffsetsSurviveWrappedSpacesAndExplicitNewlines() {
    for ((spoken, expected) in listOf(6 to listOf(4, 1, 0), 8 to listOf(4, 2, 0))) {
      val result = G2TwoToneCaptionRenderer.layout(Input("甲乙丙丁 戊己\n庚辛壬癸", spoken, width = 56), font)
      assertThat(result.allLines.map { it.text }).containsExactly("甲乙丙丁", "戊己", "庚辛壬癸")
      assertThat(result.allLines.map { it.spokenUTF16 }).isEqualTo(expected)
    }
  }

  @Test fun fullySpokenRollingTextAnchorsFreshestSixLines() {
    val text = (1..9).joinToString("\n") { "甲乙$it" }
    val result = G2TwoToneCaptionRenderer.layout(Input(text, text.length), font)
    assertThat(result.windowStart).isEqualTo(3)
    assertThat(result.visible.map { it.line.text }).containsExactly("甲乙4", "甲乙5", "甲乙6", "甲乙7", "甲乙8", "甲乙9")
  }

  @Test fun partiallySpokenShortClauseStaysStationary() {
    val text = "甲乙丙丁"
    val result = G2TwoToneCaptionRenderer.layout(Input(text, 2, upcoming = "戊己\n庚辛\n壬癸\n天地\n玄黃\n宇宙"), font)
    assertThat(result.windowStart).isZero()
    assertThat(result.visible.first().line.text).isEqualTo(text)
  }

  @Test fun rowsAndHardClipsStayInsideTheirTileBand() {
    val text = (1..9).joinToString("\n") { "བཀྲ་甲$it" }
    for (mode in LayoutMode.entries) {
      val input = Input(text, text.length, secondary = text, layout = mode)
      val result = G2TwoToneCaptionRenderer.layout(input, font)
      assertThat(result.visible).hasSize(6)
      for (placed in result.visible) {
        assertThat(placed.topY).isGreaterThanOrEqualTo(placed.band * 100f)
        assertThat(placed.baselineY + 5f).isLessThanOrEqualTo((placed.band + 1) * 100f)
        val clip = G2CaptionClip.bounds(input, placed)
        assertThat(clip.first).isGreaterThanOrEqualTo(if (placed.band == 0) 0f else 101f)
        assertThat(clip.second).isLessThanOrEqualTo(if (placed.band == 0) 99f else 200f)
      }
    }
  }
}
