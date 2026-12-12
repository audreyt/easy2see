package com.mentra.bluetoothsdk.translation

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRouting
import android.media.AudioTrack
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import java.nio.ByteBuffer

/** Observe the user's media route; never request a route change or use communication/SCO. */
internal class GeminiAudioTrack private constructor(
  private val context: Context,
  private val track: AudioTrack,
  onRouteChanged: () -> Unit,
) : GeminiPcmTrack {
  private val listener = AudioRouting.OnRoutingChangedListener { onRouteChanged() }
  private val noisy = object : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
      // Android can announce unplugging before it actually switches to the speaker.
      losingRoute = true
      onRouteChanged()
    }
  }
  @Volatile private var losingRoute = false
  private var registered = false

  companion object {
    private val attributes = AudioAttributes.Builder()
      .setUsage(AudioAttributes.USAGE_MEDIA)
      .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
      .build()

    private fun AudioDeviceInfo.matches(glasses: GeminiGlasses) =
      isSink && glasses.matches(type, address, productName.toString())

    fun open(context: Context, glasses: GeminiGlasses, changed: () -> Unit): GeminiPcmTrack? {
      val manager = context.getSystemService(AudioManager::class.java) ?: return null
      if (Build.VERSION.SDK_INT >= 33) {
        val route = manager.getAudioDevicesForAttributes(attributes).singleOrNull()
        if (route?.matches(glasses) != true) return null
      } else if (manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).none { it.matches(glasses) }) {
        return null
      }
      val track = AudioTrack.Builder()
        .setAudioAttributes(attributes)
        .setAudioFormat(AudioFormat.Builder()
          .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
          .setSampleRate(GeminiWireProtocol.outputRate)
          .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
          .build())
        .setTransferMode(AudioTrack.MODE_STREAM)
        .build()
      val output = GeminiAudioTrack(context, track, changed)
      try {
        ContextCompat.registerReceiver(context, output.noisy,
          IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY), ContextCompat.RECEIVER_NOT_EXPORTED)
        output.registered = true
        track.addOnRoutingChangedListener(output.listener, Handler(Looper.getMainLooper()))
        // The actual route is only observable while playing. Start empty; no PCM
        // enters the track until isRoutedTo confirms the sole output.
        track.play()
        return output
      } catch (failure: RuntimeException) {
        output.close()
        throw failure
      }
    }
  }

  override fun isRoutedTo(glasses: GeminiGlasses): Boolean {
    if (losingRoute) return false
    val route = if (Build.VERSION.SDK_INT >= 36) track.routedDevices.singleOrNull() else track.routedDevice
    return route?.matches(glasses) == true
  }

  override fun write(pcm: ByteBuffer): Int =
    track.write(pcm, pcm.remaining(), AudioTrack.WRITE_NON_BLOCKING)

  override fun close() {
    try {
      track.removeOnRoutingChangedListener(listener)
      if (track.playState == AudioTrack.PLAYSTATE_PLAYING) track.pause()
      track.flush()
    } catch (_: IllegalStateException) {
      // A dead track still needs release.
    } finally {
      track.release()
      if (registered) context.unregisterReceiver(noisy)
    }
  }
}
