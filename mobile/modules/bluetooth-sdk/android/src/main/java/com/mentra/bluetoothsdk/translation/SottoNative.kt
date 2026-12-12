package com.mentra.bluetoothsdk.translation

import androidx.annotation.Keep

internal interface SottoBindings {
  fun open(path: String): Long
  fun translate(handle: Long, prompt: String): String
  fun close(handle: Long)
}

@Keep
internal object SottoNative : SottoBindings {
  init {
    System.loadLibrary("sotto")
  }

  external override fun open(path: String): Long
  external override fun translate(handle: Long, prompt: String): String
  external override fun close(handle: Long)
}
