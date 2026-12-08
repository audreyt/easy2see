package com.mentra.bluetoothsdk

import com.mentra.bluetoothsdk.sgcs.EvenBLETransport
import com.mentra.bluetoothsdk.utils.G2Text
import java.io.ByteArrayOutputStream
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class G2TextTest {
  @Test fun blankRowsAreEncodedOnlyAtTheDeviceBoundary() {
    assertEquals("hello\n\u200B\nworld\n\u200B", G2Text.containerContent("hello\n\nworld\n"))
    assertEquals(" ", G2Text.containerContent(""))
    assertEquals("hello\nworld", G2Text.containerContent("hello\nworld"))
  }

  @Test fun evenBleTransportPacketsStayWithin244ByteAttMtuAtBoundaryLengths() {
    val cases = listOf(
      0 to 1,
      1 to 1,
      234 to 1, // 8B header + 234B payload + 2B CRC = 244B
      235 to 2, // 235B needs a separate 2B CRC packet so last packet doesn't hit 245B
      236 to 2,
      237 to 2,
      470 to 2, // 236 + 234 -> 244B + 244B
      471 to 3, // 236 + 235 -> 244B + 243B + 10B CRC
      472 to 3,
    )
    for ((len, expectedPackets) in cases) {
      val payload = ByteArray(len) { (it and 0xFF).toByte() }
      val packets = EvenBLETransport.buildPackets(
        syncId = 7,
        serviceId = 0xE0.toByte(),
        payload = payload,
        reserveFlag = true,
      )
      assertEquals("len=$len", expectedPackets, packets.size)
      val reassembled = ByteArrayOutputStream()
      packets.forEachIndexed { idx, packet ->
        assertTrue("len=$len pkt=$idx size=${packet.size}", packet.size <= 244)
        assertEquals("len=$len pkt=$idx payloadLen", packet.size - 8, packet[3].toInt() and 0xFF)
        assertEquals("len=$len pkt=$idx totalPackets", packets.size, packet[4].toInt() and 0xFF)
        assertEquals("len=$len pkt=$idx serialNum", idx + 1, packet[5].toInt() and 0xFF)
        val isLast = idx == packets.lastIndex
        val chunkEnd = if (isLast) packet.size - 2 else packet.size
        reassembled.write(packet, 8, chunkEnd - 8)
      }
      assertArrayEquals("len=$len reassembled", payload, reassembled.toByteArray())
    }
  }
}
