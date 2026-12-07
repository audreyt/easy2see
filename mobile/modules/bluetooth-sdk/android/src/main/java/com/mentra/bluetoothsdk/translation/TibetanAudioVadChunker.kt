package com.mentra.bluetoothsdk.translation

import kotlin.math.sqrt

/** Energy VAD with pre-roll, silence completion, and overlapping hard phrase limits. */
class TibetanAudioVadChunker(
  val onsetRmsThreshold: Double = 380.0,
  preRollFrames: Int = 2,
  trailingSilenceFrames: Int = 5,
  minVoicedFrames: Int = 5,
  maxChunkFrames: Int = 45,
  overlapFrames: Int = 3,
) {
  val preRollFrames = preRollFrames.coerceAtLeast(0)
  val trailingSilenceFrames = trailingSilenceFrames.coerceAtLeast(1)
  val minVoicedFrames = minVoicedFrames.coerceAtLeast(1)
  val maxChunkFrames = maxChunkFrames.coerceAtLeast(minVoicedFrames + 1)
  val overlapFrames = overlapFrames.coerceIn(0, maxChunkFrames / 2)
  private var pending = byteArrayOf()
  private val preRoll = ArrayDeque<ByteArray>()
  private val frames = mutableListOf<ByteArray>()
  private var inSpeech = false
  private var voicedCount = 0
  private var silentTail = 0

  companion object {
    const val sampleRate = 16000
    const val frameSamples = 1600
    const val frameBytes = 3200
    fun computeRms(pcm16le: ByteArray): Double {
      if (pcm16le.size < 2) return 0.0
      var sum = 0.0
      for (i in 0 until pcm16le.size / 2) {
        val sample = ((pcm16le[i * 2].toInt() and 255) or
          (pcm16le[i * 2 + 1].toInt() shl 8)).toShort().toDouble()
        sum += sample * sample
      }
      return sqrt(sum / (pcm16le.size / 2))
    }
  }

  fun append(pcm16le: ByteArray): List<ByteArray> {
    if (pcm16le.isEmpty()) return emptyList()
    val bytes = pending + pcm16le
    val emitted = mutableListOf<ByteArray>()
    var offset = 0
    while (offset + frameBytes <= bytes.size) {
      processFrame(bytes.copyOfRange(offset, offset + frameBytes))?.let(emitted::add)
      offset += frameBytes
    }
    pending = bytes.copyOfRange(offset, bytes.size)
    return emitted
  }

  fun flush(): ByteArray? {
    val result = if (inSpeech && voicedCount >= minVoicedFrames && frames.isNotEmpty()) joinFrames() else null
    resetState()
    return result
  }

  fun resetState() {
    pending = byteArrayOf()
    preRoll.clear()
    frames.clear()
    inSpeech = false
    voicedCount = 0
    silentTail = 0
  }

  private fun joinFrames(): ByteArray {
    val result = ByteArray(frames.size * frameBytes)
    frames.forEachIndexed { index, frame -> frame.copyInto(result, index * frameBytes) }
    return result
  }

  private fun processFrame(frame: ByteArray): ByteArray? {
    val voiced = computeRms(frame) >= onsetRmsThreshold
    if (!inSpeech) {
      if (voiced) {
        inSpeech = true
        frames.addAll(preRoll)
        frames.add(frame)
        preRoll.clear()
        voicedCount = 1
        silentTail = 0
      } else if (preRollFrames > 0) {
        preRoll.addLast(frame)
        while (preRoll.size > preRollFrames) preRoll.removeFirst()
      }
      return null
    }
    frames.add(frame)
    if (voiced) { voicedCount++; silentTail = 0 } else silentTail++
    if (silentTail >= trailingSilenceFrames) {
      val result = if (voicedCount >= minVoicedFrames) joinFrames() else null
      inSpeech = false
      frames.clear()
      voicedCount = 0
      silentTail = 0
      return result
    }
    if (frames.size >= maxChunkFrames) {
      val result = if (voicedCount >= minVoicedFrames) joinFrames() else null
      val tail = frames.takeLast(overlapFrames)
      frames.clear()
      frames.addAll(tail)
      voicedCount = tail.count { computeRms(it) >= onsetRmsThreshold }
      silentTail = 0
      return result
    }
    return null
  }
}
