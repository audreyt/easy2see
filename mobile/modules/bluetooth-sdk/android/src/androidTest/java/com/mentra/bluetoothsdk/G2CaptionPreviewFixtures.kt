package com.mentra.bluetoothsdk

import android.graphics.Bitmap
import android.graphics.Color
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.Input
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.LayoutMode
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.RenderOutput
import java.io.File
import kotlin.math.roundToInt

internal object G2CaptionPreviewFixtures {
  // Verbatim fixtures from Swift testExportVisualPNGPreviewsWhenRequested.
  private const val bo = "སྐུ་ཁམས་བཟང་། ང་ནི་བསྟན་འཛིན་དབྱངས་ཅན་མཚོ་ཡིན། འདི་ནི་བོད་མིའི་མིང་ཞིག་རེད། ཡིན་ནའང་ང་ནི་ཐའེ་ཝན་ནས་ཡིན། ཐུགས་རྗེ་ཆེ་ཞུ།"
  private const val zh = "大家好，我是測試讀者。這是一個藏文名字，但我來自臺灣，謝謝大家給我這個機會。"
  private val fullBo = listOf(
    "སྐུ་ཁམས་བཟང་། ང་ནི་བསྟན་འཛིན་དབྱངས་ཅན་མཚོ་ཡིན།",
    "འདི་ནི་བོད་མིའི་མིང་ཞིག་རེད། ཡིན་ནའང་ང་ནི་ཐའེ་ཝན་ནས་ཡིན།",
    "སྒྱུ་རྩལ་ཚན་རིག་དངོས་མང་འགྲེམས་སྟོན་ཁང་དང་ཐེབས་རྩ་འཛུགས་ལ་ཐུགས་རྗེ་ཆེ་ཞུ།",
    "སྐད་ཡིག་ཐམས་ཅད་ལ་འདྲ་མཉམ་དང་གསལ་བའི་བར་སྟོང་སྤྲོད་པ་འདི་རང་བཞིན་གྱིས་བྱམས་བརྩེའི་ཇུས་འགོད་ཡིན།",
  ).joinToString("\n")
  val frames = linkedMapOf(
    "g2-preview-split-bilingual-en-zh" to Input(
      "當我們共同設計公民科技時，讓不同語言享有同等清楚的閱讀空間，這件事本身就是一種關懷設計。", 44,
      secondary = "When we design civic technology together, giving every language equal, equally clear space is itself an act of care.",
      layout = LayoutMode.SPLIT_BILINGUAL),
    "g2-preview-tibetan-zh-to-bo" to Input(bo, bo.length, secondary = zh, layout = LayoutMode.SPLIT_BILINGUAL),
    "g2-preview-tibetan-bo-to-zh" to Input(zh, zh.length, secondary = bo, layout = LayoutMode.SPLIT_BILINGUAL),
    "g2-preview-tibetan-6line-full" to Input(fullBo, fullBo.length, fontSize = 22f),
    "g2-preview-zh-tw-both-bands" to Input(zh, zh.length, secondary = zh, layout = LayoutMode.SPLIT_BILINGUAL),
  )

  fun export(output: RenderOutput, file: File) {
    val bitmap = Bitmap.createBitmap(576, 288, Bitmap.Config.ARGB_8888)
    bitmap.eraseColor(Color.BLACK)
    for (y in 0 until output.height) for (x in 0 until output.width) {
      val t = output.nibbles[y * output.width + x].toInt() / 15f
      bitmap.setPixel(x + G2TwoToneCaptionRenderer.defaultBoxX, y + G2TwoToneCaptionRenderer.defaultBoxY,
        Color.rgb((t * 24).roundToInt(), (t * 255).roundToInt(), (t * 116).roundToInt()))
    }
    file.outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
    bitmap.recycle()
  }
}
