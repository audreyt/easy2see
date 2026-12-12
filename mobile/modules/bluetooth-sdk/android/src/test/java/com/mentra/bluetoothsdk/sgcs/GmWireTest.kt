package com.mentra.bluetoothsdk.sgcs

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class GmWireTest {
  @Test
  fun commandsMatchPublishedSwiftFrames() {
    val fixtures = listOf(
      "fa0000090101010106" to GmCommands.heartbeatBody(),
      "fa0000090101020107" to ByteArray(0),
      "fa000009010106010b" to ByteArray(0),
      "fa00000e01010e08000001050126" to GmCommands.brightness(5),
      "fa00000e01010f08000001010123" to GmCommands.autoBrightness(true),
      "fa00000e01010a08000001040121" to GmCommands.screenHeight(4),
      "fa00000e01010b08000001040122" to GmCommands.opticalDistance(4),
      "fa0000110103010200000444656d6f029b" to GmCommands.translationStart("Demo"),
      "fa00001b0103040500000e5b2248656c6c6f222c224869225d0541" to GmCommands.translationFinal("Hello", "Hi"),
      "fa000020010401050000135b3630302c3335302c332c312c312c322c305d051d" to GmCommands.teleprompterStart(),
      "fa00001b0104050800000101050000095b2248656c6c6f225d0427" to GmCommands.teleprompterText(listOf("Hello")),
      (
        "fa0000650105010800000101050000537b226964223a312c2261223a2244656d6f222c2274797065223a302c" +
          "227473223a302c2263223a2248656c6c6f222c227469223a2253444b222c22706b675f6e616d65223a" +
          "226578616d706c652e73646b227d19eb"
        ) to GmCommands.notification(1, "Demo", "SDK", "Hello", 0, "example.sdk"),
    )
    for ((hex, body) in fixtures) {
      val expected = hex.bytes()
      val service = expected[5].toInt()
      val command = expected[6].toInt()
      assertArrayEquals(expected, frames(1, service, command, requireNotNull(body)).single())
      assertArrayEquals(body, GmWire.parseFrame(expected)?.chunk)
    }
  }

  @Test
  fun translationPreservesTraditionalChineseAndJsonEscapesInWireOrder() {
    val body = requireNotNull(GmCommands.translationFinal("繁體「你好」\n😀", "Hi \"there\"\\\t\u0000"))
    val expected = """["繁體「你好」\n😀","Hi \"there\"\\\t\u0000"]"""
    val tlv = requireNotNull(GmWire.parseTLVs(body)).single()
    assertEquals(GmWire.tlvJSON, tlv.kind)
    assertArrayEquals(expected.encodeToByteArray(), tlv.value)
  }

  @Test
  fun sixHundredBytePayloadMatchesSwiftFragmentBoundariesAndChecksums() {
    val body = application(600)
    val parts = frames(1, 0x0F, 0x28, body)
    assertEquals(listOf(512, 116), parts.map { it.size })
    assertArrayEquals("fa00026b010f2807000002000101000258".bytes(), parts[0].copyOfRange(0, 17))
    assertArrayEquals("0100026b010f28".bytes(), parts[1].copyOfRange(0, 7))
    assertArrayEquals("7f31".bytes(), parts[0].takeLast(2).toByteArray())
    assertArrayEquals("1bd1".bytes(), parts[1].takeLast(2).toByteArray())
    assertArrayEquals(body, GmWire.reassemble(parts))

    val fallback = frames(1, 0x0F, 0x28, body, 20)
    assertEquals(56, fallback.size)
    assertArrayEquals("fa00026b010f2807000002000101000258410245".bytes(), fallback[0])
    assertTrue(fallback.all { it.size <= 20 })
    assertArrayEquals(body, GmWire.reassemble(fallback))
  }

  @Test
  fun rejectsIncompleteOutOfOrderMismatchedAndDamagedFrames() {
    val body = application(600)
    val parts = frames(1, 0x0F, 0x28, body)
    val foreign = frames(2, 0x0F, 0x28, body)
    assertNull(GmWire.reassemble(parts.take(1)))
    assertNull(GmWire.reassemble(parts.reversed()))
    assertNull(GmWire.reassemble(parts + parts[1]))
    assertNull(GmWire.reassemble(listOf(parts[0], foreign[1])))
    assertNull(GmWire.parseFrame(parts[0].copyOf().also { it[it.lastIndex] = 0 }))
    assertNull(GmWire.parseFrame("f000000901010100fc".bytes())) // valid checksum, invalid head
    assertNull(GmWire.parseFrame("fa0000080101010105".bytes())) // logical length is too short
  }

  @Test
  fun enforcesFrameAndTlvBoundsWithoutWrappingUnsignedValues() {
    val body = ByteArray(239 * 11)
    val parts = frames(255, 255, 255, body, 20)
    assertEquals(239, parts.size)
    assertEquals(255, GmWire.parseFrame(parts[0])?.event)
    assertArrayEquals(body, GmWire.reassemble(parts))
    assertNull(GmWire.frames(1, 1, 1, body + byteArrayOf(0), 20))
    assertNull(GmWire.frames(1, 1, 1, ByteArray(0), 9))
    assertNull(GmWire.frames(1, 1, 1, ByteArray(GmWire.maxLogical - 8)))
    assertNull(GmWire.frames(256, 1, 1, ByteArray(0)))
    assertNull(GmWire.int8(-1))
    assertNull(GmWire.int8(256))
    assertArrayEquals("08000001ff".bytes(), GmWire.int8(255))
    assertNull(GmWire.applicationBody(1, ByteArray(0)))
  }

  @Test
  fun parsesOnlyWellFormedTlvWidthsUtf8AndJson() {
    for (malformed in listOf("08000002ff", "080000020001", "03000001ff", "02000002c328", "0600000000")) {
      assertNull(GmWire.parseTLVs(malformed.bytes()))
    }
    for (malformed in listOf("", "nul", "true false", "{unquoted:1}", "[1,]", "[TRUE]", "\"\n\"", "\"\\'\"")) {
      assertNull(GmWire.parseTLVs(requireNotNull(GmWire.jsonTLV(malformed))))
    }
    for (valid in listOf("null", "true", "2E3", "\"繁體\"", "{\"ok\":[1,true,null]}\u0000\u0000")) {
      val body = requireNotNull(GmWire.jsonTLV(valid))
      assertEquals(valid.trimEnd('\u0000'), GmWire.Inbound(1, 1, 2, body).text)
    }
    val unknown = requireNotNull(GmWire.parseTLVs("ab000001ff".bytes())).single()
    assertEquals(0xAB, unknown.kind)
    assertArrayEquals("ff".bytes(), unknown.value)
  }

  @Test
  fun genericStatusWinsAndOnlyWebBridgeInterpretsInt8AsStatus() {
    val webBridgeAck = "08000001020300000400000000".bytes()
    assertEquals(2, GmWire.Inbound(1, 0x0F, 0x28, webBridgeAck).status)
    assertEquals(8, GmWire.Inbound(1, 0x0F, 0x28, webBridgeAck + "0600000108".bytes()).status)
    assertNull(GmWire.Inbound(1, 0x03, 0x16, webBridgeAck).status)
  }

  @Test
  fun bitmapMatchesSwiftCheckerboardAndPadsOddWidthRows() {
    val checkerboard = requireNotNull(GmWire.webBridgeBitmap(0, 0, 2, 2, "ff0000ff".bytes()))
    val expected = "fa00001f010f280700000200060100000c00000000000200020001f00f0271"
    assertArrayEquals(expected.bytes(), frames(1, 0x0F, 0x28, checkerboard).single())
    assertArrayEquals("f0a01230".bytes(), GmWire.gray4(3, 2, "ff00af102030".bytes()))
    assertNull(GmWire.gray4(Int.MAX_VALUE, Int.MAX_VALUE, byteArrayOf(0)))
  }

  @Test
  fun receiverReassemblesSplitAndCoalescedNotificationsAfterNoise() {
    val receiver = GmReceiver()
    val heartbeat = "fa0000090101010106".bytes()
    val brightness = "fa00000e01010e08000001050126".bytes()
    assertTrue(receiver.ingest("00ff".bytes() + brightness.copyOfRange(0, 4)).isEmpty())
    val messages = receiver.ingest(brightness.copyOfRange(4, brightness.size) + heartbeat + "00ff".bytes())
    assertEquals(listOf(14, 1), messages.map { it.command })
    assertArrayEquals("0800000105".bytes(), messages.first().body)
    assertEquals(1, receiver.ingest(ByteArray(2048) { 0xFA.toByte() } + heartbeat).single().command)
  }

  @Test
  fun receiverDiscardsPartialMessageOnResetOrNewFirstFragment() {
    val receiver = GmReceiver()
    val body = application(40)
    val parts = frames(9, 0x0F, 0x28, body, 20)
    assertTrue(receiver.ingest(parts[0]).isEmpty())
    receiver.reset()
    assertTrue(parts.drop(1).flatMap(receiver::ingest).isEmpty())
    assertTrue(receiver.ingest(parts[0]).isEmpty())
    assertEquals(1, receiver.ingest("fa0000090101010106".bytes()).single().command)
    assertTrue(parts.drop(1).flatMap(receiver::ingest).isEmpty())
    assertArrayEquals(body, parts.flatMap(receiver::ingest).single().body)
  }

  @Test
  fun transferRequiresCreditAndCorrelatedNonemptyFinalReply() {
    val parts = frames(5, 0x0F, 0x28, application(12), 20)
    val transfer = GmTransfer(5, 0x0F, 0x28, parts)
    val unrelated = GmWire.Inbound(5, 0x0F, 0x16, "0600000100".bytes())
    val reply = GmWire.Inbound(5, 0x0F, 0x28, "0600000100".bytes())
    val emptyReply = GmWire.Inbound(5, 0x0F, 0x28, ByteArray(0))
    assertArrayEquals(parts[0], transfer.frameToWrite)
    transfer.markWritten()
    assertNull(transfer.advance(false, unrelated))
    assertEquals(GmTransfer.Phase.needsFlow, transfer.phase)
    assertArrayEquals(parts[1], transfer.advance(true, null))
    transfer.markWritten()
    assertNull(transfer.advance(false, unrelated))
    assertNull(transfer.advance(false, emptyReply))
    assertEquals(GmTransfer.Phase.needsFinal, transfer.phase)
    assertNull(transfer.advance(false, reply))
    assertEquals(GmTransfer.Phase.done, transfer.phase)
  }

  @Test
  fun transferFailsOnMatchingNonemptyReplyBeforeLastFragment() {
    val parts = frames(5, 0x0F, 0x28, application(12), 20)
    val transfer = GmTransfer(5, 0x0F, 0x28, parts)
    transfer.markWritten()
    val reply = GmWire.Inbound(5, 0x0F, 0x28, "0600000101".bytes())
    assertNull(transfer.advance(false, reply))
    assertEquals(GmTransfer.Phase.failed, transfer.phase)
  }

  @Test
  fun queueCoalescesTextAndEnforcesThirtyHertzWithoutPacingSettings() {
    val queue = GmSendQueue()
    queue.enqueue(item("hud-text", true, 1))
    queue.enqueue(item("setting", false, 2))
    queue.enqueue(item("hud-text", true, 3))
    assertEquals(3, queue.next(0.0)?.event)
    assertNull(queue.next(0.0))
    queue.finished()
    assertEquals(2, queue.next(0.01)?.event)
    queue.finished()
    queue.enqueue(item("hud-text", true, 4))
    assertNull(queue.next(0.03))
    assertEquals(4, queue.next(0.035)?.event)
  }

  @Test
  fun eventIdsWrapAndSkipHeldIds() {
    val ids = GmEventIds()
    assertEquals((1..255).toList(), List(255) { ids.allocate() })
    assertNull(ids.allocate())
    ids.release(1)
    ids.release(255)
    assertEquals(253, ids.inUse)
    assertEquals(1, ids.allocate())
    assertEquals(255, ids.allocate())
    assertNull(ids.allocate())
  }

  @Test
  fun scanFilterKeepsMemoMindSeparateFromNimoAndShortUuidLookalikes() {
    assertTrue(GmScanFilter.matches(null, listOf(" FB349B5F-8000-0080-0010-002020000000 ")))
    for (name in listOf("MemoMind One", "Memo Mind", "XGIMI Glass", "GM-1042", " gm_1042 ")) {
      assertTrue(GmScanFilter.matches(name))
    }
    assertFalse(GmScanFilter.matches("NIMO_GM-1234"))
    assertFalse(GmScanFilter.matches(null, listOf("00002020-0000-1000-8000-00805f9b34fb")))
    assertTrue(GmScanFilter.isRejectedService("00007033-0000-1000-8000-00805F9B34FB"))
    assertFalse(GmScanFilter.isRejectedService("fb349b5f-8000-0080-0010-002020000000"))
  }

  @Test
  fun levelsClampToTheFirmwareRangesAndRoundBrightness() {
    assertEquals(listOf(0, 0, 1, 5, 10), listOf(-1, 4, 5, 50, 101).map(GmLevels::brightness))
    assertEquals(listOf(0, 4, 8), listOf(-3, 4, 11).map(GmLevels::optic))
    assertEquals(listOf(0, 30, 60), listOf(-1, 30, 90).map(GmLevels::angle))
  }

  private fun String.bytes(): ByteArray = chunked(2).map { it.toInt(16).toByte() }.toByteArray()

  private fun application(size: Int): ByteArray =
    requireNotNull(GmWire.applicationBody(1, ByteArray(size) { 0x41 }))

  private fun frames(event: Int, service: Int, command: Int, body: ByteArray, limit: Int = 512): List<ByteArray> =
    requireNotNull(GmWire.frames(event, service, command, body, limit))

  private fun item(id: String, paced: Boolean, event: Int): GmSendQueue.Item =
    GmSendQueue.Item(id, paced, event, 1, 1, listOf(byteArrayOf(event.toByte())))
}
