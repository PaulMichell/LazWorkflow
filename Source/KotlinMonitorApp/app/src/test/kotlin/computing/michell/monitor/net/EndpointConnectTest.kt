package computing.michell.monitor.net

/* One endpoint against a local TLS server. No radio and no device.
   (c) 2026 Michell Computing. */

import java.io.IOException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import javax.net.SocketFactory
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.tls.HandshakeCertificates
import okhttp3.tls.HeldCertificate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class EndpointConnectTest {
  @Test
  fun aSavedTokenResumesWithoutPairing() = runBlocking {
    withTls { server, pin ->
      val store = PairingStore(MemoryPairingMap())
      store.save(EndpointPairing(server.url("/").host, server.port, pin, "phone", OldToken))
      server.enqueue(hello(200))
      val opened = AtomicInteger()
      val result = connectEndpoint(store, server.url("/").host, server.port, code = null, settingsPin = "",
        confirmedPin = "", applyPin = false, occupiedUntil = 0L, now = 1_000L) { pins, presented ->
        opened.incrementAndGet()
        MonitorHttp(pins, SocketFactory.getDefault(), presented)
      }
      assertTrue(result.toString(), result is ConnectResult.Ready)
      assertEquals(0, server.takeRequest(1, TimeUnit.SECONDS)?.path?.let { if (it.startsWith("/v4/pair")) 1 else 0 })
      assertEquals(OldToken, (result as ConnectResult.Ready).pairing.token)
      assertFalse(connectedBeforePulse(result, server))
      release(result.http)
    }
  }

  @Test
  fun a401ClearsTheTokenAndPairsAgain() = runBlocking {
    withTls { server, pin ->
      val store = PairingStore(MemoryPairingMap())
      store.save(EndpointPairing(server.url("/").host, server.port, pin, "phone", OldToken))
      server.enqueue(MockResponse().setResponseCode(401).setBody("""{"reason":"auth"}"""))
      server.enqueue(pair(pin))
      server.enqueue(hello(200))
      val result = connectEndpoint(store, server.url("/").host, server.port, code = "", settingsPin = pin,
        confirmedPin = "", applyPin = true, occupiedUntil = 0L, now = 1_000L, ::http)
      assertTrue(result.toString(), result is ConnectResult.Ready)
      assertEquals(NewToken, store.lookup(server.url("/").host, server.port).token)
      val paths = listOf(server.takeRequest().path, server.takeRequest().path, server.takeRequest().path)
      assertTrue(paths[0]!!.startsWith("/v4/hello"))
      assertTrue(paths[1]!!.startsWith("/v4/pair"))
      assertTrue(paths[2]!!.startsWith("/v4/hello"))
      assertTrue(firstValidPulseConnects(result as ConnectResult.Ready, server))
      release(result.http)
    }
  }

  @Test
  fun occupiedDoesNotConnectOrSpin() = runBlocking {
    withTls { server, pin ->
      val store = PairingStore(MemoryPairingMap())
      server.enqueue(MockResponse().setResponseCode(409).setBody("""{"reason":"occupied"}"""))
      val opened = AtomicInteger()
      val first = connectEndpoint(store, server.url("/").host, server.port, code = "", settingsPin = pin,
        confirmedPin = "", applyPin = true, occupiedUntil = 0L, now = 1_000L) { pins, presented ->
        opened.incrementAndGet()
        MonitorHttp(pins, SocketFactory.getDefault(), presented)
      }
      assertTrue(first.toString(), first is ConnectResult.Occupied)
      assertEquals(OccupiedMessage, (first as ConnectResult.Occupied).message)
      assertEquals(1, server.requestCount)
      val second = connectEndpoint(store, server.url("/").host, server.port, code = "", settingsPin = pin,
        confirmedPin = "", applyPin = true, occupiedUntil = 2_000L, now = 1_500L) { _, _ ->
        opened.incrementAndGet()
        error("occupied must not open a socket")
      }
      assertTrue(second is ConnectResult.Occupied)
      assertEquals(1, opened.get())
      assertEquals(1, server.requestCount)
    }
  }

  @Test
  fun pinCasesRefuseBeforeThePairBody() = runBlocking {
    withTls { server, pin ->
      val store = PairingStore(MemoryPairingMap())
      val opened = AtomicInteger()
      val malformed = connectEndpoint(store, server.url("/").host, server.port, code = "", settingsPin = "zz",
        confirmedPin = "", applyPin = true, occupiedUntil = 0L, now = 1_000L) { _, _ ->
        opened.incrementAndGet()
        error("malformed pin opened a socket")
      }
      assertTrue(malformed is ConnectResult.Stopped)
      assertEquals(MalformedPinName, (malformed as ConnectResult.Stopped).pinError)
      assertEquals(0, opened.get())
      assertEquals(0, server.requestCount)

      server.enqueue(pair(pin))
      server.enqueue(hello(200))
      val empty = connectEndpoint(store, server.url("/").host, server.port, code = "", settingsPin = "",
        confirmedPin = "", applyPin = true, occupiedUntil = 0L, now = 1_000L, ::http)
      assertTrue(empty is ConnectResult.Ready)
      release((empty as ConnectResult.Ready).http)
    }
    withTls { server, _ ->
      val store = PairingStore(MemoryPairingMap())
      val wrong = connectEndpoint(store, server.url("/").host, server.port, code = "", settingsPin = "ab".repeat(32),
        confirmedPin = "", applyPin = true, occupiedUntil = 0L, now = 1_000L, ::http)
      val named = when (wrong) {
        is ConnectResult.PinRejected -> PinMismatchName
        is ConnectResult.Stopped -> wrong.pinError
        else -> null
      }
      assertEquals(PinMismatchName, named)
      assertEquals(0, server.requestCount)
    }
  }

  @Test
  fun aFailedTokenWriteDoesNotReportConnected() = runBlocking {
    withTls { server, pin ->
      val store = PairingStore(FailingTokenMap())
      server.enqueue(pair(pin))
      server.enqueue(hello(200))
      val result = connectEndpoint(store, server.url("/").host, server.port, code = "", settingsPin = "",
        confirmedPin = "", applyPin = true, occupiedUntil = 0L, now = 1_000L, ::http)
      assertTrue(result is ConnectResult.Stopped)
      assertFalse(result is ConnectResult.Ready)
      assertEquals("", store.lookup(server.url("/").host, server.port).token)
      assertEquals(1, server.requestCount)
      assertTrue(server.takeRequest().path!!.startsWith("/v4/pair"))
    }
  }

  @Test
  fun aNetworkChangeCallbackWakesTheRetry() {
    val server = MockWebServer()
    server.enqueue(MockResponse().setBody(ValidPulse).setBodyDelay(2, TimeUnit.SECONDS))
    server.enqueue(MockResponse().setBody(ValidPulse))
    server.start()
    val wake = RetryWake()
    val loop = PulseLoop(httpPulseSource(okhttp3.OkHttpClient(), server.url("/"), {}))
    val subscription = wake.listen(loop::wifiChanged)
    try {
      loop.useToken("token")
      loop.start()
      val first = server.takeRequest(3, TimeUnit.SECONDS)
      assertTrue(first?.path?.startsWith("/v4/pulse") == true)
      wake.changed()
      val second = server.takeRequest(3, TimeUnit.SECONDS)
      assertTrue(second?.path?.startsWith("/v4/pulse") == true)
    } finally {
      subscription.close()
      loop.close()
      server.shutdown()
    }
  }
}

