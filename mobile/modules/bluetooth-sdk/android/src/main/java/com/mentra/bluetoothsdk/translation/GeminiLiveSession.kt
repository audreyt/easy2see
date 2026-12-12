package com.mentra.bluetoothsdk.translation

import java.util.concurrent.ScheduledFuture
import kotlin.math.pow
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import org.json.JSONException
import org.json.JSONObject

/** Serial-queue-owned WebSocket lifecycle, including make-before-break rotation. */
internal class GeminiLiveSession(
  private val queue: GeminiSerialQueue,
  private val sockets: WebSocket.Factory,
  private val log: (String) -> Unit = {},
  private val onEvent: (Map<String, Any>) -> Unit,
) {
  var onFallback: (Boolean) -> Unit = {}
  /** The server refused this key or setup; reconnecting cannot help, so the session stops. */
  var onRejected: () -> Unit = {}
  var onRotation: (String?, String?) -> Unit = { _, _ -> }
  var onReady: () -> Unit = {}
  var spokenOutput: GeminiSpokenOutput? = null
  var ready = false
    private set
  var resumeHandle: String? = null
    private set
  val rotating get() = standby != null
  var online = true
    private set
  private var active: WebSocket? = null
  private var standby: WebSocket? = null
  private var running = false
  private var generation = 0
  private var target = "en-US"
  private var key = ""
  private var fallback = false
  private var attempt = 0
  private var reconnect: ScheduledFuture<*>? = null
  private var fallbackDelay: ScheduledFuture<*>? = null
  private var buffer = byteArrayOf()
  private var accumulator = GeminiTurnAccumulator(target)

  fun start(target: String, key: String) {
    stop()
    this.target = target
    this.key = key
    accumulator = GeminiTurnAccumulator(target)
    running = true
    connect()
  }

  fun stop() {
    spokenOutput?.flush()
    generation++
    running = false
    reconnect?.cancel(false); reconnect = null
    fallbackDelay?.cancel(false); fallbackDelay = null
    active?.cancel(); active = null
    standby?.cancel(); standby = null
    ready = false
    buffer = byteArrayOf()
    resumeHandle = null
    key = ""
    attempt = 0
    setFallback(false)
  }

  fun networkChanged(satisfied: Boolean) {
    val wasOnline = online
    online = satisfied
    if (!running) return
    if (!satisfied) {
      spokenOutput?.flush()
      setFallback(true)
    } else if (!wasOnline) {
      attempt = 0
      reconnect?.cancel(false); reconnect = null
      if (!ready) connect()
    }
  }

  private fun setFallback(enabled: Boolean) {
    if (fallback == enabled) return
    fallback = enabled
    onFallback(enabled)
  }

  private fun connect() {
    if (!running) return
    active?.cancel()
    standby?.cancel(); standby = null
    ready = false
    active = openSocket()
    val gen = generation
    fallbackDelay?.cancel(false)
    fallbackDelay = queue.after(3000) {
      if (running && generation == gen && !ready) setFallback(true)
    }
  }

  private fun openSocket(): WebSocket {
    val gen = generation
    val request = Request.Builder().url(GeminiTranslationConfig.liveEndpointHost)
      .header("x-goog-api-key", key).build()
    return sockets.newWebSocket(request, object : WebSocketListener() {
      override fun onOpen(webSocket: WebSocket, response: Response) = queue.dispatch {
        if (!owns(webSocket, gen)) return@dispatch
        log("GeminiLive: WS open target=$target standby=${webSocket === standby} resuming=${!resumeHandle.isNullOrEmpty()}")
        if (!webSocket.send(GeminiWireProtocol.setup(target, resumeHandle))) failure(webSocket)
      }
      override fun onMessage(webSocket: WebSocket, text: String) = queue.dispatch {
        if (owns(webSocket, gen)) message(text, webSocket === standby)
      }
      override fun onMessage(webSocket: WebSocket, bytes: ByteString) = onMessage(webSocket, bytes.utf8())
      override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
        val code = response?.code
        val statusMsg = response?.message
        val bodySnippet = if (code != null) {
          try { response.peekBody(512).string() } catch (_: Throwable) { null }
        } else null
        queue.dispatch {
          if (!owns(webSocket, gen)) return@dispatch
          val detail = sanitize(bodySnippet?.takeIf(String::isNotBlank) ?: statusMsg)
          log("GeminiLive: WS failure http=${code ?: "none"} err=${t.javaClass.simpleName} detail=$detail")
          if (code in REJECTED_HTTP) reject("http=$code") else failure(webSocket)
        }
      }
      override fun onClosing(webSocket: WebSocket, code: Int, reason: String) = queue.dispatch {
        if (!owns(webSocket, gen)) return@dispatch
        log("GeminiLive: WS closing code=$code reason=${sanitize(reason)}")
        webSocket.close(code, null)
        // 1007/1008 before setupComplete on a fresh active socket means the server refused the key,
        // model, or setup payload. Once ready, 1008 is normal (e.g. 2-minute inactivity timeout);
        // clear any stale resume handle and reconnect cleanly instead of stopping translation.
        val isFreshActivePreSetup = webSocket === active && !ready && resumeHandle.isNullOrEmpty()
        if (code in REJECTED_CLOSE && isFreshActivePreSetup) {
          reject("close=$code")
        } else {
          if (code in REJECTED_CLOSE) resumeHandle = null
          failure(webSocket)
        }
      }
      override fun onClosed(webSocket: WebSocket, code: Int, reason: String) = queue.dispatch {
        if (!owns(webSocket, gen)) return@dispatch
        log("GeminiLive: WS closed code=$code reason=${sanitize(reason)}")
        failure(webSocket)
      }
    })
  }

  private fun reject(why: String) {
    log("GeminiLive: WS rejected ($why) — stopping retries")
    stop()
    onRejected()
  }

  /** Keep server error diagnostics single-line, bounded, and guaranteed free of API key bytes. */
  private fun sanitize(raw: String?): String {
    if (raw.isNullOrBlank()) return ""
    val redacted = if (key.isNotEmpty()) raw.replace(key, "[redacted]") else raw
    return redacted.replace(Regex("\\s+"), " ").trim().take(400)
  }

  private fun owns(socket: WebSocket, gen: Int) =
    running && generation == gen && (socket === active || socket === standby)

  fun acceptAudio(pcm: ByteArray) {
    if (!running || !ready) return
    val socket = active ?: return
    buffer += pcm
    while (buffer.size >= 3200) {
      val chunk = buffer.copyOfRange(0, 3200)
      buffer = buffer.copyOfRange(3200, buffer.size)
      if (!socket.send(GeminiWireProtocol.audio(chunk))) { failure(socket); return }
    }
  }

  fun flush() {
    if (!running || !ready) return
    val socket = active ?: return
    if (buffer.isNotEmpty()) {
      val tail = buffer
      buffer = byteArrayOf()
      if (!socket.send(GeminiWireProtocol.audio(tail))) { failure(socket); return }
    }
    socket.send(GeminiWireProtocol.audioStreamEnd)
  }

  fun message(text: String, fromStandby: Boolean = false) {
    if (!running) return
    val obj = try { JSONObject(text) } catch (_: JSONException) { return }
    if (obj.has("setupComplete")) {
      if (fromStandby) {
        val promoted = standby ?: return
        spokenOutput?.flush()
        val old = active
        active = promoted
        standby = null
        old?.cancel()
      }
      ready = true
      attempt = 0
      fallbackDelay?.cancel(false); fallbackDelay = null
      setFallback(false)
      log("GeminiLive: WS setupComplete target=$target standby=$fromStandby")
      onReady()
      return
    }
    obj.optJSONObject("sessionResumptionUpdate")?.let {
      if (it.opt("resumable") == true) {
        (it.opt("newHandle") as? String)?.takeIf(String::isNotEmpty)?.let { handle -> resumeHandle = handle }
      }
    }
    if (obj.has("goAway")) {
      if (fromStandby) return
      accumulator.completeTurn()?.let { onEvent(it.toEventDictionary()) }
      onRotation(obj.optJSONObject("goAway")?.opt("timeLeft") as? String, resumeHandle)
      if (online) { if (standby == null) standby = openSocket() } else disconnect(true)
      return
    }
    if (fromStandby) return
    val content = obj.optJSONObject("serverContent") ?: return
    val interrupted = content.opt("interrupted") == true
    if (interrupted) spokenOutput?.flush()
    content.optJSONObject("inputTranscription")?.let {
      accumulator.appendInput(it.opt("text") as? String ?: "", it.opt("languageCode") as? String)
        ?.let { emission -> onEvent(emission.toEventDictionary()) }
    }
    content.optJSONObject("outputTranscription")?.let {
      accumulator.appendOutput(it.opt("text") as? String ?: "").forEach { emission ->
        onEvent(emission.toEventDictionary())
      }
    }
    if (content.opt("turnComplete") == true || interrupted) {
      accumulator.completeTurn()?.let { onEvent(it.toEventDictionary()) }
    }
    // turnComplete may contain the last samples; only an interruption discards them.
    if (ready && online && !interrupted) spokenOutput?.offer(content)
  }

  private fun failure(socket: WebSocket) {
    if (socket === standby) {
      standby = null
      socket.cancel()
      if (active == null) disconnect()
    } else if (socket === active) {
      if (standby != null) {
        spokenOutput?.flush()
        ready = false
        active = null
        socket.cancel()
        accumulator.completeTurn()?.let { onEvent(it.toEventDictionary()) }
      } else disconnect()
    }
  }

  private fun disconnect(immediate: Boolean = false) {
    spokenOutput?.flush()
    ready = false
    active?.cancel(); active = null
    accumulator.completeTurn()?.let { onEvent(it.toEventDictionary()) }
    attempt++
    if (!online || attempt >= 2) setFallback(true)
    reconnect?.cancel(false)
    val delay = if (immediate) 100L else (500.0 * 2.0.pow((attempt - 1).coerceAtMost(5))).toLong().coerceAtMost(10000)
    val gen = generation
    reconnect = queue.after(delay) {
      if (running && generation == gen) {
        reconnect = null
        if (online) connect()
      }
    }
  }

  private companion object {
    /** Handshake refused: bad request, bad key, or no access to the model. */
    val REJECTED_HTTP = setOf(400, 401, 403)
    /** 1007 invalid payload (e.g. "API key not valid"), 1008 policy violation. */
    val REJECTED_CLOSE = setOf(1007, 1008)
  }
}
