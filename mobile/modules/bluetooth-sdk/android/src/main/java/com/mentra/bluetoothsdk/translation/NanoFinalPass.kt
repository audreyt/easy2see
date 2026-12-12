package com.mentra.bluetoothsdk.translation

import android.content.Context
import androidx.annotation.Keep
import com.mentra.bluetoothsdk.stt.PcmFrameAssembler
import com.mentra.bluetoothsdk.stt.SileroSpeechClassifier
import com.mentra.bluetoothsdk.stt.SpeechActivityEngine
import com.mentra.bluetoothsdk.stt.SpeechFinalPass
import com.mentra.bluetoothsdk.stt.SpeechFrameClassifier
import java.io.File
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors

@Keep
internal object NanoNative {
  init {
    System.loadLibrary("nano_asr")
  }

  external fun open(path: String): Long
  external fun recognize(handle: Long, samples: FloatArray): ByteArray
  external fun close(handle: Long)
}

/** Zipformer streams the words. Cohere sees one bounded utterance, only on a pause. */
internal class NanoFinalPass(
  private val vad: SpeechFrameClassifier,
  private val recognize: (FloatArray) -> String,
  private val release: () -> Unit,
) : SpeechFinalPass {
  private val assembler = PcmFrameAssembler()
  private val frames = ArrayDeque<FloatArray>()
  private var speaking = false
  private val worker = Executors.newSingleThreadExecutor()
  private var running: CompletableFuture<String>? = null

  override fun accept(pcm: ByteArray, endpoint: Boolean): CompletableFuture<String>? {
    var ended = false
    assembler.push(pcm) { frame ->
      val voiced = vad.accept(frame)
      frames.addLast(frame)
      // Silero declares speech after 250 ms. Keep that onset and a small lead-in.
      if (!speaking && !voiced && frames.size > 16) frames.removeFirst()
      if (voiced) speaking = true
      if (speaking && (!voiced || frames.size >= 312)) ended = true
    }
    if (!ended && !endpoint) return null
    if (!speaking) {
      frames.clear()
      return null
    }
    val audio = FloatArray(frames.size * SpeechActivityEngine.FRAME_SAMPLES)
    frames.forEachIndexed { i, frame -> frame.copyInto(audio, i * frame.size) }
    frames.clear()
    speaking = false
    // Never queue a backlog of old audio behind a slow utterance.
    if (running?.isDone == false) return CompletableFuture.completedFuture("")
    return CompletableFuture.supplyAsync({ recognize(audio).trim() }, worker)
      .exceptionally { "" }
      .also { running = it }
  }

  override fun reset() {
    assembler.clear()
    frames.clear()
    speaking = false
    vad.reset()
  }

  override fun close() {
    try {
      vad.release()
    } finally {
      // The JNI handle belongs to the worker until its current call returns.
      worker.execute { release() }
      worker.shutdown()
    }
  }

  companion object {
    // handy-computer/cohere-transcribe-2.0-nano-gguf @ e964315c3683c5c767418452ccce0819f455ac11
    const val NAME = "cohere-transcribe-2.0-nano-Q8_0.gguf"
    private const val SHA256 = "2afb16bce03e75f2c25aefc3dbc0eaba8734a98a6ddb3bba50147d6b6fcbcd89"

    fun open(context: Context, model: File, log: (String) -> Unit): NanoFinalPass {
      check(model.matchesSha256(SHA256)) { "Transcribe 2 Nano checksum mismatch" }
      val vad = SileroSpeechClassifier(context, minSilenceMs = 240)
      val handle = try {
        NanoNative.open(model.absolutePath)
      } catch (error: Throwable) {
        vad.release()
        throw error
      }
      log("AndroidLocalTranslate: verified speech model=$NAME")
      return NanoFinalPass(vad, { audio ->
        val start = System.nanoTime()
        val text = try {
          NanoNative.recognize(handle, audio).decodeToString()
        } catch (failure: IllegalStateException) {
          log("AndroidLocalTranslate: nano correction unavailable")
          return@NanoFinalPass ""
        }
        log("AndroidLocalTranslate: nano final ms=${(System.nanoTime() - start) / 1_000_000}")
        text
      }, { NanoNative.close(handle) })
    }
  }
}
