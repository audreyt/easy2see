package com.mentra.bluetoothsdk.sgcs

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MemoMindTransportTest {
  @Test
  fun rotatingBleAdvertisementsDoNotReplaceAnExistingClassicBond() {
    val seen = MemoMindDiscovery()
    assertTrue(seen.add("02:00:00:00:00:01", "MemoMind One", bonded = true))
    assertFalse(seen.add("02:00:00:00:00:02", "MemoMind One", bonded = false))
    assertFalse(seen.add("02:00:00:00:00:03", "memomind one", bonded = false))
    assertTrue(seen.add("02:00:00:00:00:04", "GM-Other", bonded = false))
    seen.clear()
    assertTrue(seen.add("02:00:00:00:00:02", "MemoMind One", bonded = false))
  }

  @Test
  fun selectionRequiresAnExactNameOrAddress() {
    val address = "02:00:00:00:00:AA"
    val other = "02:00:00:00:00:BB"
    val nameTarget = requireNotNull(MemoMindTarget.from("MemoMind One"))
    assertTrue(nameTarget.matches(address, "memomind one"))
    assertFalse(nameTarget.matches(address, "MemoMind One Nearby"))
    assertFalse(nameTarget.matches(address, null))
    val addressTarget = requireNotNull(MemoMindTarget.from(address.lowercase()))
    assertTrue(addressTarget.matches(address, null))
    assertFalse(addressTarget.matches(other, address))
    assertNull(MemoMindTarget.from("NOT_SET"))
    assertNull(MemoMindTarget.from(""))
  }

  @Test
  fun bilingualCaptionUsesNativeTranslationWithUtf8TranslationFirst() {
    val caption = requireNotNull(MemoMindHudContent.bilingual("測試", "Test"))
    assertEquals(0x03, caption.service)
    assertEquals(0x04, caption.command)
    val wire = requireNotNull(caption.encode())
    val tlv = requireNotNull(GmWire.parseTLVs(wire)).single()
    assertEquals(GmWire.tlvJSON, tlv.kind)
    assertEquals("[\"測試\",\"Test\"]", tlv.value.decodeToString())
  }

  @Test
  fun classicPageUsesOneMultilineStringAndCommitsTheFocusRows() {
    val text = requireNotNull(MemoMindHudContent.bilingual("早安", "Good morning")).classicPage()
    assertEquals(4, text.service)
    assertEquals(5, text.command)
    val fields = requireNotNull(GmWire.parseTLVs(requireNotNull(text.encode())))
    assertArrayEquals(byteArrayOf(1), fields[0].value)
    assertEquals("[\" \\n \\n \\n早安\\nGood morning\"]", fields[1].value.decodeToString())
    val refresh = requireNotNull(GmWire.parseTLVs(GmCommands.classicPageRefresh()))
    assertEquals(listOf(8, 8, 5), refresh.map { it.kind })
    assertArrayEquals(byteArrayOf(1), refresh[0].value)
    assertArrayEquals(byteArrayOf(0), refresh[1].value)
    assertEquals("[3,4]", refresh[2].value.decodeToString())
  }

  @Test
  fun classicPageKeepsLatestTranslationAndSourceInTheBrightRows() {
    val caption = requireNotNull(MemoMindHudContent.bilingual(
      "很久以前\n前一句\n上一句\n最新一句",
      "Discard this older line\nAsk not what your country can do for you. Ask what you can do for your country",
    ))
    val rows = caption.classicPage().lines.single().lines()
    assertEquals("最新一句", rows[3])
    assertEquals("for you. Ask what you can do for", rows[4])
    assertEquals("your country", rows[5])
    assertNull(MemoMindHudContent.bilingual(" ", "\n"))
  }

  @Test
  fun oneSideUsesTheTeleprompterPageAndBlankContentClears() {
    val text = MemoMindHudContent.bilingual("", "Line one\n\nLine three")
    assertEquals(MemoMindHudContent.Page(listOf("Line one", "", "Line three")), text)
    assertEquals(0x04, text?.service)
    assertEquals(0x05, text?.command)
    assertNull(MemoMindHudContent.bilingual("", ""))
    assertNull(MemoMindHudContent.text("\n\n"))
  }

  @Test
  fun notificationCreditBeforeGattCompletionDoesNotReleaseTheWriteSlot() {
    val frames = listOf(byteArrayOf(0x01), byteArrayOf(0x02))
    val exchange = MemoMindFrameExchange(GmTransfer(7, 3, 4, frames))
    assertArrayEquals(frames[0], exchange.startFrame())
    exchange.receive(true, null)
    assertTrue(exchange.awaitingGatt)
    assertNull(exchange.startFrame())

    exchange.writeCompleted()
    assertArrayEquals(frames[1], exchange.startFrame())
    exchange.receive(false, reply(service = 4, status = GmWire.statusSuccess))
    assertEquals(GmTransfer.Phase.needsFinal, exchange.phase)
    exchange.receive(false, reply(service = 3, status = GmWire.statusRetry))
    assertEquals(GmTransfer.Phase.done, exchange.phase)
    assertTrue(exchange.awaitingGatt)
    exchange.writeCompleted()
    assertFalse(exchange.awaitingGatt)
    assertEquals(GmWire.statusRetry, exchange.status)
  }

  @Test
  fun gattCompletionWithoutGmCreditDoesNotAdvanceFragmentsOrCompleteTheCommand() {
    val frames = listOf(byteArrayOf(0x01), byteArrayOf(0x02))
    val exchange = MemoMindFrameExchange(GmTransfer(7, 3, 4, frames))
    assertArrayEquals(frames[0], exchange.startFrame())
    exchange.writeCompleted()
    assertEquals(GmTransfer.Phase.needsFlow, exchange.phase)
    assertNull(exchange.startFrame())

    exchange.receive(true, null)
    assertArrayEquals(frames[1], exchange.startFrame())
    exchange.writeCompleted()
    exchange.receive(true, null)
    assertEquals(GmTransfer.Phase.needsFinal, exchange.phase)
    exchange.receive(false, reply(service = 3, status = GmWire.statusSuccess))
    assertEquals(GmTransfer.Phase.done, exchange.phase)
    assertEquals(GmWire.statusSuccess, exchange.status)
  }

  private fun reply(service: Int, status: Int) =
    GmWire.Inbound(7, service, 4, requireNotNull(GmWire.tlv(GmWire.tlvStatus, byteArrayOf(status.toByte()))))
}
