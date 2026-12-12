package com.mentra.bluetoothsdk.translation

import android.content.Context
import java.io.IOException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import okhttp3.Call
import okhttp3.Callback
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.WebSocket
import org.json.JSONObject

/** Transport factories allow deterministic offline testing without changing endpoint bytes. */
data class GeminiTranslationTransport(val sockets: WebSocket.Factory, val calls: Call.Factory) {
  companion object {
    private val http = OkHttpClient.Builder().connectTimeout(20, TimeUnit.SECONDS)
      .readTimeout(20, TimeUnit.SECONDS).writeTimeout(20, TimeUnit.SECONDS)
      .callTimeout(60, TimeUnit.SECONDS).build()
    val default = GeminiTranslationTransport(http, http)
  }
}

/**
 * 16 kHz mono PCM16 translation. All operations and callbacks are serialized on a native
 * executor. Supply an application Context on device for encrypted credentials and reachability.
 * shutdown permits reconfiguration; close also releases the executor.
 */
class GeminiLiveTranslateClient(
  context: Context? = null,
  private val keyStore: GeminiApiKeyStore = context?.let(GeminiApiKeyStore::shared) ?: GeminiApiKeyStore(),
  private val transport: GeminiTranslationTransport = GeminiTranslationTransport.default,
  private val log: (String) -> Unit = {},
) : AutoCloseable {
  @Volatile var onEvent: ((Map<String, Any>) -> Unit)? = null
  @Volatile var onFallbackStateChanged: ((Boolean) -> Unit)? = null
  /** The server refused the key or setup; the session has stopped and will not retry. */
  @Volatile var onRejected: (() -> Unit)? = null
  @Volatile var onProactiveGoAwayReconnect: ((String?, String?) -> Unit)? = null
  @Volatile var onWebSocketReady: (() -> Unit)? = null
  private val queue = GeminiSerialQueue()
  private val reachability = context?.let { GeminiNetworkReachability(it.applicationContext) }
  private val live = GeminiLiveSession(queue, transport.sockets, log) { onEvent?.invoke(it) }.apply {
    onFallback = { enabled ->
      fallback = enabled
      onFallbackStateChanged?.invoke(enabled)
    }
    onRotation = { time, handle -> onProactiveGoAwayReconnect?.invoke(time, handle) }
    onReady = { onWebSocketReady?.invoke() }
    onRejected = { this@GeminiLiveTranslateClient.onRejected?.invoke() }
  }
  internal var spokenOutput: GeminiSpokenOutput?
    get() = live.spokenOutput
    set(value) { live.spokenOutput = value }

  private var active = false
  private var fallback = false
  private var engine = TranslationEngineMode.AUTO
  private var target = "en-US"
  private var apiKey = ""
  private var generation = 0
  private val vad = TibetanAudioVadChunker()
  private var restSeq = 0
  private val restOrdered = OrderedResultBuffer<Map<String, Any>>()
  private val restCalls = mutableMapOf<Int, Call>()
  private val restWaiters = mutableListOf<CompletableFuture<Unit>>()

  val isActive get() = queue.sync { active }
  val isUsingFallback get() = queue.sync { fallback }
  val isWebSocketReady get() = queue.sync { live.ready }
  val storedResumeHandle get() = queue.sync { live.resumeHandle }
  val isProactiveRotationInFlight get() = queue.sync { live.rotating }
  val activeEngine get() = queue.sync { engine }
  val subscribedTarget get() = queue.sync { target }

  fun configure(
    engine: TranslationEngineMode, pairs: List<Map<String, String>>, apiKeyOverride: String? = null,
  ): Boolean = queue.sync {
    stop()
    val key = GeminiTranslationConfig.sanitizedApiKey(apiKeyOverride) ?: keyStore.resolveKey()
      ?: return@sync false
    val firstTarget = pairs.firstNotNullOfOrNull { it["target"]?.takeIf(String::isNotEmpty) }
      ?: return@sync false
    if (engine == TranslationEngineMode.LOCAL) return@sync false
    this.engine = engine
    target = firstTarget
    apiKey = key
    active = true
    restSeq = 0
    log("GeminiLive: configure engine=${engine.wireValue} target=$firstTarget keyLen=${key.length}")
    val gen = generation
    reachability?.let { network ->
      network.onChanged = { online ->
        queue.dispatch { if (active && generation == gen) live.networkChanged(online) }
      }
      network.start()
      live.networkChanged(network.isOnline)
    }
    when (engine) {
      TranslationEngineMode.AUTO -> {
        live.start(firstTarget, key)
        reachability?.let { live.networkChanged(it.isOnline) }
      }
      TranslationEngineMode.TIBETAN_IN -> Unit
      TranslationEngineMode.LOCAL -> Unit
    }
    true
  }

  /** Non-blocking copy-and-enqueue so audio capture threads are never blocked or interrupted here. */
  fun acceptAudio(pcm16le: ByteArray) {
    if (pcm16le.isEmpty()) return
    val copy = pcm16le.copyOf()
    queue.dispatch {
      if (!active) return@dispatch
      when (engine) {
        TranslationEngineMode.AUTO -> live.acceptAudio(copy)
        TranslationEngineMode.TIBETAN_IN -> vad.append(copy).forEach(::enqueueRest)
        TranslationEngineMode.LOCAL -> Unit
      }
    }
  }

  fun flushPendingAudio() = queue.sync {
    if (!active) return@sync
    when (engine) {
      TranslationEngineMode.AUTO -> live.flush()
      TranslationEngineMode.TIBETAN_IN -> vad.flush()?.let(::enqueueRest)
      TranslationEngineMode.LOCAL -> Unit
    }
  }

  fun shutdown() = queue.sync { stop() }

  private fun stop() {
    generation++
    active = false
    reachability?.close()
    live.stop()
    restCalls.values.forEach(Call::cancel)
    restCalls.clear()
    restWaiters.forEach { it.complete(Unit) }
    restWaiters.clear()
    restOrdered.reset()
    vad.resetState()
    apiKey = ""
  }

  /** Same message path as OkHttp; no external connection is required with injected factories. */
  fun injectServerMessageForTesting(jsonObject: JSONObject, fromStandby: Boolean = false) = queue.sync {
    live.message(jsonObject.toString(), fromStandby)
  }

  /** Completes from response callbacks, without polling, once the current session drains. */
  fun waitForInFlightRestRequests(): CompletableFuture<Unit> = queue.sync {
    CompletableFuture<Unit>().also {
      if (restCalls.isEmpty()) it.complete(Unit) else restWaiters.add(it)
    }
  }

  private fun enqueueRest(pcm: ByteArray) {
    if (!active || engine != TranslationEngineMode.TIBETAN_IN || restCalls.size >= 3) return
    restSeq++
    val seq = restSeq
    val gen = generation
    val requestTarget = target
    val body = GeminiWireProtocol.restBody(WavEncoder.encodePcm16Mono16k(pcm), requestTarget)
    val request = Request.Builder()
      .url("${GeminiTranslationConfig.restEndpointBase}/${GeminiTranslationConfig.tibetanRestModel}:generateContent")
      .header("x-goog-api-key", apiKey)
      .post(body.toRequestBody("application/json".toMediaType())).build()
    val call = transport.calls.newCall(request)
    call.timeout().timeout(18, TimeUnit.SECONDS)
    restCalls[seq] = call
    call.enqueue(object : Callback {
      override fun onFailure(call: Call, e: IOException) {
        log("GeminiLive: REST tibetan_in failure err=${e.javaClass.simpleName}")
        complete(null)
      }
      override fun onResponse(call: Call, response: Response) {
        val result = try {
          response.use {
            if (it.isSuccessful) it.body?.string()?.let(GeminiWireProtocol::parseRest)
              ?.let { parsed -> GeminiWireProtocol.restEvent(parsed, requestTarget, seq) }
            else {
              log("GeminiLive: REST tibetan_in http=${it.code}")
              null
            }
          }
        } catch (_: IOException) { null }
        complete(result)
      }
      private fun complete(event: Map<String, Any>?) = queue.dispatch {
        if (!active || generation != gen) return@dispatch
        restCalls.remove(seq)
        restOrdered.complete(seq, event).forEach { onEvent?.invoke(it) }
        if (restCalls.isEmpty()) {
          restWaiters.forEach { it.complete(Unit) }
          restWaiters.clear()
        }
      }
    })
  }

  override fun close() { shutdown(); queue.close() }

  companion object {
    fun parseTibetanRestResponse(data: ByteArray): Pair<String, String>? =
      GeminiWireProtocol.parseRest(String(data, Charsets.UTF_8))?.let { it.bo to it.translation }
  }
}
