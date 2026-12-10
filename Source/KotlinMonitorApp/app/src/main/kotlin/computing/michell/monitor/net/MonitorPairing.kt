package computing.michell.monitor.net

/* Pair and authenticate a v4 monitor endpoint (c) 2026 Michell Computing. */

import android.os.Build
import android.util.Log
import computing.michell.monitor.protocol.jsonQuote
import java.io.IOException
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

internal class PairingFailure(
  message: String, val occupied: Boolean = false, val codeRequired: Boolean = false
) : IOException(message)

internal fun monitorEndpoint(address: String, port: Int): HttpUrl? {
  val host = address.trim()
  if (host.isEmpty() || port !in 1..65535 ||
    host.any { it.isWhitespace() || it.isISOControl() || it in "/\\@?#%" }) return null
  return try {
    HttpUrl.Builder().scheme("https").host(host).port(port).build()
  } catch (error: IllegalArgumentException) {
    null
  }
}

internal suspend fun requestPairing(
  client: OkHttpClient, url: HttpUrl, code: String, clientId: String, presentedPin: () -> String
): EndpointPairing {
  val model = runCatching { Build.MODEL }.getOrNull().orEmpty()
  val body = """{"code":${jsonQuote(code)},"client_id":${jsonQuote(clientId)},"client_name":${jsonQuote(model)}}"""
  val request = Request.Builder().url(url.newBuilder().addPathSegments("v4/pair").build())
    .post(body.toRequestBody("application/json".toMediaType())).build()
  return exchange(client, request) { response, json ->
    if (response.code != 200) {
      val reason = json?.text("reason")
      if (reason == "occupied") throw PairingFailure(OccupiedMessage, occupied = true)
      throw PairingFailure(when (reason) {
        "pair_required" -> "Generate a pairing code on the desktop."
        "pair_wrong" -> "Check the pairing code displayed on the desktop."
        "pair_expired" -> "The pairing code expired. Generate a new code."
        "pair_used" -> "The pairing code was already used. Generate a new code."
        "pair_locked" -> "Pairing is locked. Generate a new code."
        "auth" -> "The desktop rejected the pairing code. Generate a new code."
        else -> "Protocol: pairing returned HTTP ${response.code}. Check that the desktop and Android app both support v4."
      }, codeRequired = reason == "pair_required" || (code.isBlank() && reason in setOf("pair_wrong", "pair_locked", "auth")))
    }
    val token = (json?.field("token") as? JsonValue.Str)?.text.orEmpty()
    val pin = (json?.field("fingerprint") as? JsonValue.Str)?.text.orEmpty().lowercase()
    if (!HexCredential.matches(token) || !HexCredential.matches(pin) || pin != presentedPin() ||
      (json?.field("host_name") as? JsonValue.Str)?.text.isNullOrBlank()) {
      throw PairingFailure("The desktop returned an invalid pairing response.")
    }
    EndpointPairing(url.host, url.port, pin, clientId, token)
  }
}

internal fun capabilitiesOf(json: JsonValue?): Set<String> {
  val values = json?.field("capabilities") as? JsonValue.Arr ?: return emptySet()
  return values.values.mapNotNull { (it as? JsonValue.Str)?.text }.filter { it.isNotEmpty() }.toSet()
}

internal data class HelloReply(val status: HelloStatus, val capabilities: Set<String> = emptySet())

internal suspend fun requestMonitorHello(client: OkHttpClient, url: HttpUrl, token: String): HelloReply {
  val request = Request.Builder().url(url.newBuilder().addPathSegments("v4/hello").build())
    .header("Authorization", "Bearer $token").build()
  return exchange(client, request) { response, json ->
    when (response.code) {
      401 -> HelloReply(HelloStatus.Unauthorized)
      200 -> {
        if (pulseCursor(json) == null || json?.field("capabilities") !is JsonValue.Arr) {
          throw PairingFailure("The desktop returned an invalid v4 hello response.")
        }
        HelloReply(HelloStatus.Accepted, capabilitiesOf(json))
      }
      else -> throw PairingFailure("Protocol: v4 hello returned HTTP ${response.code}. Check that the desktop and Android app both support v4.")
    }
  }
}

internal fun pulseCursor(json: JsonValue?): Pair<String, Long>? {
  val epoch = (json?.field("epoch") as? JsonValue.Str)?.text.orEmpty()
  val rev = (json?.field("rev") as? JsonValue.Num)?.text?.toLongOrNull() ?: return null
  return if (epoch.isNotBlank() && rev >= 0) epoch to rev else null
}

private val HexCredential = Regex("[0-9a-fA-F]{64}")

private suspend fun <T> exchange(
  client: OkHttpClient, request: Request, decode: (Response, JsonValue?) -> T
): T = suspendCancellableCoroutine { continuation ->
  val call = client.newCall(request)
  continuation.invokeOnCancellation { call.cancel() }
  call.enqueue(object : Callback {
    override fun onFailure(call: Call, e: IOException) {
      continuation.resumeWithException(e)
    }

    override fun onResponse(call: Call, response: Response) {
      val result = runCatching {
        response.use {
          runCatching {
            if (Log.isLoggable("RemoteMonitor", Log.DEBUG)) {
              Log.d("RemoteMonitor", "${request.url.encodedPath}: TLS established, HTTP ${it.code}")
            }
          }
          val body = it.peekBody(16_385).string()
          decode(it, if (body.length <= 16_384) parseJson(body) else null)
        }
      }
      continuation.resumeWith(result)
    }
  })
}
