package com.mentra.bluetoothsdk.translation

import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** Owns all session state, including messages from OkHttp and ConnectivityManager. */
internal class GeminiSerialQueue : AutoCloseable {
  private var thread: Thread? = null
  private val executor = ScheduledThreadPoolExecutor(1) { action ->
    Thread(action, "gemini-translate").apply { isDaemon = true; thread = this }
  }.apply { removeOnCancelPolicy = true }

  fun <T> sync(action: () -> T): T =
    if (Thread.currentThread() === thread) action() else executor.submit<T> { action() }.get()

  @Synchronized fun dispatch(action: () -> Unit) {
    if (!executor.isShutdown) {
      try { executor.execute(action) } catch (_: RejectedExecutionException) {}
    }
  }

  fun after(milliseconds: Long, action: () -> Unit) =
    executor.schedule(action, milliseconds, TimeUnit.MILLISECONDS)

  @Synchronized override fun close() { executor.shutdownNow() }
}
