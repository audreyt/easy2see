package com.mentra.bluetoothsdk.sgcs

import java.nio.charset.CharacterCodingException

/** MemoMind GM business framing: one physical frame per GATT write. */
internal object GmWire {
  const val maxLogical = 80 * 1024
  const val minFrameBytes = 10
  const val maxFrameBytes = 512
  const val headerAndChecksum = 9

  const val tlvBytes = 0x01
  const val tlvString = 0x02
  const val tlvInt32 = 0x03
  const val tlvJSON = 0x05
  const val tlvStatus = 0x06
  const val tlvInt16 = 0x07
  const val tlvInt8 = 0x08

  const val statusSuccess = 0
  const val statusRetry = 8

  const val firstHead = 0xFA
  private const val lastFragment = 239
  private const val headerSize = headerAndChecksum - 2
  private const val tlvHeaderSize = 4

  class TLV(val kind: Int, val value: ByteArray)

  class Frame(
    val head: Int, val logical: Int, val event: Int, val service: Int, val command: Int,
    val chunk: ByteArray, val raw: ByteArray,
  ) {
    fun matches(other: Frame): Boolean =
      logical == other.logical && event == other.event && service == other.service && command == other.command
  }

  class Inbound(val event: Int, val service: Int, val command: Int, val body: ByteArray) {
    val tlvs: List<TLV> get() = parseTLVs(body).orEmpty()

    val status: Int?
      get() {
        val values = tlvs
        return values.firstOrNull { it.kind == tlvStatus }?.value?.u8(0)
          ?: if (service == GmCommands.webBridge && command == GmCommands.webBridgeMessage) {
            values.firstOrNull { it.kind == tlvInt8 }?.value?.u8(0)
          } else null
      }

    val text: String?
      get() = tlvs.firstOrNull { it.kind == tlvString || it.kind == tlvJSON }
        ?.value?.utf8OrNull()?.trimEnd('\u0000')
  }

  fun tlv(kind: Int, value: ByteArray): ByteArray? {
    if (kind !in 0..255 || value.size > maxLogical - headerAndChecksum - tlvHeaderSize) return null
    return byteArrayOf(kind.toByte()) + be24(value.size) + value
  }

  fun int8(value: Int): ByteArray? =
    if (value in 0..255) tlv(tlvInt8, byteArrayOf(value.toByte())) else null

  fun stringTLV(text: String): ByteArray? =
    text.utf8OrNull()?.let { tlv(tlvString, it) }

  fun jsonTLV(text: String): ByteArray? =
    text.utf8OrNull()?.let { tlv(tlvJSON, it) }

  /** [frameBytes] is the characteristic write limit, not the ATT MTU. */
  fun frames(
    event: Int, service: Int, command: Int, body: ByteArray, frameBytes: Int = maxFrameBytes,
  ): List<ByteArray>? {
    if (event !in 0..255 || service !in 0..255 || command !in 0..255) return null
    if (frameBytes !in minFrameBytes..maxFrameBytes || body.size > maxLogical - headerAndChecksum) return null
    val capacity = frameBytes - headerAndChecksum
    val count = maxOf(1, (body.size + capacity - 1) / capacity)
    if (count > lastFragment) return null
    val logical = be24(body.size + headerAndChecksum)
    return List(count) { index ->
      val start = index * capacity
      val end = minOf(start + capacity, body.size)
      ByteArray(headerAndChecksum + end - start).also { raw ->
        raw[0] = (if (index == 0) firstHead else index).toByte()
        logical.copyInto(raw, 1)
        raw[4] = event.toByte()
        raw[5] = service.toByte()
        raw[6] = command.toByte()
        body.copyInto(raw, headerSize, start, end)
        val checksumIndex = raw.size - 2
        val sum = raw.checksum(0, checksumIndex)
        raw[checksumIndex] = (sum shr 8).toByte()
        raw[checksumIndex + 1] = sum.toByte()
      }
    }
  }

  fun parseFrame(packet: ByteArray): Frame? {
    if (packet.size !in headerAndChecksum..maxFrameBytes) return null
    val head = packet.u8(0)
    val logical = packet.readBe24(1)
    if (!isFrameHead(head) || logical !in packet.size..maxLogical) return null
    val checksumIndex = packet.size - 2
    if (packet.checksum(0, checksumIndex) != packet.readBe16(checksumIndex)) return null
    return Frame(
      head, logical, packet.u8(4), packet.u8(5), packet.u8(6),
      packet.copyOfRange(headerSize, checksumIndex), packet.copyOf(),
    )
  }

  /** Reassemble complete, ordered physical frames belonging to one message. */
  fun reassemble(packets: List<ByteArray>): ByteArray? {
    if (packets.isEmpty() || packets.size > lastFragment + 1) return null
    val first = parseFrame(packets[0]) ?: return null
    val body = ByteArray(first.logical - headerAndChecksum)
    var offset = 0
    for ((index, packet) in packets.withIndex()) {
      val frame = if (index == 0) first else parseFrame(packet) ?: return null
      val expectedHead = if (index == 0) firstHead else index
      if (frame.head != expectedHead || !frame.matches(first) || frame.chunk.size > body.size - offset) return null
      frame.chunk.copyInto(body, offset)
      offset += frame.chunk.size
      if (offset == body.size && index != packets.lastIndex) return null
    }
    return body.takeIf { offset == body.size }
  }

