package com.mentra.bluetoothsdk.translation

import com.mentra.bluetoothsdk.stt.SpeechFrameClassifier
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import org.assertj.core.api.Assertions.assertThat
import org.assertj.core.api.Assertions.assertThatThrownBy
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class SottoTranslationTest {
  @get:Rule val files = TemporaryFolder()

  @Test fun `bundled weights install once and an interrupted copy leaves no partial file`() {
    val model = File(files.root, "models/test.gguf")
    val failure = runCatching { model.installBundledModel { throw java.io.IOException("short read") } }
    assertThat(failure.exceptionOrNull()).isInstanceOf(java.io.IOException::class.java)
    assertThat(model.parentFile?.listFiles()).isEmpty()
    model.installBundledModel { "abc".byteInputStream() }
    model.installBundledModel { error("Reopened the asset") }
    assertThat(model.matchesSha256(FIXTURE_SHA256)).isTrue()
  }

  @Test fun `offline gate requires the configured application id`() {
    assertThat(isOfflineSottoAppId("app.easy2see", "app.easy2see")).isTrue()
    assertThat(isOfflineSottoAppId("org.audreyt.easy2see", "app.easy2see")).isFalse()
    assertThat(isOfflineSottoAppId("app.easy2see", "")).isFalse()
    assertThat(isOfflineSottoAppId("org.audreyt.easy2see.sotto", "app.easy2see")).isFalse()
  }

  @Test fun `stream the source before translation and reuse an identical final once`() {
    writeModel()
    val rig = PipelineRig(files.root, FIXTURE_SHA256)
    rig.pipeline.use { pipeline ->
      assertThat(pipeline.start("zh-TW", secondaryFallback = false)).isTrue()
      rig.speech.partial("Good")
      rig.speech.partial("Good morning")
      rig.speech.final("Good morning")
      assertThat(rig.events.first()["text"]).isEqualTo("")
      assertThat(rig.events.first()["originalText"]).isEqualTo("Good")
      assertThat(rig.events[2]["text"]).isEqualTo("Sotto output")
      assertThat(rig.events.map { it["utteranceId"] }.distinct()).hasSize(1)
      assertThat(rig.events.count { it["isFinal"] == true }).isEqualTo(1)
      assertThat(rig.native.prompts).hasSize(2)
      rig.speech.partial("Next")
      assertThat(rig.events.takeLast(2).first()["text"]).isEqualTo("")
      assertThat(rig.native.prompts.last()).contains("CTX:\nGood morning\n\nCUR:\nNext")
    }
  }

  @Test fun `a late translation cannot undo a recognizer correction`() {
    writeModel()
    val rig = PipelineRig(files.root, FIXTURE_SHA256)
    rig.pipeline.use { pipeline ->
      assertThat(pipeline.start("zh-TW", secondaryFallback = false)).isTrue()
      rig.native.onFirstTranslate = { rig.speech.partial("Good morning") }
      rig.speech.partial("Good mourning")
      rig.speech.final("Good morning.")
      assertThat(rig.events.drop(1).map { it["originalText"] })
        .containsExactly("Good morning", "Good morning", "Good morning.", "Good morning.")
      assertThat(rig.events.last()["isFinal"]).isEqualTo(true)
      assertThat(rig.events.map { it["utteranceId"] }.distinct()).hasSize(1)
    }
  }

  @Test fun `a longer name supersedes its streaming prefix without changing the English line`() {
    writeModel()
    val rig = PipelineRig(files.root, FIXTURE_SHA256)
    rig.pipeline.use { pipeline ->
      assertThat(pipeline.start("zh-TW", false)).isTrue()
      rig.speech.partial("tenzin")
      assertThat(rig.events.last()["text"]).isEqualTo("丹增")
      rig.speech.partial("Tenzin Yangtso")
      rig.speech.final("Tenzin Yangtso")
      val caption = rig.events.last()
      assertThat(caption["text"]).isEqualTo("丹增央措")
      assertThat(caption["originalText"]).isEqualTo("Tenzin Yangtso")
      assertThat(caption["isFinal"]).isEqualTo(true)
      assertThat(rig.events.map { it["utteranceId"] }.distinct()).hasSize(1)
      assertThat(rig.native.prompts).isEmpty()
    }
  }

  @Test fun `the glossary preserves both names in a sentence and ignores partial words`() {
    val glossary = TaiwanLexicon.parse(TaiwanLexicon.read(files.root))
    val result = glossary.translate("Tenzin and TENZIN   YANGTSO met Tenzing.") { source ->
      assertThat(source).isEqualTo("[NAME_0] and [NAME_1] met Tenzing.")
      "[NAME_0]和[NAME_1]見到了滕辛。"
    }
    assertThat(result).isEqualTo("丹增和丹增央措見到了滕辛。")
    assertThat(glossary.translate("My name is Tenzin Yangtso") {
      if (it == "My name is") "我叫" else "[NAME_0][NAME_0]"
    }).isEqualTo("我叫丹增央措")
  }

  @Test fun `plain text edits persist and a malformed import never replaces the last good file`() {
    val text = "\uFEFF# Custom\r\nDr. A+B => 甲醫師\r\nTenzin => 丹增老師\r\n"
    TaiwanLexicon.save(files.root, text)
    for (bad in listOf("bad", "Tenzin => ", "=> 名", "A => B => C", "a\u0000 => b", "TENZIN => 乙")) {
      val error = runCatching { TaiwanLexicon.save(files.root, "Tenzin => 甲\n$bad") }.exceptionOrNull()
      assertThat(error).isInstanceOf(IllegalArgumentException::class.java).hasMessageContaining("Line 2:")
    }
    assertThat(TaiwanLexicon.read(files.root)).isEqualTo(text)
    val edited = TaiwanLexicon.parse(TaiwanLexicon.read(files.root))
    assertThat(edited.translate("DR. a+b") { error("literal punctuation") }).isEqualTo("甲醫師")
    assertThat(edited.translate("Tenzin") { error("custom name") }).isEqualTo("丹增老師")
    TaiwanLexicon.save(files.root, "")
    assertThat(TaiwanLexicon.parse(TaiwanLexicon.read(files.root)).translate("Tenzin") { "ordinary" })
      .isEqualTo("ordinary")
  }

  @Test fun `Nano only refines speech at a boundary and keeps a bounded lead in`() {
    var voiced = false
    var released = false
    var samples = 0
    val vad = object : SpeechFrameClassifier {
      override fun accept(frame: FloatArray) = voiced
      override fun release() { released = true }
    }
    val frame = ByteArray(1024)
    NanoFinalPass(vad, { samples = it.size; " Corrected " }, {}).use { pass ->
      repeat(50) { assertThat(pass.accept(frame, false)).isNull() }
      voiced = true
      assertThat(pass.accept(frame, false)).isNull()
      assertThat(samples).isZero()
      voiced = false
      assertThat(pass.accept(frame, false)?.get()).isEqualTo("Corrected")
      assertThat(samples).isEqualTo(18 * 512)
      assertThat(pass.accept(frame, true)).isNull()
      voiced = true
      pass.accept(frame, false)
      pass.reset()
      assertThat(pass.accept(frame, true)?.get()).isEqualTo("Corrected")
      assertThat(samples).isEqualTo(512)
    }
    assertThat(released).isTrue()
  }

  @Test fun `a slow correction does not block the next utterance or close a busy model`() {
    val finish = CountDownLatch(1)
    val released = CountDownLatch(1)
    val vad = object : SpeechFrameClassifier {
      override fun accept(frame: FloatArray) = true
      override fun release() = Unit
    }
    val frame = ByteArray(1024)
    val pass = NanoFinalPass(vad, {
      check(finish.await(3, TimeUnit.SECONDS))
      "First"
    }, { released.countDown() })
    val first = checkNotNull(pass.accept(frame, true))
    assertThat(first.isDone).isFalse()
    assertThat(pass.accept(frame, true)?.getNow("blocked")).isEqualTo("")
    pass.close()
    assertThat(released.count).isEqualTo(1L)
    finish.countDown()
    assertThat(first.get(3, TimeUnit.SECONDS)).isEqualTo("First")
    assertThat(released.await(3, TimeUnit.SECONDS)).isTrue()
  }

  @Test fun `Sotto prompts contain only the last three earlier final lines in order`(): Unit = runBlocking {
    val native = FakeNative()
    val sotto = SottoTranslator(writeModel(), {}, FIXTURE_SHA256) { native }
    val lifetime = launch(start = CoroutineStart.UNDISPATCHED) { sotto.run(Mutex()) }
    try {
      sotto.translate("One", isFinal = true)
      sotto.translate("Not final yet", isFinal = false)
      sotto.translate("Two", isFinal = true)
      sotto.translate("Three", isFinal = true)
      sotto.translate("Four", isFinal = true)
      sotto.translate("Five", isFinal = false)

      // Exact machine-consumed prompt bytes, including the empty CTX and assistant prefix.
      assertThat(native.prompts).containsExactly(
        "<|im_start|>user\nCTX:\n\n\nCUR:\nOne<|im_end|>\n<|im_start|>assistant\n",
        "<|im_start|>user\nCTX:\nOne\n\nCUR:\nNot final yet<|im_end|>\n<|im_start|>assistant\n",
        "<|im_start|>user\nCTX:\nOne\n\nCUR:\nTwo<|im_end|>\n<|im_start|>assistant\n",
        "<|im_start|>user\nCTX:\nOne\nTwo\n\nCUR:\nThree<|im_end|>\n<|im_start|>assistant\n",
        "<|im_start|>user\nCTX:\nOne\nTwo\nThree\n\nCUR:\nFour<|im_end|>\n<|im_start|>assistant\n",
        "<|im_start|>user\nCTX:\nTwo\nThree\nFour\n\nCUR:\nFive<|im_end|>\n<|im_start|>assistant\n",
      )
    } finally {
      lifetime.cancelAndJoin()
    }
  }

  @Test fun `provisioned EN to zh-TW uses Sotto and a new session starts with no history`() {
    val model = writeModel()
    val rig = PipelineRig(files.root, FIXTURE_SHA256)
    rig.pipeline.use { pipeline ->
      assertThat(pipeline.start("zh-TW", secondaryFallback = false)).isTrue()
      rig.speech.final("First session")
      pipeline.shutdown()
      assertThat(rig.native.closedHandles).containsExactly(7L)

      assertThat(pipeline.start("zh-TW", secondaryFallback = false)).isTrue()
      rig.speech.final("Second session")

      assertThat(rig.native.openedPaths).containsExactly(model.absolutePath, model.absolutePath)
      assertThat(rig.native.prompts.last())
        .isEqualTo("<|im_start|>user\nCTX:\n\n\nCUR:\nSecond session<|im_end|>\n<|im_start|>assistant\n")
      assertThat(rig.events.map { it["text"] to it["provider"] })
        .containsExactly("Sotto output" to "android-local", "Sotto output" to "android-local")
      assertThat(rig.logs).contains("AndroidLocalTranslate: selected backend=sotto")
    }
  }

  @Test fun `missing Sotto or reverse direction uses the existing on-device backend`() {
    val rig = PipelineRig(files.root, FIXTURE_SHA256)
    rig.pipeline.use { pipeline ->
      assertThat(pipeline.start("zh-TW", secondaryFallback = false)).isTrue()
      rig.speech.final("No Sotto model")

      writeModel()
      assertThat(pipeline.start("en", secondaryFallback = false)).isTrue()
      rig.speech.final("逆向")

      assertThat(rig.events.map { it["text"] }).containsExactly("Legacy zh-TW", "Legacy en")
      assertThat(rig.native.openedPaths).isEmpty()
    }
  }

  @Test fun `checksum rejection never opens JNI or signals cloud-eligible unavailability`() {
    writeModel()
    val rig = PipelineRig(files.root)
    rig.pipeline.use { pipeline ->
      assertThat(pipeline.start("zh-TW", secondaryFallback = false)).isTrue()
      rig.speech.final("Keep this on the phone")

      assertThat(rig.native.openedPaths).isEmpty()
      assertThat(rig.events).isEmpty()
      assertThat(rig.unavailable).isEmpty()
      assertThat(rig.logs).contains("AndroidLocalTranslate: backend=sotto verify failed (sha256-mismatch)")
    }
  }

  @Test fun `both models provisioned selects only the smaller model and checks its own digest`() {
    val large = writeModel()
    assertThat(SottoTranslator.locateModel(files.root)).isEqualTo(large)
    val small = File(large.parentFile, "Sotto-EN-ZH-TW-0.6B-Q5_K_M.gguf").apply { writeText("abc") }
    val rig = PipelineRig(files.root, FIXTURE_SHA256)
    rig.pipeline.use { pipeline ->
      assertThat(pipeline.start("zh-TW", secondaryFallback = false)).isTrue()
      rig.speech.final("Good morning")
      assertThat(rig.native.openedPaths).containsExactly(small.absolutePath)
      assertThat(rig.logs).contains("AndroidLocalTranslate: verified model=${small.name}")
    }
    val corrupt = PipelineRig(files.root)
    corrupt.pipeline.use { pipeline ->
      assertThat(pipeline.start("zh-TW", secondaryFallback = false)).isTrue()
      corrupt.speech.final("Good morning")
      assertThat(corrupt.native.openedPaths).isEmpty()
      assertThat(corrupt.events).isEmpty()
      assertThat(corrupt.logs).contains("AndroidLocalTranslate: backend=sotto verify failed (sha256-mismatch)")
    }
    assertThat(large.readText()).isEqualTo("abc")
  }

  @Test fun `missing JNI keeps the selected session local without logging the exception message`() {
    writeModel()
    val rig = PipelineRig(files.root, FIXTURE_SHA256)
    rig.native.openFailure = UnsatisfiedLinkError("sensitive detail")
    rig.pipeline.use { pipeline ->
      assertThat(pipeline.start("zh-TW", secondaryFallback = false)).isTrue()
      rig.speech.final("Private subtitle")

      assertThat(rig.events).isEmpty()
      assertThat(rig.unavailable).isEmpty()
      assertThat(rig.logs).contains("AndroidLocalTranslate: backend=sotto open failed (UnsatisfiedLinkError)")
      assertThat(rig.logs.joinToString()).doesNotContain("sensitive detail", "Private subtitle")
    }
  }

  private fun writeModel(): File {
    val models = files.newFolder("models")
    return File(models, "Sotto-EN-ZH-TW-1.7B-Q5_K_M.gguf").apply { writeText("abc") }
  }

  @Test fun `local LMT selects the target and does not apply Taiwan terms or call legacy engines`() {
    writeModel()
    val rig = PipelineRig(files.root, FIXTURE_SHA256, mapOf("es" to "Spanish", "en" to "English"))
    rig.pipeline.use { pipeline ->
      assertThat(pipeline.probe("xx")).isNull()
      assertThat(pipeline.start("es", false)).isTrue()
      rig.speech.final("Tenzin Yangtso")
      assertThat(rig.native.prompts.single()).contains("English: Tenzin Yangtso\nSpanish:")
      assertThat(rig.events.last()["targetLanguage"]).isEqualTo("es")
      pipeline.shutdown()
      assertThat(pipeline.start("en", false)).isTrue()
      rig.speech.final("早安")
      assertThat(rig.native.prompts.last()).contains("Chinese: 早安\nEnglish:")
      assertThat(rig.events.last()["sourceLanguage"]).isEqualTo("zh-TW")
    }
  }

  @Test fun `BCP-47 wire tags keep the verbatim targetLanguage through the session pipeline`() {
    writeModel()
    val targets = mapOf(
      "fr" to "French", "es" to "Spanish", "en" to "English", "bo" to "Tibetan",
      "no" to "Norwegian Bokmål", "tl" to "Tagalog", "zh-CN" to "Chinese",
    )
    val rig = PipelineRig(files.root, FIXTURE_SHA256, targets)
    rig.pipeline.use {
      val sessionEvents = mutableListOf<Map<String, Any>>()
      val sessionUnavailable = mutableListOf<String>()
      val session = AndroidTranslationSession(GeminiApiKeyStore(), { error("Cloud client opened") },
        sessionEvents::add, sessionUnavailable::add, { rig.pipeline },
        sottoOnly = true, bundledTargets = targets.keys)
      // wire tag -> spoken text -> fragment proving the right LMT/Sotto prompt was built.
      val cases = listOf(
        Triple("fr-FR", "Hello", "English: Hello\nFrench:"),
        Triple("es-ES", "Hello", "English: Hello\nSpanish:"),
        Triple("en-US", "早安", "Chinese: 早安\nEnglish:"),
        Triple("bo-IN", "Hello", "English: Hello\nTibetan:"),
        Triple("nb-NO", "Hello", "English: Hello\nNorwegian Bokmål:"),
        Triple("fil-PH", "Hello", "English: Hello\nTagalog:"),
        Triple("zh-Hant-TW", "Hello", "CUR:\nHello"),
        Triple("zh-TW", "Hello", "CUR:\nHello"),
        Triple("zh-CN", "Hello", "English: Hello\nChinese:"),
      )
      for ((wire, spoken, fragment) in cases) {
        val pairs = listOf(mapOf("target" to wire))
        assertThat(session.probe(pairs, "local", false)["available"])
          .describedAs("probe available for $wire").isEqualTo(true)
        val eventsBefore = sessionEvents.size
        val promptsBefore = rig.native.prompts.size
        session.setTranslation(true, pairs, "local")
        rig.speech.partial(spoken)
        rig.speech.final(spoken)
        val newEvents = sessionEvents.drop(eventsBefore)
        assertThat(newEvents).describedAs("events for $wire").isNotEmpty()
        assertThat(newEvents.all { it["targetLanguage"] == wire })
          .describedAs("every event targetLanguage is the verbatim wire tag for $wire").isTrue()
        assertThat(newEvents.any { it["isFinal"] == false })
          .describedAs("preview/partial emitted for $wire").isTrue()
        assertThat(newEvents.any { it["isFinal"] == true })
          .describedAs("final emitted for $wire").isTrue()
        val newPrompts = rig.native.prompts.drop(promptsBefore)
        assertThat(newPrompts.any { it.contains(fragment) })
          .describedAs("prompt for $wire").isTrue()
        val isSotto = wire == "zh-TW" || wire == "zh-Hant-TW"
        assertThat(newPrompts.any { it.contains("Translate the following text") })
          .describedAs("LMT prompt used only for multilingual $wire").isEqualTo(!isSotto)
        assertThat(newPrompts.any { it.contains("CTX:\n") })
          .describedAs("Sotto prompt used only for zh-TW $wire").isEqualTo(isSotto)
      }
      assertThat(sessionUnavailable).isEmpty()
      session.setTranslation(false, emptyList(), null)
    }
  }

  @Test fun `live glossary edits reach the active Sotto session without a restart`() {
    writeModel()
    val rig = PipelineRig(files.root, FIXTURE_SHA256)
    rig.pipeline.use {
      val sessionEvents = mutableListOf<Map<String, Any>>()
      val sessionUnavailable = mutableListOf<String>()
      val session = AndroidTranslationSession(GeminiApiKeyStore(), { error("Cloud client opened") },
        sessionEvents::add, sessionUnavailable::add, { rig.pipeline },
        sottoOnly = true, bundledTargets = setOf("zh-TW"))
      session.setTranslation(true, listOf(mapOf("target" to "zh-TW")), "local")

      // a. The bundled default lexicon substitutes the name on a streaming partial.
      rig.speech.partial("Tenzin")
      assertThat(sessionEvents.last()["text"]).isEqualTo("丹增")
      assertThat(sessionEvents.last()["isFinal"]).isEqualTo(false)

      // b. Same active session, no restart: both an identical partial (not dropped by
      // partial deduplication) and an identical final must use the new term, proving
      // cached partial state was invalidated.
      session.updateLexicon(
        TaiwanLexicon.save(files.root, "Tenzin => 丹增老師\nTenzin Yangtso => 丹增央措\n"))
      rig.speech.partial("Tenzin")
      assertThat(sessionEvents.last()["text"]).isEqualTo("丹增老師")
      assertThat(sessionEvents.last()["isFinal"]).isEqualTo(false)
      rig.speech.final("Tenzin")
      assertThat(sessionEvents.last()["text"]).isEqualTo("丹增老師")
      assertThat(sessionEvents.last()["isFinal"]).isEqualTo(true)

      // c. A streaming partial corrected to the longer name resolves to the longer term.
      rig.speech.partial("Tenzin")
      assertThat(sessionEvents.last()["text"]).isEqualTo("丹增老師")
      rig.speech.final("Tenzin Yangtso")
      assertThat(sessionEvents.last()["text"]).isEqualTo("丹增央措")
      assertThat(sessionEvents.last()["isFinal"]).isEqualTo(true)

      // d. A malformed edit is rejected by save() before it can touch the active session.
      val malformed = runCatching { TaiwanLexicon.save(files.root, "bad line without arrow") }
        .exceptionOrNull()
      assertThat(malformed).isInstanceOf(IllegalArgumentException::class.java)
      rig.speech.final("Tenzin")
      assertThat(sessionEvents.last()["text"]).isEqualTo("丹增老師")

      // e. Clearing the glossary on the same session stops substitution immediately:
      // the model prompt is built again instead of returning the protected term.
      session.updateLexicon(TaiwanLexicon.save(files.root, ""))
      rig.speech.partial("Tenzin")
      assertThat(sessionEvents.last()["text"]).isEqualTo("Sotto output")
      assertThat(sessionEvents.last()["isFinal"]).isEqualTo(false)
      assertThat(rig.native.prompts.last()).contains("CUR:\nTenzin")

      session.setTranslation(false, emptyList(), null)
    }
  }

  @Test fun `canonical glossary bytes over the 64 KiB limit are rejected even when raw input fits`() {
    // Raw "A=>" + 65533 b's is exactly 65536 bytes; canonical "A => ...\n" is 65539.
    val oversized = "A=>" + "b".repeat(65533)
    assertThat(oversized.toByteArray(Charsets.UTF_8).size).isEqualTo(TaiwanLexicon.MAX_BYTES)
    assertThatThrownBy { TaiwanLexicon.parse(oversized) }
      .isInstanceOf(IllegalArgumentException::class.java)

    val exact = TaiwanLexicon.parse("A=>" + "b".repeat(65530))
    assertThat(exact.canonicalText().toByteArray(Charsets.UTF_8).size)
      .isEqualTo(TaiwanLexicon.MAX_BYTES)
    assertThat(exact.canonicalText()).startsWith("A => ")
    assertThat(TaiwanLexicon.parse("").canonicalText()).isEqualTo("")
  }

  @Test fun `missing multilingual pack does not disable Sotto or advertise a network fallback`() {
    val rig = PipelineRig(files.root, FIXTURE_SHA256, mapOf("es" to "Spanish")) { it != SottoTranslator.LMT }
    rig.pipeline.use { pipeline ->
      assertThat(pipeline.probe("es")?.reason).isEqualTo("local-translation-model-missing")
      assertThat(pipeline.probe("zh-TW")?.available).isTrue()
    }
  }

  private class PipelineRig(
    modelRoot: File,
    fixtureSha256: String? = null,
    targets: Map<String, String> = emptyMap(),
    present: (String) -> Boolean = { true },
  ) {
    val native = FakeNative()
    val speech = FakeSpeech()
    val events = mutableListOf<Map<String, Any>>()
    val unavailable = mutableListOf<String>()
    val logs = mutableListOf<String>()
    val pipeline = AndroidLocalTranslationPipeline(
      speech,
      object : LocalTextTranslator {
        override val name = "legacy"
        override suspend fun prepare(direction: LocalTranslationDirection) = true
        override suspend fun translate(text: String, direction: LocalTranslationDirection) = "Legacy ${direction.targetTag}"
        override fun close() {}
      },
      dispatcher = Dispatchers.Unconfined,
      log = logs::add,
      offlineTargets = targets,
      bundledModelPresent = present,
      createMultilingual = { target ->
        SottoTranslator(requireNotNull(SottoTranslator.locateModel(modelRoot)), logs::add, FIXTURE_SHA256,
          multilingualTarget = target, bindings = { native })
      },
      createSotto = {
        SottoTranslator.locateModel(modelRoot)?.let {
          if (fixtureSha256 != null) SottoTranslator(it, logs::add, fixtureSha256) { native }
          else SottoTranslator(it, logs::add) { native }
        }
      },
    ).also {
      it.onEvent = events::add
      it.onUnavailable = unavailable::add
    }
  }

  private class FakeNative : SottoBindings {
    val openedPaths = mutableListOf<String>()
    val prompts = mutableListOf<String>()
    val closedHandles = mutableListOf<Long>()
    var openFailure: LinkageError? = null
    var onFirstTranslate: (() -> Unit)? = null

    override fun open(path: String): Long {
      openFailure?.let { throw it }
      openedPaths.add(path)
      return 7L
    }
    override fun translate(handle: Long, prompt: String): String {
      prompts.add(prompt)
      if (prompts.size == 1) onFirstTranslate?.invoke()
      return "Sotto output"
    }
    override fun close(handle: Long) {
      closedHandles.add(handle)
    }
  }

  private class FakeSpeech : LocalSpeechInput {
    private var listener: LocalSpeechInput.Listener? = null
    override fun hasModel(direction: LocalTranslationDirection) = true
    override fun start(direction: LocalTranslationDirection, listener: LocalSpeechInput.Listener): Boolean {
      this.listener = listener
      return true
    }
    override fun acceptAudio(pcm: ByteArray) {}
    override fun stop() { listener = null }
    override fun close() = stop()
    fun partial(text: String) { checkNotNull(listener).onPartial(text) }
    fun final(text: String) { checkNotNull(listener).onFinal(text) }
  }

  private companion object {
    const val FIXTURE_SHA256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  }
}
