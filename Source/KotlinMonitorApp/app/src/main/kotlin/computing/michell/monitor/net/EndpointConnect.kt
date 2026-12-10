package computing.michell.monitor.net

/* One configured endpoint: resume, pair, or stay disconnected (c) 2026 Michell Computing.

   A saved token is reused until hello returns 401. A failed token write does
   not start the pulse, so the link is not Connected. An empty pin trusts the
   endpoint. A malformed pin is refused before a socket is opened. */

import java.io.IOException
import java.security.cert.CertificateException
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.SSLException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl

internal sealed class ConnectResult {
  /** Hello succeeded. Connected is still withheld until the first valid pulse. */
  data class Ready(
    val pairing: EndpointPairing, val http: MonitorHttp, val url: HttpUrl, val capabilities: Set<String>, val claimed: Boolean
  ) : ConnectResult()
  data class Occupied(val message: String) : ConnectResult()
  data class CodeRequired(val message: String) : ConnectResult()
  data class PinRejected(val presented: String) : ConnectResult()
  data class Stopped(val message: String, val pinError: String? = null) : ConnectResult()
}

internal enum class HelloStatus { Accepted, Unauthorized }

/**
 * Claim or resume the single endpoint. [code] null means resume only: do not
 * pair when no token is saved. [applyPin] writes the settings pin; a resume
 * that does not edit settings leaves a saved pin in place.
 */
internal suspend fun connectEndpoint(
  store: PairingStore,
  address: String,
  port: Int,
  code: String?,
  settingsPin: String,
  confirmedPin: String,
  applyPin: Boolean,
  expiredToken: String? = null,
  openHttp: (PinSource, (String) -> Unit) -> MonitorHttp
): ConnectResult {
  val url = monitorEndpoint(address, port)
    ?: return ConnectResult.Stopped("Enter a host address and a port from 1 to 65535.")
  val editedPin = confirmedPin.ifEmpty { settingsPin }
  try {
    refuseMalformedPin(editedPin)
  } catch (error: PinMalformedException) {
    return ConnectResult.Stopped(error.message ?: MalformedPinMessage, MalformedPinName)
  }
  var credentials = try {
    store.lookup(url.host, url.port)
  } catch (error: Exception) {
    return ConnectResult.Stopped("Could not read the saved pairing.")
  }
  if (applyPin && confirmedPin.isEmpty()) {
    credentials = credentials.copy(address = url.host, port = url.port, pin = settingsPin)
    if (!writePairing(store, credentials)) return storeFailure()
  }
  if (expiredToken != null && credentials.token == expiredToken) {
    credentials = credentials.copy(token = "")
    if (!writePairing(store, credentials)) return storeFailure()
  }
  if (credentials.token.isEmpty() && code == null && confirmedPin.isEmpty()) return ConnectResult.Stopped("")
  val pin = AtomicReference(confirmedPin.ifEmpty { credentials.pin })
  val presented = AtomicReference("")
  val http = openHttp(PinSource { host, hostPort ->
    if (host == url.host && hostPort == url.port) pin.get() else "invalid"
  }) { presented.set(it) }
  var handedOff = false

  try {
    if (credentials.token.isNotEmpty() && confirmedPin.isEmpty()) {
      val known = requestMonitorHello(http.commands, url, credentials.token)
      if (known.status == HelloStatus.Accepted) {
        handedOff = true
        return ConnectResult.Ready(credentials, http, url, known.capabilities, claimed = false)
      }
      credentials = credentials.copy(token = "")
      if (!writePairing(store, credentials)) return storeFailure()
    }
    if (code == null && confirmedPin.isEmpty()) return ConnectResult.Stopped("")
    val clientId = try {
      store.clientIdentity(credentials.clientId)
    } catch (error: Exception) {
      return ConnectResult.Stopped("Could not save this phone’s pairing identity. Check storage and try again.")
    }
    val paired = requestPairing(http.commands, url, code.orEmpty(), clientId, presented::get)
    if (!writePairing(store, paired)) return storeFailure()
    pin.set(paired.pin)
    val known = requestMonitorHello(http.commands, url, paired.token)
    if (known.status == HelloStatus.Unauthorized) {
      val cleared = paired.copy(token = "")
      if (!writePairing(store, cleared)) return storeFailure()
      return ConnectResult.Stopped("The desktop rejected the new pairing. Try Connect again.")
    }
    handedOff = true
    return ConnectResult.Ready(paired, http, url, known.capabilities, claimed = true)
  } catch (error: PairingFailure) {
    if (error.occupied) return ConnectResult.Occupied(error.message ?: OccupiedMessage)
    val message = error.message ?: "The desktop could not pair."
    return if (error.codeRequired) ConnectResult.CodeRequired(message) else ConnectResult.Stopped(message)
  } catch (error: Exception) {
    return failureOf(error)
  } finally {
    if (!handedOff) withContext(Dispatchers.IO + NonCancellable) { http.close() }
  }
}

/** A radio is not required. The session and a unit test call [changed]. */
internal class RetryWake {
  private var onChange: (() -> Unit)? = null

  @Synchronized
  fun listen(onChange: () -> Unit): AutoCloseable {
    this.onChange = onChange
    return AutoCloseable {
      synchronized(this) {
        if (this.onChange === onChange) this.onChange = null
      }
    }
  }

  @Synchronized
  fun changed() {
    onChange?.invoke()
  }
}

private fun writePairing(store: PairingStore, pairing: EndpointPairing): Boolean {
  return try {
    store.save(pairing)
    true
  } catch (error: Exception) {
    false
  }
}

private fun storeFailure() =
  ConnectResult.Stopped("Could not save the pairing on this phone. Check storage before trying again.")

private fun failureOf(error: Exception): ConnectResult {
  if (error is kotlin.coroutines.cancellation.CancellationException) throw error
  val presented = mismatchFingerprint(error)
  if (presented != null) return ConnectResult.PinRejected(presented)
  val named = namedPinError(error)
  if (named == MalformedPinName) return ConnectResult.Stopped(error.message ?: MalformedPinMessage, named)
  if (named == PinMismatchName) return ConnectResult.Stopped(error.message ?: PinMismatchMessage, named)
  if (error is PairingFailure) return ConnectResult.Stopped(error.message ?: "")
  val tls = generateSequence(error as Throwable) { it.cause }.any { it is SSLException || it is CertificateException }
  val message = when {
    tls -> "TLS: the desktop certificate or secure connection could not be verified."
    error is IOException ->
      "Network: could not connect to or read from the desktop. Check the address, port, and Remote Monitor."
    else -> "Could not start the monitor session. Try Connect again."
  }
  return ConnectResult.Stopped(message)
}
