package com.mentra.bluetoothsdk.translation

import java.io.File
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.runBlocking
import org.assertj.core.api.Assertions.assertThat
import org.junit.Test

class AndroidLocalTranslationTest {

  @Test fun `OpenCC s2twp converts Simplified Chinese to Taiwan Traditional with Taiwan phrases and homographs`() {
    assertThat(OpenCcS2Twp.convert("这个软件可以通过网络播放视频，支持人工智能和操作系统。"))
      .isEqualTo("這個軟體可以通過網路播放影片，支持人工智慧和作業系統。")
    assertThat(OpenCcS2Twp.convert("服务器里的数据库内存不足，默认打印机会提示信息。"))
      .isEqualTo("伺服器裡的資料庫記憶體不足，預設印表機會提示資訊。")
    assertThat(OpenCcS2Twp.convert("头发发财，面条里面，皇后后面"))
      .isEqualTo("頭髮發財，麵條裡面，皇后後面")
    // Mixed English + punctuation stays untouched.
    assertThat(OpenCcS2Twp.convert("Easy2See 100% 本地 AI 软件"))
      .isEqualTo("Easy2See 100% 本地 AI 軟體")
  }

  @Test fun `LocalTranslationDirection matches EN and zh-TW targets only`() {
    assertThat(LocalTranslationDirection.forTarget("zh-TW")).isEqualTo(LocalTranslationDirection.EN_TO_ZH_TW)
    assertThat(LocalTranslationDirection.forTarget("zh-Hant")).isEqualTo(LocalTranslationDirection.EN_TO_ZH_TW)
    assertThat(LocalTranslationDirection.forTarget("zh-Hant-TW")).isEqualTo(LocalTranslationDirection.EN_TO_ZH_TW)
    assertThat(LocalTranslationDirection.forTarget("zh-HK")).isEqualTo(LocalTranslationDirection.EN_TO_ZH_TW)
    assertThat(LocalTranslationDirection.forTarget("en")).isEqualTo(LocalTranslationDirection.ZH_TO_EN)
    assertThat(LocalTranslationDirection.forTarget("en-US")).isEqualTo(LocalTranslationDirection.ZH_TO_EN)

    assertThat(LocalTranslationDirection.forTarget("zh-CN")).isNull()
    assertThat(LocalTranslationDirection.forTarget("zh")).isNull()
    assertThat(LocalTranslationDirection.forTarget("bo")).isNull()
    assertThat(LocalTranslationDirection.forTarget("bo-IN")).isNull()
    assertThat(LocalTranslationDirection.forTarget("ja")).isNull()
    assertThat(LocalTranslationDirection.forTarget("fr")).isNull()
    assertThat(LocalTranslationDirection.forTarget("")).isNull()
  }

  @Test fun `GeminiNanoTranslator strips quotes and enforces Taiwan Traditional Chinese safety net`() {
    assertThat(GeminiNanoTranslator.cleanModelOutput("  \"这个软件很好用\"  ", LocalTranslationDirection.EN_TO_ZH_TW))
      .isEqualTo("這個軟體很好用")
    assertThat(GeminiNanoTranslator.cleanModelOutput("「你好」", LocalTranslationDirection.EN_TO_ZH_TW))
      .isEqualTo("你好")
    assertThat(GeminiNanoTranslator.cleanModelOutput("\"Hello world\"", LocalTranslationDirection.ZH_TO_EN))
      .isEqualTo("Hello world")
    assertThat(GeminiNanoTranslator.cleanModelOutput("   ", LocalTranslationDirection.ZH_TO_EN))
      .isNull()
  }