  fun parseTLVs(body: ByteArray): List<TLV>? {
    val result = mutableListOf<TLV>()
    var pos = 0
    while (pos < body.size) {
      if (body.size - pos < tlvHeaderSize) return null
      val kind = body.u8(pos)
      val size = body.readBe24(pos + 1)
      pos += tlvHeaderSize
      if (size > body.size - pos) return null
      val width = when (kind) {
        tlvInt32 -> 4
        tlvInt16 -> 2
        tlvStatus, tlvInt8 -> 1
        else -> null
      }
      if (width != null && size != width) return null
      val value = body.copyOfRange(pos, pos + size)
      if (kind == tlvString || kind == tlvJSON) {
        val text = value.utf8OrNull() ?: return null
        if (kind == tlvJSON && !GmJSON.isValid(text.trimEnd('\u0000'))) return null
      }
      result.add(TLV(kind, value))
      pos += size
    }
    return result
  }

  fun applicationBody(channel: Int, payload: ByteArray): ByteArray? {
    if (payload.isEmpty() || channel !in 0..0xFFFF) return null
    val channelTLV = tlv(tlvInt16, be16(channel)) ?: return null
    val payloadTLV = tlv(tlvBytes, payload) ?: return null
    return channelTLV + payloadTLV
  }

  /** GRAY_4: two luminances per byte, high nibble first, padded at each row end. */
  fun gray4(width: Int, height: Int, samples: ByteArray): ByteArray? {
    if (width <= 0 || height <= 0 || width.toLong() * height != samples.size.toLong()) return null
    val stride = width / 2 + width % 2
    val rows = ByteArray(stride * height)
    for (y in 0 until height) {
      for (x in 0 until width) {
        val level = samples.u8(y * width + x) shr 4
        val index = y * stride + x / 2
        rows[index] = if (x % 2 == 0) (level shl 4).toByte() else (rows.u8(index) or level).toByte()
      }
    }
    return rows
  }

  /** Channel 6 bitmap, visible only while the glasses run a Web Bridge plugin. */
  fun webBridgeBitmap(x: Int, y: Int, width: Int, height: Int, samples: ByteArray): ByteArray? {
    if (x !in 0..0xFFFF || y !in 0..0xFFFF || width !in 1..0xFFFF || height !in 1..0xFFFF) return null
    val pixels = gray4(width, height, samples) ?: return null
    val stride = width / 2 + width % 2
    val payload = be16(x) + be16(y) + be16(width) + be16(height) + be16(stride) + pixels
    return applicationBody(channel = 6, payload = payload)
  }

  fun be24(value: Int): ByteArray =
    byteArrayOf((value shr 16).toByte(), (value shr 8).toByte(), value.toByte())

  /** Length at [start]: positive for a frame, zero for incomplete, -1 to discard one byte. */
  fun takeFrameLength(bytes: ByteArray, start: Int): Int {
    val head = bytes.u8(start)
    if (!isFrameHead(head)) return -1
    val available = bytes.size - start
    if (available < headerAndChecksum) return 0
    val logical = bytes.readBe24(start + 1)
    if (logical !in headerAndChecksum..maxLogical) return -1
    val limit = minOf(maxFrameBytes, logical)
    val upper = minOf(limit, available)
    // Prefer a checksum match for the whole GATT value before trying prefix boundaries.
    if (available <= limit &&
      bytes.checksum(start, bytes.size - 2) == bytes.readBe16(bytes.size - 2)
    ) return available
    var sum = bytes.checksum(start, start + headerSize)
    for (length in headerAndChecksum..upper) {
      val end = start + length
      if (sum == bytes.readBe16(end - 2) &&
        (end == bytes.size || (head == firstHead && logical == length) || isFrameHead(bytes.u8(end)))
      ) return length
      sum = (sum + bytes.u8(end - 2)) and 0xFFFF
    }
    return if (available >= limit) -1 else 0
  }

  private fun isFrameHead(head: Int): Boolean = head == firstHead || head in 1..lastFragment
  private fun be16(value: Int) = byteArrayOf((value shr 8).toByte(), value.toByte())
  private fun ByteArray.u8(index: Int) = this[index].toInt() and 0xFF
  private fun ByteArray.readBe16(index: Int) = (u8(index) shl 8) or u8(index + 1)
  private fun ByteArray.readBe24(index: Int) = (u8(index) shl 16) or readBe16(index + 1)

  private fun ByteArray.checksum(start: Int, end: Int): Int {
    var sum = 0
    for (i in start until end) sum += u8(i)
    return sum and 0xFFFF
  }

  private fun ByteArray.utf8OrNull(): String? = try {
    decodeToString(throwOnInvalidSequence = true)
  } catch (_: CharacterCodingException) {
    null
  }

  private fun String.utf8OrNull(): ByteArray? = try {
    encodeToByteArray(throwOnInvalidSequence = true)
  } catch (_: CharacterCodingException) {
    null
  }
}
