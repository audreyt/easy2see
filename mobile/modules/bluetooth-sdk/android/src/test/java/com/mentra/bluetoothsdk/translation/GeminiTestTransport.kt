package com.mentra.bluetoothsdk.translation

import java.io.IOException
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import okio.Timeout

/** Wire-boundary fake: production builds and parses every request and response. */
internal class GeminiTestTransport : WebSocket.Factory, Call.Factory {
  val sockets = mutableListOf<Socket>()
  val calls = mutableListOf<RestCall>()
  val transport get() = GeminiTranslationTransport(this, this)

  override fun newWebSocket(request: Request, listener: WebSocketListener): WebSocket =
    Socket(request, listener).also { sockets.add(it) }
  override fun newCall(request: Request): Call = RestCall(request).also { calls.add(it) }

  class Socket(private val request: Request, val listener: WebSocketListener) : WebSocket {
    val sent = mutableListOf<String>()
    var canceled = false
    override fun request() = request
    override fun queueSize() = 0L
    override fun send(text: String): Boolean { sent.add(text); return true }
    override fun send(bytes: ByteString): Boolean = error("Protocol must send text frames")
    override fun close(code: Int, reason: String?): Boolean { canceled = true; return true }
    override fun cancel() { canceled = true }
    fun open() { listener.onOpen(this, response(request, "")) }
    fun fail() { listener.onFailure(this, IOException("Synthetic connection failure"), null) }
    fun receive(text: String) { listener.onMessage(this, text) }
    fun closing(code: Int, reason: String = "") { listener.onClosing(this, code, reason) }
    fun refuse(status: Int, body: String = "") {
      listener.onFailure(this, IOException("Synthetic handshake refusal"), response(request, body, status))
    }
  }

  class RestCall(private val request: Request) : Call {
    private var callback: Callback? = null
    private var canceled = false
    private val timeout = Timeout()
    override fun request() = request
    override fun execute(): Response = error("Production must enqueue REST requests")
    override fun enqueue(responseCallback: Callback) { callback = responseCallback }
    override fun cancel() { canceled = true }
    override fun isExecuted() = callback != null
    override fun isCanceled() = canceled
    override fun timeout() = timeout
    override fun clone(): Call = RestCall(request)
    fun respond(json: String, status: Int = 200) {
      requireNotNull(callback).onResponse(this, response(request, json, status))
    }
    fun fail() { requireNotNull(callback).onFailure(this, IOException("Synthetic REST failure")) }
  }

  companion object {
    private fun response(request: Request, body: String, status: Int = 200) =
      Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(status)
        .message("test").body(body.toResponseBody()).build()
  }
}
