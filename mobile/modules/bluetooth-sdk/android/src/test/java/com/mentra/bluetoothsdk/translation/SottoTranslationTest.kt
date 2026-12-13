package com.mentra.bluetoothsdk.translation

import com.mentra.bluetoothsdk.stt.SpeechFrameClassifier
import java.io.File
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.locks.ReentrantLock
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asCoroutineDispatcher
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

  private fun writeModel(root: File = files.root): File {
    val models = File(root, "models").apply { mkdirs() }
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

  @Test fun `in-flight pre-edit partial never repopulates preview after live glossary save`() {
    for (postEditPartial in listOf("Hello Tenzin", "Hello Tenzin Yangtso")) {
      val expectedPostEdit = if (postEditPartial.endsWith("Yangtso")) "你好 丹增央措" else "你好 丹增老師"
      val dir = files.newFolder()
      writeModel(dir)
      val executor = Executors.newFixedThreadPool(2)
      val dispatcher = executor.asCoroutineDispatcher()
      try {
        val preEditStarted = CountDownLatch(1)
        val releasePreEdit = CountDownLatch(1)
        val postEditPreview = CountDownLatch(1)
        val finalDone = CountDownLatch(1)
        val rig = PipelineRig(dir, FIXTURE_SHA256, dispatcher = dispatcher)
        rig.native.onTranslate = { prompt, callNumber ->
          if (callNumber == 1) {
            preEditStarted.countDown()
            check(releasePreEdit.await(5, TimeUnit.SECONDS)) { "Timed out waiting to release pre-edit translation" }
          }
          // Echo masked placeholder so TaiwanLexicon restores whichever glossary was active for this call.
          if (prompt.contains("[NAME_0]")) "你好 [NAME_0]" else "Sotto output"
        }

        val sessionEvents = Collections.synchronizedList(mutableListOf<Map<String, Any>>())
        val sessionUnavailable = Collections.synchronizedList(mutableListOf<String>())
        val session = AndroidTranslationSession(
          GeminiApiKeyStore(),
          { error("Cloud client opened") },
          { event ->
            sessionEvents.add(event)
            if (event["text"] == expectedPostEdit && event["isFinal"] == false) postEditPreview.countDown()
            if (event["text"] == expectedPostEdit && event["isFinal"] == true) finalDone.countDown()
          },
          sessionUnavailable::add,
          { rig.pipeline },
          sottoOnly = true,
          bundledTargets = setOf("zh-TW"),
        )
        rig.pipeline.use {
          session.setTranslation(true, listOf(mapOf("target" to "zh-TW")), "local")
          // Trigger an in-flight partial using the default glossary (Tenzin => 丹增).
          rig.speech.partial("Hello Tenzin")
          assertThat(preEditStarted.await(5, TimeUnit.SECONDS)).isTrue()

          // Save the updated glossary while the pre-edit translation is still in flight.
          session.updateLexicon(
            TaiwanLexicon.save(dir, "Tenzin => 丹增老師\nTenzin Yangtso => 丹增央措\n"),
          )
          val eventsBeforePostEdit = sessionEvents.size

          // Same or extended partial arrives before the pre-edit job finishes.
          rig.speech.partial(postEditPartial)
          releasePreEdit.countDown()

          assertThat(postEditPreview.await(5, TimeUnit.SECONDS))
            .describedAs("post-edit preview for '$postEditPartial'").isTrue()

          // Every single preview emitted after the edit must be free of the stale pre-edit term.
          val postEditEvents = synchronized(sessionEvents) { sessionEvents.drop(eventsBeforePostEdit) }
          assertThat(postEditEvents).isNotEmpty()
          assertThat(postEditEvents.map { it["text"].toString() })
            .describedAs("all post-edit events for '$postEditPartial'")
            .doesNotContain("你好 丹增")
          assertThat(postEditEvents.last()["text"]).isEqualTo(expectedPostEdit)

          // Pending speech keeps draining cleanly on the same speech session without a restart.
          rig.speech.final(postEditPartial)
          assertThat(finalDone.await(5, TimeUnit.SECONDS))
            .describedAs("final drained for '$postEditPartial'").isTrue()
          val allPostEditEvents = synchronized(sessionEvents) { sessionEvents.drop(eventsBeforePostEdit) }
          assertThat(allPostEditEvents.map { it["text"].toString() })
            .describedAs("entire post-edit stream including final for '$postEditPartial'")
            .doesNotContain("你好 丹增")
          assertThat(allPostEditEvents.last()["text"]).isEqualTo(expectedPostEdit)
          assertThat(allPostEditEvents.last()["isFinal"]).isEqualTo(true)
          assertThat(rig.speech.startCount).isEqualTo(1)
          assertThat(sessionUnavailable).isEmpty()
          session.setTranslation(false, emptyList(), null)
        }
      } finally {
        dispatcher.close()
        executor.shutdownNow()
      }
    }
  }

  @Test fun `live glossary save serializes pre-edit worker preview handoff before completing`() {
    for (postEditPartial in listOf("Hello Tenzin", "Hello Tenzin Yangtso")) {
      val expectedPostEdit = if (postEditPartial.endsWith("Yangtso")) "你好 丹增央措" else "你好 丹增老師"
      val dir = files.newFolder()
      writeModel(dir)
      val executor = Executors.newFixedThreadPool(2)
      val dispatcher = executor.asCoroutineDispatcher()
      try {
        val workerDeliveryEntered = CountDownLatch(1)
        val releaseWorkerDelivery = CountDownLatch(1)
        val saveStarted = CountDownLatch(1)
        val saveCompleted = CountDownLatch(1)
        val postEditPreview = CountDownLatch(1)
        val finalDone = CountDownLatch(1)
        val preSaveDeliveryCount = AtomicInteger(-1)
        val eventsAtSaveReturn = AtomicInteger(-1)
        val pausedOnce = AtomicBoolean(false)

        val rig = PipelineRig(dir, FIXTURE_SHA256, dispatcher = dispatcher)
        rig.native.onTranslate = { prompt, _ ->
          if (prompt.contains("[NAME_0]")) "你好 [NAME_0]" else "Sotto output"
        }

        val sessionEvents = Collections.synchronizedList(mutableListOf<Map<String, Any>>())
        val sessionUnavailable = Collections.synchronizedList(mutableListOf<String>())
        val session = AndroidTranslationSession(
          GeminiApiKeyStore(),
          { error("Cloud client opened") },
          { event ->
            if (event["text"] == "你好 丹增" && event["isFinal"] == false && pausedOnce.compareAndSet(false, true)) {
              workerDeliveryEntered.countDown()
              check(releaseWorkerDelivery.await(5, TimeUnit.SECONDS)) {
                "Timed out waiting to release pre-edit worker delivery"
              }
              synchronized(sessionEvents) {
                sessionEvents.add(event)
                preSaveDeliveryCount.set(sessionEvents.size)
              }
            } else {
              sessionEvents.add(event)
            }
            if (event["text"] == expectedPostEdit && event["isFinal"] == false) postEditPreview.countDown()
            if (event["text"] == expectedPostEdit && event["isFinal"] == true) finalDone.countDown()
          },
          sessionUnavailable::add,
          { rig.pipeline },
          sottoOnly = true,
          bundledTargets = setOf("zh-TW"),
        )
        rig.pipeline.use {
          session.setTranslation(true, listOf(mapOf("target" to "zh-TW")), "local")
          rig.speech.partial("Hello Tenzin")
          assertThat(workerDeliveryEntered.await(5, TimeUnit.SECONDS)).isTrue()

          val updated = TaiwanLexicon.save(dir, "Tenzin => 丹增老師\nTenzin Yangtso => 丹增央措\n")
          val saveThread = Thread {
            saveStarted.countDown()
            session.updateLexicon(updated)
            eventsAtSaveReturn.set(synchronized(sessionEvents) { sessionEvents.size })
            saveCompleted.countDown()
          }
          saveThread.start()
          assertThat(saveStarted.await(5, TimeUnit.SECONDS)).isTrue()

          val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
          while (saveThread.state != Thread.State.BLOCKED && saveCompleted.count > 0L && System.nanoTime() < deadline) {
            Thread.yield()
          }
          assertThat(saveCompleted.count)
            .describedAs("updateLexicon must wait for in-flight worker preview delivery ($postEditPartial)")
            .isEqualTo(1L)
          assertThat(saveThread.state).isEqualTo(Thread.State.BLOCKED)

          releaseWorkerDelivery.countDown()
          assertThat(saveCompleted.await(5, TimeUnit.SECONDS)).isTrue()
          saveThread.join(5_000)
          assertThat(saveThread.isAlive).isFalse()

          assertThat(preSaveDeliveryCount.get()).isGreaterThan(0)
          assertThat(eventsAtSaveReturn.get()).isGreaterThanOrEqualTo(preSaveDeliveryCount.get())

          rig.speech.partial(postEditPartial)
          assertThat(postEditPreview.await(5, TimeUnit.SECONDS))
            .describedAs("post-edit preview for '$postEditPartial'").isTrue()
          rig.speech.final(postEditPartial)
          assertThat(finalDone.await(5, TimeUnit.SECONDS))
            .describedAs("final drained for '$postEditPartial'").isTrue()

          val postSaveEvents = synchronized(sessionEvents) { sessionEvents.drop(preSaveDeliveryCount.get()) }
          assertThat(postSaveEvents).isNotEmpty()
          assertThat(postSaveEvents.map { it["text"].toString() })
            .describedAs("all post-save events including final for '$postEditPartial'")
            .doesNotContain("你好 丹增")
          assertThat(postSaveEvents.any { it["text"] == expectedPostEdit && it["isFinal"] == false }).isTrue()
          assertThat(postSaveEvents.last()["text"]).isEqualTo(expectedPostEdit)
          assertThat(postSaveEvents.last()["isFinal"]).isEqualTo(true)
          assertThat(rig.speech.startCount).isEqualTo(1)
          assertThat(sessionUnavailable).isEmpty()
          session.setTranslation(false, emptyList(), null)
        }
      } finally {
        dispatcher.close()
        executor.shutdownNow()
      }
    }
  }

  @Test fun `live glossary save serializes cached recognizer preview handoff before completing`() {
    val dir = files.newFolder()
    writeModel(dir)
    val executor = Executors.newFixedThreadPool(2)
    val dispatcher = executor.asCoroutineDispatcher()
    try {
      val seedPreviewDone = CountDownLatch(1)
      val pauseCachedPreview = AtomicBoolean(false)
      val previewDeliveryEntered = CountDownLatch(1)
      val releasePreviewDelivery = CountDownLatch(1)
      val saveStarted = CountDownLatch(1)
      val saveCompleted = CountDownLatch(1)
      val postEditPreview = CountDownLatch(1)
      val finalDone = CountDownLatch(1)
      val preSaveDeliveryCount = AtomicInteger(-1)
      val eventsAtSaveReturn = AtomicInteger(-1)

      val rig = PipelineRig(dir, FIXTURE_SHA256, dispatcher = dispatcher)
      rig.native.onTranslate = { prompt, callNumber ->
        if (callNumber == 2) {
          check(saveCompleted.await(5, TimeUnit.SECONDS)) { "Timed out waiting for glossary save" }
        }
        if (prompt.contains("[NAME_0]")) "你好 [NAME_0]" else "Sotto output"
      }

      val sessionEvents = Collections.synchronizedList(mutableListOf<Map<String, Any>>())
      val sessionUnavailable = Collections.synchronizedList(mutableListOf<String>())
      val session = AndroidTranslationSession(
        GeminiApiKeyStore(),
        { error("Cloud client opened") },
        { event ->
          if (pauseCachedPreview.get() &&
            event["originalText"] == "Hello Tenzin Yangtso" &&
            event["text"] == "你好 丹增" &&
            event["isFinal"] == false &&
            pauseCachedPreview.compareAndSet(true, false)
          ) {
            previewDeliveryEntered.countDown()
            check(releasePreviewDelivery.await(5, TimeUnit.SECONDS)) {
              "Timed out waiting to release cached recognizer preview delivery"
            }
            synchronized(sessionEvents) {
              sessionEvents.add(event)
              preSaveDeliveryCount.set(sessionEvents.size)
            }
          } else {
            sessionEvents.add(event)
          }
          if (event["originalText"] == "Hello Tenzin" && event["text"] == "你好 丹增" && event["isFinal"] == false) {
            seedPreviewDone.countDown()
          }
          if (event["text"] == "你好 丹增央措" && event["isFinal"] == false) postEditPreview.countDown()
          if (event["text"] == "你好 丹增央措" && event["isFinal"] == true) finalDone.countDown()
        },
        sessionUnavailable::add,
        { rig.pipeline },
        sottoOnly = true,
        bundledTargets = setOf("zh-TW"),
      )
      rig.pipeline.use {
        session.setTranslation(true, listOf(mapOf("target" to "zh-TW")), "local")
        rig.speech.partial("Hello Tenzin")
        assertThat(seedPreviewDone.await(5, TimeUnit.SECONDS)).isTrue()

        pauseCachedPreview.set(true)
        val speechThread = Thread { rig.speech.partial("Hello Tenzin Yangtso") }
        speechThread.start()
        assertThat(previewDeliveryEntered.await(5, TimeUnit.SECONDS)).isTrue()

        val updated = TaiwanLexicon.save(dir, "Tenzin => 丹增老師\nTenzin Yangtso => 丹增央措\n")
        val saveThread = Thread {
          saveStarted.countDown()
          session.updateLexicon(updated)
          eventsAtSaveReturn.set(synchronized(sessionEvents) { sessionEvents.size })
          saveCompleted.countDown()
        }
        saveThread.start()
        assertThat(saveStarted.await(5, TimeUnit.SECONDS)).isTrue()

        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
        while (saveThread.state != Thread.State.BLOCKED && saveCompleted.count > 0L && System.nanoTime() < deadline) {
          Thread.yield()
        }
        assertThat(saveCompleted.count)
          .describedAs("updateLexicon must wait for in-flight cached recognizer preview delivery")
          .isEqualTo(1L)
        assertThat(saveThread.state).isEqualTo(Thread.State.BLOCKED)

        releasePreviewDelivery.countDown()
        assertThat(saveCompleted.await(5, TimeUnit.SECONDS)).isTrue()
        saveThread.join(5_000)
        speechThread.join(5_000)
        assertThat(saveThread.isAlive).isFalse()
        assertThat(speechThread.isAlive).isFalse()

        assertThat(preSaveDeliveryCount.get()).isGreaterThan(0)
        assertThat(eventsAtSaveReturn.get()).isGreaterThanOrEqualTo(preSaveDeliveryCount.get())

        assertThat(postEditPreview.await(5, TimeUnit.SECONDS)).isTrue()
        rig.speech.final("Hello Tenzin Yangtso")
        assertThat(finalDone.await(5, TimeUnit.SECONDS)).isTrue()

        val postSaveEvents = synchronized(sessionEvents) { sessionEvents.drop(preSaveDeliveryCount.get()) }
        assertThat(postSaveEvents).isNotEmpty()
        assertThat(postSaveEvents.map { it["text"].toString() }).doesNotContain("你好 丹增")
        assertThat(postSaveEvents.any { it["text"] == "你好 丹增央措" && it["isFinal"] == false }).isTrue()
        assertThat(postSaveEvents.last()["text"]).isEqualTo("你好 丹增央措")
        assertThat(postSaveEvents.last()["isFinal"]).isEqualTo(true)
        assertThat(rig.speech.startCount).isEqualTo(1)
        assertThat(sessionUnavailable).isEmpty()
        session.setTranslation(false, emptyList(), null)
      }
    } finally {
      dispatcher.close()
      executor.shutdownNow()
    }
  }

  @Test fun `live glossary save drains already-queued pending speech under the new glossary without another speech callback`() {
    val dir = files.newFolder()
    writeModel(dir)
    val executor = Executors.newFixedThreadPool(2)
    val dispatcher = executor.asCoroutineDispatcher()
    try {
      val preEditStarted = CountDownLatch(1)
      val releasePreEdit = CountDownLatch(1)
      val queuedBPreview = CountDownLatch(1)
      val finalDone = CountDownLatch(1)
      val rig = PipelineRig(dir, FIXTURE_SHA256, dispatcher = dispatcher)
      rig.native.onTranslate = { prompt, callNumber ->
        if (callNumber == 1) {
          preEditStarted.countDown()
          check(releasePreEdit.await(5, TimeUnit.SECONDS)) { "Timed out waiting to release pre-edit translation" }
        }
        if (prompt.contains("[NAME_0]")) "你好 [NAME_0]" else "Sotto output"
      }

      val sessionEvents = Collections.synchronizedList(mutableListOf<Map<String, Any>>())
      val sessionUnavailable = Collections.synchronizedList(mutableListOf<String>())
      val session = AndroidTranslationSession(
        GeminiApiKeyStore(),
        { error("Cloud client opened") },
        { event ->
          sessionEvents.add(event)
          if (event["text"] == "你好 丹增央措" &&
            event["originalText"] == "Hello Tenzin Yangtso" &&
            event["isFinal"] == false
          ) {
            queuedBPreview.countDown()
          }
          if (event["text"] == "你好 丹增央措" && event["isFinal"] == true) finalDone.countDown()
        },
        sessionUnavailable::add,
        { rig.pipeline },
        sottoOnly = true,
        bundledTargets = setOf("zh-TW"),
      )
      rig.pipeline.use {
        session.setTranslation(true, listOf(mapOf("target" to "zh-TW")), "local")
        // Hold A ("Hello Tenzin") in flight, then queue longer source B BEFORE saving the glossary.
        rig.speech.partial("Hello Tenzin")
        assertThat(preEditStarted.await(5, TimeUnit.SECONDS)).isTrue()
        rig.speech.partial("Hello Tenzin Yangtso")

        session.updateLexicon(
          TaiwanLexicon.save(dir, "Tenzin => 丹增老師\nTenzin Yangtso => 丹增央措\n"),
        )
        val eventsAtSaveReturn = synchronized(sessionEvents) { sessionEvents.size }

        // Release A with NO further speech callback: B must drain under the new glossary before any final.
        releasePreEdit.countDown()
        assertThat(queuedBPreview.await(5, TimeUnit.SECONDS))
          .describedAs("queued pending partial B must drain under updated glossary without new speech")
          .isTrue()

        val previewEvents = synchronized(sessionEvents) { sessionEvents.drop(eventsAtSaveReturn) }
        assertThat(previewEvents).isNotEmpty()
        assertThat(previewEvents.map { it["text"].toString() }).doesNotContain("你好 丹增")
        assertThat(previewEvents.last()["text"]).isEqualTo("你好 丹增央措")
        assertThat(previewEvents.last()["originalText"]).isEqualTo("Hello Tenzin Yangtso")
        assertThat(previewEvents.last()["isFinal"]).isEqualTo(false)

        rig.speech.final("Hello Tenzin Yangtso")
        assertThat(finalDone.await(5, TimeUnit.SECONDS)).isTrue()
        val allPostSaveEvents = synchronized(sessionEvents) { sessionEvents.drop(eventsAtSaveReturn) }
        assertThat(allPostSaveEvents.map { it["text"].toString() }).doesNotContain("你好 丹增")
        assertThat(allPostSaveEvents.last()["text"]).isEqualTo("你好 丹增央措")
        assertThat(allPostSaveEvents.last()["isFinal"]).isEqualTo(true)
        assertThat(rig.speech.startCount).isEqualTo(1)
        assertThat(sessionUnavailable).isEmpty()
        session.setTranslation(false, emptyList(), null)
      }
    } finally {
      dispatcher.close()
      executor.shutdownNow()
    }
  }

  @Test fun `saveAndPublish distinguishes pre-save persistence failure from post-save publication failure`() {
    val dir = files.newFolder()
    TaiwanLexicon.save(dir, "Before => 舊詞\n")

    // Pre-save failure (malformed or unwritable dir): previous glossary on disk is untouched,
    // and the exception is NOT TranslationLexiconRefreshException.
    val preSaveErr = runCatching {
      TaiwanLexicon.saveAndPublish(dir, "missing arrow") { error("publish should not run") }
    }.exceptionOrNull()
    assertThat(preSaveErr).isInstanceOf(IllegalArgumentException::class.java)
    assertThat(preSaveErr).isNotInstanceOf(TranslationLexiconRefreshException::class.java)
    assertThat(TaiwanLexicon.read(dir)).isEqualTo("Before => 舊詞\n")

    val notADir = File(dir, "not-a-dir").apply { writeText("x") }
    val ioErr = runCatching {
      TaiwanLexicon.saveAndPublish(notADir, "After => saved\n") { error("publish should not run") }
    }.exceptionOrNull()
    assertThat(ioErr).isNotNull()
    assertThat(ioErr).isNotInstanceOf(TranslationLexiconRefreshException::class.java)

    // Post-save publication failure: new glossary IS persisted on disk, and the exception
    // IS TranslationLexiconRefreshException so the bridge surfaces refresh-failed + saved text.
    val postSaveErr = runCatching {
      TaiwanLexicon.saveAndPublish(dir, "After => saved\n") {
        throw IllegalStateException("secret /data/path 丹增")
      }
    }.exceptionOrNull()
    assertThat(postSaveErr).isInstanceOf(TranslationLexiconRefreshException::class.java)
    assertThat(TaiwanLexicon.read(dir)).isEqualTo("After => saved\n")
  }

  @Test fun `saveAndPublishForBridge returns Unit on success and maps save vs refresh errors to sanitized BluetoothSdkException`() {
    val dir = files.newFolder()
    var published: TaiwanLexicon? = null
    val okResult: Any = TaiwanLexicon.saveAndPublishForBridge(dir, "Before => 舊詞\n") {
      published = it
    }
    assertThat(okResult).isSameAs(Unit)
    assertThat(published?.canonicalText()).isEqualTo("Before => 舊詞\n")
    assertThat(TaiwanLexicon.read(dir)).isEqualTo("Before => 舊詞\n")

    val notADir = File(dir, "not-a-dir").apply { writeText("x") }
    val saveErr = runCatching {
      TaiwanLexicon.saveAndPublishForBridge(notADir, "Secret => 密詞\n") {
        error("publish should not run")
      }
    }.exceptionOrNull() as? com.mentra.bluetoothsdk.BluetoothSdkException
    assertThat(saveErr).isNotNull()
    assertThat(saveErr?.code).isEqualTo(TaiwanLexicon.SAVE_FAILED_ERROR_CODE)
    assertThat(saveErr?.cause).isNull()
    assertThat(saveErr?.message).doesNotContain("not-a-dir").doesNotContain("Secret").doesNotContain("密詞")
    assertThat(TaiwanLexicon.read(dir)).isEqualTo("Before => 舊詞\n")

    val refreshErr = runCatching {
      TaiwanLexicon.saveAndPublishForBridge(dir, "After => saved\n") {
        throw IllegalStateException("secret /data/path 丹增")
      }
    }.exceptionOrNull() as? com.mentra.bluetoothsdk.BluetoothSdkException
    assertThat(refreshErr).isNotNull()
    assertThat(refreshErr?.code).isEqualTo(TaiwanLexicon.REFRESH_FAILED_ERROR_CODE)
    assertThat(refreshErr?.cause).isNull()
    assertThat(refreshErr?.message).doesNotContain("/data/path").doesNotContain("secret").doesNotContain("丹增")
    assertThat(TaiwanLexicon.read(dir)).isEqualTo("After => saved\n")

    val cancelErr = runCatching {
      TaiwanLexicon.saveAndPublishForBridge(dir, "Cancel => 取消\n") {
        throw kotlinx.coroutines.CancellationException("cancelled")
      }
    }.exceptionOrNull()
    assertThat(cancelErr).isInstanceOf(kotlinx.coroutines.CancellationException::class.java)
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

  @Test fun `delayed main queue with B queued ahead of worker A never delivers stale A after glossary save`() {
    val dir = files.newFolder()
    writeModel(dir)
    val executor = Executors.newFixedThreadPool(2)
    val dispatcher = executor.asCoroutineDispatcher()
    FakeMainThreadQueue().use { mainQueue ->
      try {
        val workerAStarted = CountDownLatch(1)
        val releaseWorkerA = CountDownLatch(1)
        val workerBStarted = CountDownLatch(1)
        val releaseWorkerB = CountDownLatch(1)
        val initialAPreview = CountDownLatch(1)
        val postEditPreview = CountDownLatch(1)
        val finalDone = CountDownLatch(1)
        val offMainDispatches = AtomicInteger(0)

        val rig = PipelineRig(
          dir,
          FIXTURE_SHA256,
          dispatcher = dispatcher,
          deliverOnMain = mainQueue::deliverOrPost,
        )
        rig.native.onTranslate = { prompt, callNumber ->
          when (callNumber) {
            1 -> {
              workerAStarted.countDown()
              check(releaseWorkerA.await(5, TimeUnit.SECONDS)) { "Timed out releasing worker A" }
            }
            2 -> {
              workerBStarted.countDown()
              check(releaseWorkerB.await(5, TimeUnit.SECONDS)) { "Timed out releasing worker B" }
            }
          }
          if (prompt.contains("[NAME_0]")) "你好 [NAME_0]" else "Sotto output"
        }

        val sdkEvents = Collections.synchronizedList(mutableListOf<Map<String, Any>>())
        val sessionUnavailable = Collections.synchronizedList(mutableListOf<String>())
        val session = AndroidTranslationSession(
          GeminiApiKeyStore(),
          { error("Cloud client opened") },
          { event ->
            // Mirror MentraBluetoothSdk.dispatchToListeners (deliverCallbacksOnMainThread = true):
            // inline on main, posted to mainHandler when called off-main.
            val deliver = {
              sdkEvents.add(event)
              if (event["originalText"] == "Hello Tenzin" && event["text"] == "" && event["isFinal"] == false) {
                initialAPreview.countDown()
              }
              if (event["text"] == "你好 丹增央措" && event["isFinal"] == false) postEditPreview.countDown()
              if (event["text"] == "你好 丹增央措" && event["isFinal"] == true) finalDone.countDown()
            }
            if (!mainQueue.isOnMainThread()) {
              offMainDispatches.incrementAndGet()
              mainQueue.post(deliver)
            } else {
              deliver()
            }
          },
          sessionUnavailable::add,
          { rig.pipeline },
          sottoOnly = true,
          bundledTargets = setOf("zh-TW"),
        )
        rig.pipeline.use {
          session.setTranslation(true, listOf(mapOf("target" to "zh-TW")), "local")
          // Sherpa delivers partials on the main thread; start worker A on "Hello Tenzin".
          mainQueue.post { rig.speech.partial("Hello Tenzin") }
          assertThat(initialAPreview.await(5, TimeUnit.SECONDS)).isTrue()
          assertThat(workerAStarted.await(5, TimeUnit.SECONDS)).isTrue()

          // Hold the main queue so Sherpa's extended revision B waits ahead of worker A's post.
          mainQueue.pause()
          mainQueue.post { rig.speech.partial("Hello Tenzin Yangtso") }
          releaseWorkerA.countDown()
          mainQueue.awaitQueuedCount(2)

          // Save completes on its own IO thread without blocking on the paused main queue.
          val saveCompleted = CountDownLatch(1)
          val updated = TaiwanLexicon.save(dir, "Tenzin => 丹增老師\nTenzin Yangtso => 丹增央措\n")
          val saveThread = Thread {
            session.updateLexicon(updated)
            saveCompleted.countDown()
          }
          saveThread.start()
          assertThat(saveCompleted.await(5, TimeUnit.SECONDS))
            .describedAs("updateLexicon must not block on the main thread")
            .isTrue()
          saveThread.join(5_000)
          assertThat(saveThread.isAlive).isFalse()

          val eventsAtSaveReturn = synchronized(sdkEvents) { sdkEvents.size }
          assertThat(eventsAtSaveReturn).isEqualTo(1)

          // Drain [B, deliverA] BEFORE worker B finishes translating.
          mainQueue.runNext() // B runs on main, emits post-save blank preview, launches worker B.
          assertThat(workerBStarted.await(5, TimeUnit.SECONDS)).isTrue()
          mainQueue.runNext() // Queued pre-edit deliverA runs on main and must be dropped.

          val postSaveBeforeWorkerB = synchronized(sdkEvents) { sdkEvents.drop(eventsAtSaveReturn) }
          assertThat(postSaveBeforeWorkerB).hasSize(1)
          assertThat(postSaveBeforeWorkerB.single()["originalText"]).isEqualTo("Hello Tenzin Yangtso")
          assertThat(postSaveBeforeWorkerB.single()["text"]).isEqualTo("")
          assertThat(postSaveBeforeWorkerB.single()["isFinal"]).isEqualTo(false)

          // Release worker B and resume main queue; verify new-glossary preview and final.
          releaseWorkerB.countDown()
          mainQueue.resume()
          assertThat(postEditPreview.await(5, TimeUnit.SECONDS)).isTrue()

          mainQueue.post { rig.speech.final("Hello Tenzin Yangtso") }
          assertThat(finalDone.await(5, TimeUnit.SECONDS)).isTrue()

          val allPostSaveEvents = synchronized(sdkEvents) { sdkEvents.drop(eventsAtSaveReturn) }
          assertThat(allPostSaveEvents.map { it["text"].toString() }).doesNotContain("你好 丹增")
          assertThat(allPostSaveEvents.map { it["originalText"].toString() }).doesNotContain("Hello Tenzin")
          assertThat(allPostSaveEvents.any { it["text"] == "你好 丹增央措" && it["isFinal"] == false }).isTrue()
          assertThat(allPostSaveEvents.last()["text"]).isEqualTo("你好 丹增央措")
          assertThat(allPostSaveEvents.last()["originalText"]).isEqualTo("Hello Tenzin Yangtso")
          assertThat(allPostSaveEvents.last()["isFinal"]).isEqualTo(true)
          assertThat(offMainDispatches.get()).isEqualTo(0)
          assertThat(rig.speech.startCount).isEqualTo(1)
          assertThat(sessionUnavailable).isEmpty()
          session.setTranslation(false, emptyList(), null)
        }
      } finally {
        dispatcher.close()
        executor.shutdownNow()
      }
    }
  }

  @Test fun `delayed main queue without newer speech drops queued stale A and retranslates under new glossary`() {
    val dir = files.newFolder()
    writeModel(dir)
    val executor = Executors.newFixedThreadPool(2)
    val dispatcher = executor.asCoroutineDispatcher()
    FakeMainThreadQueue().use { mainQueue ->
      try {
        val workerAStarted = CountDownLatch(1)
        val releaseWorkerA = CountDownLatch(1)
        val initialAPreview = CountDownLatch(1)
        val postEditPreview = CountDownLatch(1)
        val finalDone = CountDownLatch(1)
        val offMainDispatches = AtomicInteger(0)

        val rig = PipelineRig(
          dir,
          FIXTURE_SHA256,
          dispatcher = dispatcher,
          deliverOnMain = mainQueue::deliverOrPost,
        )
        rig.native.onTranslate = { prompt, callNumber ->
          if (callNumber == 1) {
            workerAStarted.countDown()
            check(releaseWorkerA.await(5, TimeUnit.SECONDS)) { "Timed out releasing worker A" }
          }
          if (prompt.contains("[NAME_0]")) "你好 [NAME_0]" else "Sotto output"
        }

        val sdkEvents = Collections.synchronizedList(mutableListOf<Map<String, Any>>())
        val sessionUnavailable = Collections.synchronizedList(mutableListOf<String>())
        val session = AndroidTranslationSession(
          GeminiApiKeyStore(),
          { error("Cloud client opened") },
          { event ->
            val deliver = {
              sdkEvents.add(event)
              if (event["originalText"] == "Hello Tenzin" && event["text"] == "" && event["isFinal"] == false) {
                initialAPreview.countDown()
              }
              if (event["text"] == "你好 丹增老師" && event["isFinal"] == false) postEditPreview.countDown()
              if (event["text"] == "你好 丹增老師" && event["isFinal"] == true) finalDone.countDown()
            }
            if (!mainQueue.isOnMainThread()) {
              offMainDispatches.incrementAndGet()
              mainQueue.post(deliver)
            } else {
              deliver()
            }
          },
          sessionUnavailable::add,
          { rig.pipeline },
          sottoOnly = true,
          bundledTargets = setOf("zh-TW"),
        )
        rig.pipeline.use {
          session.setTranslation(true, listOf(mapOf("target" to "zh-TW")), "local")
          mainQueue.post { rig.speech.partial("Hello Tenzin") }
          assertThat(initialAPreview.await(5, TimeUnit.SECONDS)).isTrue()
          assertThat(workerAStarted.await(5, TimeUnit.SECONDS)).isTrue()

          // Pause main queue with NO newer speech; worker A posts its rev-0 result to main.
          mainQueue.pause()
          releaseWorkerA.countDown()
          mainQueue.awaitQueuedCount(1)

          // Glossary save completes while deliverA is still queued on main.
          session.updateLexicon(TaiwanLexicon.save(dir, "Tenzin => 丹增老師\n"))

          // Resume main queue: stale rev-0 deliverA is dropped and A retranslates under rev 1.
          mainQueue.resume()
          assertThat(postEditPreview.await(5, TimeUnit.SECONDS)).isTrue()

          mainQueue.post { rig.speech.final("Hello Tenzin") }
          assertThat(finalDone.await(5, TimeUnit.SECONDS)).isTrue()

          val snapshot = synchronized(sdkEvents) { sdkEvents.toList() }
          assertThat(snapshot.map { it["text"].toString() }).doesNotContain("你好 丹增")
          assertThat(snapshot.any { it["text"] == "你好 丹增老師" && it["isFinal"] == false }).isTrue()
          assertThat(snapshot.last()["text"]).isEqualTo("你好 丹增老師")
          assertThat(snapshot.last()["isFinal"]).isEqualTo(true)
          assertThat(offMainDispatches.get()).isEqualTo(0)
          assertThat(rig.speech.startCount).isEqualTo(1)
          assertThat(sessionUnavailable).isEmpty()
          session.setTranslation(false, emptyList(), null)
        }
      } finally {
        dispatcher.close()
        executor.shutdownNow()
      }
    }
  }

  @Test fun `pre-save worker preview that completes on main before glossary save remains allowed`() {
    val dir = files.newFolder()
    writeModel(dir)
    val executor = Executors.newFixedThreadPool(2)
    val dispatcher = executor.asCoroutineDispatcher()
    FakeMainThreadQueue().use { mainQueue ->
      try {
        val preSaveWorkerPreview = CountDownLatch(1)
        val postEditPreview = CountDownLatch(1)
        val finalDone = CountDownLatch(1)
        val offMainDispatches = AtomicInteger(0)

        val rig = PipelineRig(
          dir,
          FIXTURE_SHA256,
          dispatcher = dispatcher,
          deliverOnMain = mainQueue::deliverOrPost,
        )
        rig.native.onTranslate = { prompt, _ ->
          if (prompt.contains("[NAME_0]")) "你好 [NAME_0]" else "Sotto output"
        }

        val sdkEvents = Collections.synchronizedList(mutableListOf<Map<String, Any>>())
        val session = AndroidTranslationSession(
          GeminiApiKeyStore(),
          { error("Cloud client opened") },
          { event ->
            val deliver = {
              sdkEvents.add(event)
              if (event["text"] == "你好 丹增" && event["isFinal"] == false) preSaveWorkerPreview.countDown()
              if (event["text"] == "你好 丹增老師" && event["isFinal"] == false) postEditPreview.countDown()
              if (event["text"] == "你好 丹增老師" && event["isFinal"] == true) finalDone.countDown()
            }
            if (!mainQueue.isOnMainThread()) {
              offMainDispatches.incrementAndGet()
              mainQueue.post(deliver)
            } else {
              deliver()
            }
          },
          {},
          { rig.pipeline },
          sottoOnly = true,
          bundledTargets = setOf("zh-TW"),
        )
        rig.pipeline.use {
          session.setTranslation(true, listOf(mapOf("target" to "zh-TW")), "local")
          mainQueue.post { rig.speech.partial("Hello Tenzin") }
          assertThat(preSaveWorkerPreview.await(5, TimeUnit.SECONDS)).isTrue()

          val eventsAtSave = synchronized(sdkEvents) { sdkEvents.size }
          session.updateLexicon(TaiwanLexicon.save(dir, "Tenzin => 丹增老師\n"))

          mainQueue.post { rig.speech.partial("Hello Tenzin") }
          assertThat(postEditPreview.await(5, TimeUnit.SECONDS)).isTrue()
          mainQueue.post { rig.speech.final("Hello Tenzin") }
          assertThat(finalDone.await(5, TimeUnit.SECONDS)).isTrue()

          val preSaveEvents = synchronized(sdkEvents) { sdkEvents.take(eventsAtSave) }
          val postSaveEvents = synchronized(sdkEvents) { sdkEvents.drop(eventsAtSave) }
          assertThat(preSaveEvents.map { it["text"].toString() }).contains("你好 丹增")
          assertThat(postSaveEvents.map { it["text"].toString() }).doesNotContain("你好 丹增")
          assertThat(postSaveEvents.last()["text"]).isEqualTo("你好 丹增老師")
          assertThat(postSaveEvents.last()["isFinal"]).isEqualTo(true)
          assertThat(offMainDispatches.get()).isEqualTo(0)
          assertThat(rig.speech.startCount).isEqualTo(1)
          session.setTranslation(false, emptyList(), null)
        }
      } finally {
        dispatcher.close()
        executor.shutdownNow()
      }
    }
  }

  @Test fun `delayed main queue with two completed previews queued before glossary save retains newer B without more speech`() {
    runQueuedTwoPreviewsSaveScenario(
      saves = listOf("Tenzin => 丹增老師\nTenzin Yangtso => 丹增老師全名\n"),
      expectedPostEditText = "丹增老師全名",
      forbiddenTexts = listOf("丹增", "丹增央措", "丹增老師"),
    )
  }

  @Test fun `rapid consecutive glossary saves across two queued previews deliver newest B under latest revision`() {
    runQueuedTwoPreviewsSaveScenario(
      saves = listOf(
        "Tenzin => 丹增一\nTenzin Yangtso => 丹增第一版\n",
        "Tenzin => 丹增二\nTenzin Yangtso => 丹增最終版\n",
      ),
      expectedPostEditText = "丹增最終版",
      forbiddenTexts = listOf("丹增", "丹增央措", "丹增一", "丹增二", "丹增第一版"),
    )
  }

  private fun runQueuedTwoPreviewsSaveScenario(
    saves: List<String>,
    expectedPostEditText: String,
    forbiddenTexts: List<String>,
  ) {
    val dir = files.newFolder()
    writeModel(dir)
    val executor = Executors.newFixedThreadPool(2)
    val dispatcher = executor.asCoroutineDispatcher()
    FakeMainThreadQueue().use { mainQueue ->
      try {
        val initialAPreview = CountDownLatch(1)
        val initialBPreview = CountDownLatch(1)
        val postEditBPreview = CountDownLatch(1)
        val finalDone = CountDownLatch(1)
        val offMainDispatches = AtomicInteger(0)

        val rig = PipelineRig(
          dir,
          FIXTURE_SHA256,
          dispatcher = dispatcher,
          deliverOnMain = mainQueue::deliverOrPost,
        )
        val sdkEvents = Collections.synchronizedList(mutableListOf<Map<String, Any>>())
        val sessionUnavailable = Collections.synchronizedList(mutableListOf<String>())
        val session = AndroidTranslationSession(
          GeminiApiKeyStore(),
          { error("Cloud client opened") },
          { event ->
            val deliver = {
              sdkEvents.add(event)
              if (event["originalText"] == "Tenzin" && event["text"] == "" && event["isFinal"] == false) {
                initialAPreview.countDown()
              }
              if (event["originalText"] == "Tenzin Yangtso" && event["text"] == "" && event["isFinal"] == false) {
                initialBPreview.countDown()
              }
              if (event["originalText"] == "Tenzin Yangtso" && event["text"] == expectedPostEditText && event["isFinal"] == false) {
                postEditBPreview.countDown()
              }
              if (event["originalText"] == "Tenzin Yangtso" && event["text"] == expectedPostEditText && event["isFinal"] == true) {
                finalDone.countDown()
              }
            }
            if (!mainQueue.isOnMainThread()) {
              offMainDispatches.incrementAndGet()
              mainQueue.post(deliver)
            } else {
              deliver()
            }
          },
          sessionUnavailable::add,
          { rig.pipeline },
          sottoOnly = true,
          bundledTargets = setOf("zh-TW"),
        )
        rig.pipeline.use {
          session.setTranslation(true, listOf(mapOf("target" to "zh-TW")), "local")
          // Hold main queue and stage recognizer A ("Tenzin") then recognizer B ("Tenzin Yangtso").
          mainQueue.pause()
          mainQueue.post { rig.speech.partial("Tenzin") }
          mainQueue.post { rig.speech.partial("Tenzin Yangtso") }

          // Run A only; wait for [recognizer B, deliver A (rev 0)].
          mainQueue.runNext()
          assertThat(initialAPreview.await(5, TimeUnit.SECONDS)).isTrue()
          mainQueue.awaitQueuedCount(2)

          // Run B before glossary save; wait for [deliver A (rev 0), deliver B (rev 0)].
          mainQueue.runNext()
          assertThat(initialBPreview.await(5, TimeUnit.SECONDS)).isTrue()
          mainQueue.awaitQueuedCount(2)
          assertThat(synchronized(sdkEvents) { sdkEvents.size }).isEqualTo(2)

          // Publish glossary edit(s) on IO thread while both rev-0 deliveries await main execution.
          val saveCompleted = CountDownLatch(1)
          val saveThread = Thread {
            for (raw in saves) {
              session.updateLexicon(TaiwanLexicon.save(dir, raw))
            }
            saveCompleted.countDown()
          }
          saveThread.start()
          assertThat(saveCompleted.await(5, TimeUnit.SECONDS))
            .describedAs("updateLexicon must not block on the paused main queue")
            .isTrue()
          saveThread.join(5_000)
          assertThat(saveThread.isAlive).isFalse()

          val eventsAtSaveReturn = synchronized(sdkEvents) { sdkEvents.size }
          assertThat(eventsAtSaveReturn).isEqualTo(2)

          // Drain with NO further speech callback: newest undelivered B must render before any final.
          mainQueue.resume()
          assertThat(postEditBPreview.await(5, TimeUnit.SECONDS))
            .describedAs("newest undelivered preview B must render under updated glossary without new speech")
            .isTrue()

          val postSaveBeforeFinal = synchronized(sdkEvents) { sdkEvents.drop(eventsAtSaveReturn) }
          assertThat(postSaveBeforeFinal).hasSize(1)
          assertThat(postSaveBeforeFinal.single()["originalText"]).isEqualTo("Tenzin Yangtso")
          assertThat(postSaveBeforeFinal.single()["text"]).isEqualTo(expectedPostEditText)
          assertThat(postSaveBeforeFinal.single()["isFinal"]).isEqualTo(false)

          mainQueue.post { rig.speech.final("Tenzin Yangtso") }
          assertThat(finalDone.await(5, TimeUnit.SECONDS)).isTrue()

          val allPostSaveEvents = synchronized(sdkEvents) { sdkEvents.drop(eventsAtSaveReturn) }
          assertThat(allPostSaveEvents.map { it["originalText"].toString() }).containsOnly("Tenzin Yangtso")
          assertThat(allPostSaveEvents.map { it["text"].toString() }).doesNotContainAnyElementsOf(forbiddenTexts)
          assertThat(allPostSaveEvents.any {
            it["originalText"] == "Tenzin Yangtso" && it["text"] == expectedPostEditText && it["isFinal"] == false
          }).isTrue()
          assertThat(allPostSaveEvents.last()["originalText"]).isEqualTo("Tenzin Yangtso")
          assertThat(allPostSaveEvents.last()["text"]).isEqualTo(expectedPostEditText)
          assertThat(allPostSaveEvents.last()["isFinal"]).isEqualTo(true)
          assertThat(offMainDispatches.get()).isEqualTo(0)
          assertThat(rig.speech.startCount).isEqualTo(1)
          assertThat(sessionUnavailable).isEmpty()
          session.setTranslation(false, emptyList(), null)
        }
      } finally {
        dispatcher.close()
        executor.shutdownNow()
      }
    }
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
    dispatcher: CoroutineDispatcher = Dispatchers.Unconfined,
    deliverOnMain: (() -> Unit) -> Unit = { it() },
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
      dispatcher = dispatcher,
      log = logs::add,
      offlineTargets = targets,
      bundledModelPresent = present,
      deliverOnMain = deliverOnMain,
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

  private class FakeMainThreadQueue : AutoCloseable {
    private val lock = ReentrantLock()
    private val changed = lock.newCondition()
    private val pending = ArrayDeque<Runnable>()
    private var paused = false
    private var permits = 0
    private var running = false
    private var closed = false
    @Volatile private var failure: Throwable? = null

    private val mainThread = Thread({
      while (true) {
        val task: Runnable? = run {
          lock.lock()
          try {
            while (!closed && (pending.isEmpty() || (paused && permits == 0))) {
              changed.await()
            }
            if (closed) {
              null
            } else {
              if (paused) permits--
              running = true
              pending.removeFirst()
            }
          } finally {
            lock.unlock()
          }
        }
        if (task == null) break
        try {
          task.run()
        } catch (t: Throwable) {
          failure = t
        } finally {
          lock.lock()
          try {
            running = false
            changed.signalAll()
          } finally {
            lock.unlock()
          }
        }
      }
    }, "FakeMainLooper").apply {
      isDaemon = true
      start()
    }

    fun isOnMainThread(): Boolean = Thread.currentThread() === mainThread

    fun post(block: () -> Unit) {
      lock.lock()
      try {
        check(!closed) { "FakeMainThreadQueue is closed" }
        pending.addLast(Runnable(block))
        changed.signalAll()
      } finally {
        lock.unlock()
      }
    }

    fun deliverOrPost(block: () -> Unit) {
      if (isOnMainThread()) block() else post(block)
    }

    fun pause(timeoutSeconds: Long = 5) {
      val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(timeoutSeconds)
      lock.lock()
      try {
        paused = true
        while (running) {
          val remaining = deadline - System.nanoTime()
          check(remaining > 0L) { "Timed out waiting for FakeMainThreadQueue to pause" }
          changed.awaitNanos(remaining)
        }
      } finally {
        lock.unlock()
      }
    }

    fun awaitQueuedCount(minCount: Int, timeoutSeconds: Long = 5) {
      val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(timeoutSeconds)
      lock.lock()
      try {
        while (pending.size < minCount) {
          val remaining = deadline - System.nanoTime()
          check(remaining > 0L) { "Timed out waiting for $minCount queued tasks (had ${pending.size})" }
          changed.awaitNanos(remaining)
        }
      } finally {
        lock.unlock()
      }
    }

    fun runNext(timeoutSeconds: Long = 5) {
      val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(timeoutSeconds)
      lock.lock()
      try {
        check(paused) { "runNext requires paused FakeMainThreadQueue" }
        while (pending.isEmpty()) {
          val remaining = deadline - System.nanoTime()
          check(remaining > 0L) { "Timed out waiting for a task to run" }
          changed.awaitNanos(remaining)
        }
        permits++
        changed.signalAll()
        while (permits > 0 || running) {
          val remaining = deadline - System.nanoTime()
          check(remaining > 0L) { "Timed out waiting for queued task to finish" }
          changed.awaitNanos(remaining)
        }
        failure?.let { throw AssertionError("Uncaught error on FakeMainThreadQueue", it) }
      } finally {
        lock.unlock()
      }
    }

    fun resume() {
      lock.lock()
      try {
        paused = false
        changed.signalAll()
      } finally {
        lock.unlock()
      }
    }

    override fun close() {
      lock.lock()
      try {
        closed = true
        changed.signalAll()
      } finally {
        lock.unlock()
      }
      mainThread.join(5_000)
      check(!mainThread.isAlive) { "FakeMainThreadQueue thread did not exit" }
      failure?.let { throw AssertionError("Uncaught error on FakeMainThreadQueue", it) }
    }
  }

  private class FakeNative : SottoBindings {
    val openedPaths = mutableListOf<String>()
    val prompts = Collections.synchronizedList(mutableListOf<String>())
    val closedHandles = mutableListOf<Long>()
    var openFailure: LinkageError? = null
    var onFirstTranslate: (() -> Unit)? = null
    var onTranslate: ((prompt: String, callNumber: Int) -> String)? = null

    override fun open(path: String): Long {
      openFailure?.let { throw it }
      openedPaths.add(path)
      return 7L
    }
    override fun translate(handle: Long, prompt: String): String {
      val callNumber = synchronized(prompts) {
        prompts.add(prompt)
        prompts.size
      }
      if (callNumber == 1) onFirstTranslate?.invoke()
      return onTranslate?.invoke(prompt, callNumber) ?: "Sotto output"
    }
    override fun close(handle: Long) {
      closedHandles.add(handle)
    }
  }

  private class FakeSpeech : LocalSpeechInput {
    private var listener: LocalSpeechInput.Listener? = null
    var startCount = 0
      private set
    override fun hasModel(direction: LocalTranslationDirection) = true
    override fun start(direction: LocalTranslationDirection, listener: LocalSpeechInput.Listener): Boolean {
      startCount++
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
