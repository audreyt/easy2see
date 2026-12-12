package com.mentra.bluetoothsdk.sgcs

internal class GmEventIds {
  private var next = 1
  private val pending = mutableSetOf<Int>()

  fun allocate(): Int? {
    repeat(255) {
      val id = next
      next = if (id == 255) 1 else id + 1
      if (pending.add(id)) return id
    }
    return null
  }

  fun release(id: Int) {
    pending.remove(id)
  }

  val inUse: Int get() = pending.size
}

/** Coalesces pending items by ID and paces display writes at 30 Hz. */
internal class GmSendQueue(var interval: Double = 1.0 / 30.0) {
  class Item(
    val id: String, val paced: Boolean, val event: Int, val service: Int, val command: Int,
    val frames: List<ByteArray>,
  )

  private val items = mutableListOf<Item>()
  val queued: List<Item> get() = items.toList()
  private var lastPacedStart = Double.NEGATIVE_INFINITY
  private var busy = false

  fun enqueue(item: Item) {
    val index = items.indexOfFirst { it.id == item.id }
    if (index < 0) items.add(item) else items[index] = item
  }

  /** [now] and [interval] are seconds; the caller supplies monotonic time. */
  fun next(now: Double): Item? {
    if (busy || items.isEmpty()) return null
    if (items[0].paced && now - lastPacedStart < interval) return null
    val item = items.removeAt(0)
    busy = true
    if (item.paced) lastPacedStart = now
    return item
  }

  fun finished() {
    busy = false
  }

  val isBusy: Boolean get() = busy
  val isEmpty: Boolean get() = items.isEmpty() && !busy
}

/** Serializes one message: fragment writes need flow credit; the last write needs a nonempty reply. */
internal class GmTransfer(
  val event: Int, val service: Int? = null, val command: Int? = null, val frames: List<ByteArray>,
) {
  enum class Phase { needsWrite, needsFlow, needsFinal, done, failed }

  var index = 0
    private set
  var phase = Phase.needsWrite
    private set

  val frameToWrite: ByteArray?
    get() = if (phase == Phase.needsWrite) frames.getOrNull(index) else null

  fun markWritten() {
    if (phase != Phase.needsWrite || index >= frames.size) return
    phase = if (index == frames.lastIndex) Phase.needsFinal else Phase.needsFlow
  }

  private fun matches(message: GmWire.Inbound): Boolean =
    message.event == event && (service == null || message.service == service) &&
      (command == null || message.command == command)

  fun advance(emptyNotification: Boolean, message: GmWire.Inbound?): ByteArray? {
    val reply = message?.takeIf(::matches)
    return when (phase) {
      Phase.needsFlow -> {
        when {
          reply?.body?.isNotEmpty() == true -> {
            phase = Phase.failed
            null
          }
          emptyNotification || reply?.body?.isEmpty() == true -> {
            index += 1
            phase = Phase.needsWrite
            frames[index]
          }
          else -> null
        }
      }
      Phase.needsFinal -> {
        if (!emptyNotification && reply?.body?.isNotEmpty() == true) phase = Phase.done
        null
      }
      Phase.needsWrite, Phase.done, Phase.failed -> null
    }
  }
}

/** Buffers split GATT values and reassembles ordered GM fragments. Empty notifications are not frames. */
internal class GmReceiver {
  private var buffer = ByteArray(0)
  private var first: GmWire.Frame? = null
  private var body = ByteArray(0)
  private var received = 0
  private var nextHead = 0

  fun reset() {
    buffer = ByteArray(0)
    resetMessage()
  }

  fun ingest(chunk: ByteArray): List<GmWire.Inbound> {
    if (chunk.isEmpty()) return emptyList()
    val bytes = buffer + chunk
    val inbound = mutableListOf<GmWire.Inbound>()
    var start = 0
    while (start < bytes.size) {
      val length = GmWire.takeFrameLength(bytes, start)
      if (length == 0) break
      if (length < 0) {
        start += 1
        continue
      }
      val packet = bytes.copyOfRange(start, start + length)
      start += length
      val frame = GmWire.parseFrame(packet) ?: continue
      push(frame)?.let(inbound::add)
    }
    buffer = bytes.copyOfRange(start, bytes.size)
    return inbound
  }

  private fun push(frame: GmWire.Frame): GmWire.Inbound? {
    if (frame.head == GmWire.firstHead) {
      resetMessage()
      first = frame
      body = ByteArray(frame.logical - GmWire.headerAndChecksum)
      nextHead = 1
    } else {
      val initial = first
      if (initial == null || frame.head != nextHead || !frame.matches(initial)) {
        resetMessage()
        return null
      }
      nextHead += 1
    }
    if (frame.chunk.size > body.size - received) {
      resetMessage()
      return null
    }
    frame.chunk.copyInto(body, received)
    received += frame.chunk.size
    if (received != body.size) return null
    val message = GmWire.Inbound(frame.event, frame.service, frame.command, body)
    resetMessage()
    return message
  }

  private fun resetMessage() {
    first = null
    body = ByteArray(0)
    received = 0
    nextHead = 0
  }
}