  @Test fun `HybridLocalTranslator prefers Tier 1 Nano, falls back immediately on error, and recovers after cooldown`() = runBlocking {
    var clock = 1000L
    val primary = FakeTranslator("nano", debounceMs = 800L)
    val fallback = FakeTranslator("mlkit", debounceMs = 350L)
    val hybrid = HybridLocalTranslator(primary, fallback, nowMs = { clock }, primaryCooldownMs = 15_000L)

    assertThat(hybrid.prepare(LocalTranslationDirection.EN_TO_ZH_TW)).isTrue()
    assertThat(hybrid.preferredPartialDebounceMs).isEqualTo(800L)

    // Tier 1 succeeds -> Tier 2 not called.
    primary.nextResult = "你好世界"
    assertThat(hybrid.translate("Hello world", LocalTranslationDirection.EN_TO_ZH_TW)).isEqualTo("你好世界")
    assertThat(primary.calls).isEqualTo(1)
    assertThat(fallback.calls).isEqualTo(0)

    // Tier 1 returns null (busy/quota) -> immediate Tier 2 fallback + cooldown.
    primary.nextResult = null
    fallback.nextResult = "早安"
    assertThat(hybrid.translate("Good morning", LocalTranslationDirection.EN_TO_ZH_TW)).isEqualTo("早安")
    assertThat(primary.calls).isEqualTo(2)
    assertThat(fallback.calls).isEqualTo(1)
    assertThat(hybrid.preferredPartialDebounceMs).isEqualTo(350L)

    // Within cooldown -> goes straight to Tier 2 without calling Tier 1.
    clock += 5_000L
    fallback.nextResult = "晚安"
    assertThat(hybrid.translate("Good night", LocalTranslationDirection.EN_TO_ZH_TW)).isEqualTo("晚安")
    assertThat(primary.calls).isEqualTo(2)
    assertThat(fallback.calls).isEqualTo(2)

    // After cooldown -> retries Tier 1 and succeeds.
    clock += 15_000L
    primary.nextResult = "謝謝"
    assertThat(hybrid.translate("Thank you", LocalTranslationDirection.EN_TO_ZH_TW)).isEqualTo("謝謝")
    assertThat(primary.calls).isEqualTo(3)
    hybrid.close()
  }

  @Test fun `AndroidLocalTranslationPipeline streams EN to zh-TW and zh-TW to EN with android-local provider`() {
    val speech = FakeSpeechInput()
    val translator = FakeTranslator("hybrid", debounceMs = 10L).apply {
      transform = { text, dir ->
        if (dir == LocalTranslationDirection.EN_TO_ZH_TW) "你好：$text" else "Hello: $text"
      }
    }
    val events = CopyOnWriteArrayList<Map<String, Any>>()
    val finalLatch = CountDownLatch(1)
    val pipeline = AndroidLocalTranslationPipeline(speech, translator)
    pipeline.onEvent = {
      events.add(it)
      if (it["isFinal"] == true) finalLatch.countDown()
    }

    assertThat(pipeline.start("zh-TW", secondaryFallback = false)).isTrue()
    speech.emitPartial("good")
    speech.emitFinal("good morning")
    assertThat(finalLatch.await(3, TimeUnit.SECONDS)).isTrue()
    val enFinal = events.last()
    assertThat(enFinal["text"]).isEqualTo("你好：good morning")
    assertThat(enFinal["originalText"]).isEqualTo("good morning")
    assertThat(enFinal["sourceLanguage"]).isEqualTo("en-US")
    assertThat(enFinal["targetLanguage"]).isEqualTo("zh-TW")
    assertThat(enFinal["provider"]).isEqualTo("android-local")
    assertThat(enFinal["isFinal"]).isEqualTo(true)

    // Now test zh -> en: heard Simplified Chinese is also converted to Traditional Chinese.
    val zhFinalLatch = CountDownLatch(1)
    events.clear()
    pipeline.onEvent = {
      events.add(it)
      if (it["isFinal"] == true) zhFinalLatch.countDown()
    }
    assertThat(pipeline.start("en", secondaryFallback = false)).isTrue()
    speech.emitFinal("这个软件很好用")
    assertThat(zhFinalLatch.await(3, TimeUnit.SECONDS)).isTrue()
    val zhFinal = events.last()
    assertThat(zhFinal["text"]).isEqualTo("Hello: 这个软件很好用")
    assertThat(zhFinal["originalText"]).isEqualTo("這個軟體很好用")
    assertThat(zhFinal["sourceLanguage"]).isEqualTo("zh-TW")
    assertThat(zhFinal["targetLanguage"]).isEqualTo("en")
    assertThat(zhFinal["provider"]).isEqualTo("android-local")
    pipeline.close()
  }

