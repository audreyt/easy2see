package org.audreyt.easy2see

import android.content.Context
import androidx.startup.Initializer
import java.io.File

/** Provision the bundled recognizer in the same location as STTModelManager, before RN probes it. */
class SottoEnglish : Initializer<Unit> {
  override fun dependencies(): List<Class<out Initializer<*>>> = emptyList()

  override fun create(context: Context) {
    install(context, "en-kroko")
    // csukuangfj/sherpa-onnx-streaming-zipformer-en-2023-06-26,
    // 672fbf1b30579d6585301139bb363f42a0ad4a24, chunk 16, left 128.
    install(context, "en-zipformer-320")
    // Mandarin transducer (csukuangfj/sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30)
    // is bundled only in the offline build, under offline/assets/stt_models/zh.
    // Live builds ship no zh assets, so this is a no-op there and Live behavior is unchanged.
    installIfBundled(context, "zh")
  }

  private fun installIfBundled(context: Context, code: String) {
    val bundled = context.assets.list("stt_models/$code") ?: return
    if (bundled.isEmpty()) return
    install(context, code)
  }

  private fun install(context: Context, code: String) {
    val path = "stt_models/$code"
    val dir = File(context.filesDir, path)
    if (dir.isDirectory) return
    val stage = File(context.filesDir, "$path.staging")
    stage.mkdirs()
    for (file in listOf("encoder.onnx", "decoder.onnx", "joiner.onnx", "tokens.txt")) {
      context.assets.open("$path/$file").use { input ->
        File(stage, file).outputStream().use { output -> input.copyTo(output, 128 * 1024) }
      }
    }
    check(stage.renameTo(dir)) { "Could not install the bundled speech model $code" }
  }
}
