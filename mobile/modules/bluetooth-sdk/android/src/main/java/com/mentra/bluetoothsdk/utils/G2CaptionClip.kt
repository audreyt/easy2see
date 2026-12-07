package com.mentra.bluetoothsdk.utils

import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.Input
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.LayoutMode
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer.PlacedLine
import kotlin.math.floor
import kotlin.math.min

/** Top-down clip edges, including the empty seam rows and divider clearance. */
internal object G2CaptionClip {
  fun bounds(input: Input, item: PlacedLine): Pair<Float, Float> = when {
    input.layout == LayoutMode.SPLIT_BILINGUAL && input.height > 100 ->
      if (item.band == 0) 0f to 97f else 102f to input.height.toFloat()
    input.layout == LayoutMode.SPLIT_BILINGUAL -> {
      val split = floor(input.height / 2f)
      if (item.band == 0) 0f to split else split to input.height.toFloat()
    }
    G2TwoToneCaptionRenderer.containsTibetan(item.line.text) && input.height > 100 ->
      if (item.band == 0) 0f to 99f else 101f to input.height.toFloat()
    else -> item.band * 100f to min(input.height.toFloat(), (item.band + 1) * 100f)
  }
}