  @Test fun `secondary fallback pipeline suppresses unavailable when translator prepare fails`() {
    val speech = FakeSpeechInput()
    val failingTranslator = FakeTranslator("failing").apply { prepareSucceeds = false }
    val unavailable = CopyOnWriteArrayList<String>()
    val pipeline = AndroidLocalTranslationPipeline(speech, failingTranslator)
    pipeline.onUnavailable = unavailable::add

    // Secondary fallback behind Gemini must NEVER emit unavailable.
    assertThat(pipeline.start("zh-TW", secondaryFallback = true)).isTrue()
    Thread.sleep(150)
    assertThat(unavailable).isEmpty()

    // Standalone local mode DOES report unavailable when prepare fails.
    val unavailLatch = CountDownLatch(1)
    pipeline.onUnavailable = {
      unavailable.add(it)
      unavailLatch.countDown()
    }
    assertThat(pipeline.start("zh-TW", secondaryFallback = false)).isTrue()
    assertThat(unavailLatch.await(2, TimeUnit.SECONDS)).isTrue()
    assertThat(unavailable).containsExactly("android-local-translation-unavailable")
    pipeline.close()
  }

  @Test fun `AndroidLocalModelLocator resolves valid Sherpa transducer folders and rejects incomplete ones`() {
    val root = Files.createTempDirectory("stt-models-test").toFile()
    try {
      val locator = AndroidLocalModelLocator(root)
      assertThat(locator.resolveModelDir(LocalTranslationDirection.EN_TO_ZH_TW)).isNull()

      // Incomplete folder (missing joiner) is rejected.
      val broken = File(root, "en-kroko").apply { mkdirs() }
      File(broken, "encoder.onnx").writeBytes(byteArrayOf(1))
      File(broken, "decoder.onnx").writeBytes(byteArrayOf(1))
      File(broken, "tokens.txt").writeText("a 0\n")
      assertThat(locator.resolveModelDir(LocalTranslationDirection.EN_TO_ZH_TW)).isNull()

      // Legacy "en" folder works as fallback when complete.
      val legacy = File(root, "en").apply { mkdirs() }
      listOf("encoder.onnx", "decoder.onnx", "joiner.onnx", "tokens.txt").forEach {
        File(legacy, it).writeBytes(byteArrayOf(1))
      }
      assertThat(locator.resolveModelDir(LocalTranslationDirection.EN_TO_ZH_TW)).isEqualTo(legacy)

      // Complete "en-kroko" wins over legacy "en".
      File(broken, "joiner.onnx").writeBytes(byteArrayOf(1))
      assertThat(locator.resolveModelDir(LocalTranslationDirection.EN_TO_ZH_TW)).isEqualTo(broken)

      // "zh" folder resolves for ZH_TO_EN.
      val zh = File(root, "zh").apply { mkdirs() }
      listOf("encoder.int8.onnx", "decoder.onnx", "joiner.int8.onnx", "tokens.txt").forEach {
        File(zh, it).writeBytes(byteArrayOf(1))
      }
      assertThat(locator.resolveModelDir(LocalTranslationDirection.ZH_TO_EN)).isEqualTo(zh)
    } finally {
      root.deleteRecursively()
    }
  }

  private class FakeTranslator(
    override val name: String,
    debounceMs: Long = 10L,
  ) : LocalTextTranslator {
    override val preferredPartialDebounceMs = debounceMs
    var prepareSucceeds = true
    var nextResult: String? = "translated"
    var transform: ((String, LocalTranslationDirection) -> String?)? = null
    var calls = 0
    override suspend fun prepare(direction: LocalTranslationDirection) = prepareSucceeds
    override suspend fun translate(text: String, direction: LocalTranslationDirection): String? {
      calls++
      return transform?.invoke(text, direction) ?: nextResult
    }
    override fun close() {}
  }

  private class FakeSpeechInput : LocalSpeechInput {
    var available = true
    private var listener: LocalSpeechInput.Listener? = null
    override fun hasModel(direction: LocalTranslationDirection) = available
    override fun start(direction: LocalTranslationDirection, listener: LocalSpeechInput.Listener): Boolean {
      if (!available) return false
      this.listener = listener
      return true
    }
    override fun acceptAudio(pcm: ByteArray) {}
    override fun stop() { listener = null }
    override fun close() { stop() }
    fun emitPartial(text: String) { listener?.onPartial(text) }
    fun emitFinal(text: String) { listener?.onFinal(text) }
  }
}
