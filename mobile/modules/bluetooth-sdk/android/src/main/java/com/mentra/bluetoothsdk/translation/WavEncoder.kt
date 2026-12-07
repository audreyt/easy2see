package com.mentra.bluetoothsdk.translation

import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Canonical 44-byte RIFF header for mono PCM16 speech. */
object WavEncoder {
  fun encodePcm16Mono16k(pcm: ByteArray, sampleRate: Int = 16000): ByteArray =
    ByteBuffer.allocate(44 + pcm.size).order(ByteOrder.LITTLE_ENDIAN).apply {
      put("RIFF".toByteArray(Charsets.US_ASCII)); putInt(36 + pcm.size)
      put("WAVEfmt ".toByteArray(Charsets.US_ASCII)); putInt(16)
      putShort(1); putShort(1); putInt(sampleRate); putInt(sampleRate * 2)
      putShort(2); putShort(16); put("data".toByteArray(Charsets.US_ASCII))
      putInt(pcm.size); put(pcm)
    }.array()
}