private val OldToken = "ab".repeat(32)
private val NewToken = "cd".repeat(32)
private const val ValidPulse =
  """{"epoch":"e","rev":1,"status":{},"conversation":{},"plan":{}}"""

private class FailingTokenMap : PairingMap {
  private val memory = MemoryPairingMap()

  override fun get(key: String): String? = memory.get(key)

  override fun update(values: Map<String, String>, remove: Set<String>) {
    if (values.any { (key, value) -> key.endsWith("token") && value.isNotEmpty() }) {
      throw IOException("Could not save the pairing.")
    }
    memory.update(values, remove)
  }
}

private fun http(pins: PinSource, presented: (String) -> Unit) =
  MonitorHttp(pins, SocketFactory.getDefault(), presented)

private fun hello(code: Int) = MockResponse().setResponseCode(code)
  .setBody("""{"epoch":"e","rev":1,"capabilities":["send"]}""")

private fun pair(pin: String) = MockResponse().setBody(
  """{"token":"$NewToken","fingerprint":"$pin","host_name":"desktop"}"""
)

private suspend fun firstValidPulseConnects(ready: ConnectResult.Ready, server: MockWebServer): Boolean {
  server.enqueue(MockResponse().setBody(ValidPulse).setHeadersDelay(200, TimeUnit.MILLISECONDS))
  val loop = PulseLoop(httpPulseSource(ready.http.pulse, ready.url, {}))
  loop.useToken(ready.pairing.token)
  loop.start()
  val early = loop.state.value is LinkState.Connected
  val deadline = System.nanoTime() + 3_000_000_000L
  while (loop.state.value !is LinkState.Connected && System.nanoTime() < deadline) Thread.sleep(10)
  val connected = loop.state.value is LinkState.Connected
  loop.close()
  return connected && !early
}

private fun connectedBeforePulse(result: ConnectResult, server: MockWebServer): Boolean {
  if (result !is ConnectResult.Ready) return false
  server.enqueue(MockResponse().setBody(ValidPulse).setHeadersDelay(250, TimeUnit.MILLISECONDS))
  val loop = PulseLoop(httpPulseSource(result.http.pulse, result.url, {}))
  loop.useToken(result.pairing.token)
  loop.start()
  val early = loop.state.value is LinkState.Connected
  loop.close()
  return early
}

private fun release(http: MonitorHttp) {
  listOf(http.pulse, http.reads, http.commands).forEach { client ->
    client.dispatcher.executorService.shutdownNow()
    client.connectionPool.evictAll()
  }
}

private fun withTls(body: suspend (MockWebServer, String) -> Unit) = runBlocking {
  val held = HeldCertificate.Builder().commonName("localhost").addSubjectAlternativeName("localhost").build()
  val handshake = HandshakeCertificates.Builder().heldCertificate(held).build()
  val server = MockWebServer()
  server.useHttps(handshake.sslSocketFactory(), false)
  server.start()
  try {
    body(server, sha256Hex(held.certificate.encoded))
  } finally {
    server.shutdown()
  }
}
