package com.mentra.bluetoothsdk.translation

import android.media.AudioDeviceInfo
import java.nio.ByteBuffer
import org.json.JSONObject

/** Only the ready MemoMind driver's identity may authorize a media output. */
internal data class GeminiGlasses(val address: String, val name: String) {
  fun matches(type: Int, routeAddress: String, product: String): Boolean {
    if (type != AudioDeviceInfo.TYPE_BLUETOOTH_A2DP) return false
    if (routeAddress.isNotBlank() && routeAddress != "02:00:00:00:00:00") {
      return routeAddress.equals(address, ignoreCase = true)
    }
    // Android may hide the address. Never match a generic headset or just a name prefix.
    return product.trim().equals(name.trim(), ignoreCase = true) &&
      name.replace(" ", "").startsWith("MemoMind", ignoreCase = true)
  }
}

internal interface GeminiPcmTrack : AutoCloseable {
  fun isRoutedTo(glasses: GeminiGlasses): Boolean
  /** Nonblocking, advances the buffer by the number of bytes accepted. */
  fun write(pcm: ByteBuffer): Int
}

/** A bounded playback queue independent of the socket and microphone executors. */
internal class GeminiSpokenOutput(
  private val openTrack: (GeminiGlasses, () -> Unit) -> GeminiPcmTrack?,
) {
  @Volatile var enabled = false
    @Synchronized set(value) {
      field = value
      if (!value) flush()
    }
  var glasses: GeminiGlasses? = null
    @Synchronized set(value) {
      if (value != field) flush()
      field = value
    }
  var interrupted = false
    @Synchronized set(value) {
      field = value
      if (value) flush()
    }

  private var worker: GeminiSerialQueue? = null
  private var track: GeminiPcmTrack? = null
  private val pending = ArrayDeque<ByteBuffer>()
  private var queuedBytes = 0

  @Synchronized fun offer(content: JSONObject) {
    if (!enabled || interrupted || glasses == null) return
    GeminiWireProtocol.forEachPcm(content) { pcm ->
      // At most two seconds of mono PCM16; never replay a backlog after a stalled route.
      if (queuedBytes + pcm.size > GeminiWireProtocol.outputRate * 4) {
        flush()
        return@forEachPcm
      }
      val queue = worker ?: GeminiSerialQueue().also { worker = it }
      queuedBytes += pcm.size
      pending.addLast(ByteBuffer.wrap(pcm))
      if (pending.size == 1) queue.dispatch { drain(queue) }
    }
  }

  // Each worker belongs to one stream. A delayed write or routing callback from a
  // discarded track must never write to or tear down its replacement.
  @Synchronized private fun drain(queue: GeminiSerialQueue) {
    if (worker !== queue) return
    val target = glasses ?: return
    try {
      val output = track ?: openTrack(target) { routeChanged(queue) }?.also { track = it }
        ?: return flush()
      if (!output.isRoutedTo(target)) return flush()
      val head = pending.first()
      val written = output.write(head)
      if (written < 0) return flush()
      queuedBytes -= written
      if (!head.hasRemaining()) pending.removeFirst()
      if (pending.isNotEmpty()) {
        queue.after(if (head.hasRemaining()) 10L else 0L) { drain(queue) }
      }
    } catch (_: RuntimeException) {
      // Audio service or permission failure: drop speech, keep translating.
      flush()
    }
  }

  @Synchronized private fun routeChanged(queue: GeminiSerialQueue) {
    if (worker !== queue) return
    val target = glasses ?: return
    try {
      if (track?.isRoutedTo(target) != true) flush()
    } catch (_: RuntimeException) {
      flush()
    }
  }

  @Synchronized fun flush() {
    worker?.close()
    worker = null
    pending.clear()
    queuedBytes = 0
    val old = track
    track = null
    old?.close()
  }
}
