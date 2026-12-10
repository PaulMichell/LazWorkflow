package computing.michell.monitor.net

/* The production session against a loopback TLS desktop (c) 2026 Michell Computing. */

import computing.michell.monitor.data.openTestDatabase
import computing.michell.monitor.ui.MonitorSession
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okhttp3.tls.HandshakeCertificates
import okhttp3.tls.HeldCertificate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MonitorSessionTest {
  @Test
  fun screenOffResumeClaimsAnExpiredSlotWithOneEmptyCode() = runBlocking {
    SessionDesktop().use { host ->
      withSession(host) { fixture ->
        fixture.resume(host)
        fixture.awaitLive(host)
        fixture.onSession { background(watching = false) }
        withTimeout(5_000) { fixture.session.link.first { it is LinkState.Stopped } }
        host.invalidateSlot()
        assertTrue(host.codes.isEmpty())

        fixture.onSession { foreground() }
        fixture.awaitLive(host)
        awaitCondition { host.codes.size == 1 && fixture.store.selected().token == host.token }
        assertEquals(listOf(""), host.codes)
      }
    }
  }

  @Test
  fun runningSessionRecoversWhenTheIdeRestarts() = runBlocking {
    SessionDesktop().use { host ->
      withSession(host) { fixture ->
        fixture.resume(host)
        fixture.awaitLive(host)
        host.restart("after-restart")
        fixture.awaitLive(host)
        assertEquals(listOf(""), host.codes)
        assertEquals(host.token, fixture.store.selected().token)
      }
    }
  }

  @Test
  fun anotherPhoneHoldingTheSlotGetsOneRetryPerBackoff() = runBlocking {
    SessionDesktop().use { host ->
      withSession(host) { fixture ->
        fixture.resume(host)
        fixture.awaitLive(host)
        host.occupy()
        val first = fixture.nextRetry()
        assertEquals(1_000L, first.delayMs)
        assertEquals(listOf(""), host.codes)
        assertTrue(fixture.session.link.value is LinkState.Retrying)
        first.resume.complete(Unit)

        val second = fixture.nextRetry()
        assertEquals(2_000L, second.delayMs)
        assertEquals(listOf("", ""), host.codes)
        host.invalidateSlot()
        second.resume.complete(Unit)
        fixture.awaitLive(host)
        assertEquals(listOf("", "", ""), host.codes)
      }
    }
  }

  @Test
  fun connectingToAnotherHostCancelsTheOldBackoff() = runBlocking {
    SessionDesktop("first").use { first ->
      SessionDesktop("second").use { second ->
        withSession(first) { fixture ->
          fixture.resume(first)
          fixture.awaitLive(first)
          first.occupy()
          val oldRetry = fixture.nextRetry()
          fixture.onSession { connect(second.address, second.port, code = "", settingsPin = second.pin, applyPin = true) }
          withTimeout(5_000) { oldRetry.finished.await() }
          fixture.awaitLive(second)
          oldRetry.resume.complete(Unit)
          assertEquals(listOf(""), first.codes)
          assertEquals(listOf(""), second.codes)
          assertEquals(second.port, fixture.session.savedEndpoint()?.port)
        }
      }
    }
  }

  @Test
  fun clearingConnectionInputCancelsAnOccupiedRetryEvenAfterForeground() = runBlocking {
    SessionDesktop().use { host ->
      withSession(host) { fixture ->
        fixture.resume(host)
        fixture.awaitLive(host)
        host.occupy()
        val retry = fixture.nextRetry()
        fixture.onSession {
          clearConnectionInput()
          foreground()
        }
        withTimeout(5_000) { retry.finished.await() }
        retry.resume.complete(Unit)
        assertFalse(fixture.session.connecting.value)
        assertEquals(LinkState.Unpaired, fixture.session.link.value)
        assertEquals(listOf(""), host.codes)
      }
    }
  }

  @Test
  fun theSessionPromptsForACodeAndAcceptsItWithoutAnotherEmptyClaim() = runBlocking {
    SessionDesktop().use { host ->
      withSession(host) { fixture ->
        fixture.resume(host)
        fixture.awaitLive(host)
        host.requiredCode = "0123456789"
        host.invalidateSlot()
        withTimeout(5_000) { fixture.session.codeRequired.first { it } }
        assertTrue(fixture.session.feedback.value.contains("pairing code"))
        assertEquals(listOf(""), host.codes)
        assertFalse(fixture.session.connecting.value)

        fixture.onSession { connect(host.address, host.port, code = "0123456789") }
        fixture.awaitLive(host)
        assertEquals(listOf("", "0123456789"), host.codes)
        assertFalse(fixture.session.codeRequired.value)
      }
    }
  }

  @Test
  fun aRejectedFreshClaimDoesNotStartAnotherClaimLoop() = runBlocking {
    SessionDesktop().use { host ->
      withSession(host) { fixture ->
        fixture.resume(host)
        fixture.awaitLive(host)
        host.rejectFreshPulses = true
        host.invalidateSlot()
        withTimeout(5_000) { fixture.session.feedback.first { it.contains("rejected the new pairing") } }
        assertEquals(listOf(""), host.codes)
        assertEquals(LinkState.Unpaired, fixture.session.link.value)
        assertFalse(fixture.session.connecting.value)
      }
    }
  }

  @Test
  fun initialResumeOfASavedEndpointClaimsTheExpiredToken() = runBlocking {
    SessionDesktop().use { host ->
      withSession(host) { fixture ->
        host.invalidateSlot()
        fixture.resume(host)
        fixture.awaitLive(host)
        assertEquals(listOf(""), host.codes)
        assertEquals(host.token, fixture.store.selected().token)
      }
    }
  }
}

private class SessionFixture(
  val session: MonitorSession,
  val store: PairingStore,
  private val dispatcher: CoroutineDispatcher,
  private val waits: Channel<RetryWait>
) {
  suspend fun onSession(action: MonitorSession.() -> Unit) = withContext(dispatcher) { session.action() }

  suspend fun resume(host: SessionDesktop) = onSession { connect(host.address, host.port) }

  suspend fun nextRetry(): RetryWait = withTimeout(5_000) { waits.receive() }

  suspend fun awaitLive(host: SessionDesktop) = awaitCondition {
    session.link.value is LinkState.Connected &&
      pulseCursor(parseJson(session.pulseJson.value))?.first == host.epoch &&
      !session.connecting.value
  }
}

private class RetryWait(val delayMs: Long) {
  val resume = CompletableDeferred<Unit>()
  val finished = CompletableDeferred<Unit>()
}

private suspend fun withSession(host: SessionDesktop, body: suspend (SessionFixture) -> Unit) {
  val store = PairingStore(MemoryPairingMap())
  store.save(EndpointPairing(host.address, host.port, host.pin, "phone", requireNotNull(host.token)))
  val waits = Channel<RetryWait>(Channel.UNLIMITED)
  Executors.newSingleThreadExecutor().asCoroutineDispatcher().use { dispatcher ->
    val session = MonitorSession(openTestDatabase(), store, sessionDispatcher = dispatcher, waitForRetry = { delayMs ->
      val retry = RetryWait(delayMs)
      waits.send(retry)
      try {
        retry.resume.await()
      } finally {
        retry.finished.complete(Unit)
      }
    })
    try {
      body(SessionFixture(session, store, dispatcher, waits))
    } finally {
      withContext(dispatcher) { session.close() }
      waits.close()
    }
  }
}

private suspend fun awaitCondition(check: () -> Boolean) = withTimeout(5_000) {
  while (!check()) delay(10)
}

private class SessionDesktop(initialEpoch: String = "desktop") : AutoCloseable {
  private val server = MockWebServer()
  private val certificate = HeldCertificate.Builder().commonName("localhost").addSubjectAlternativeName("localhost").build()
  val pin = sha256Hex(certificate.certificate.encoded)
  val address: String get() = server.url("/").host
  val port: Int get() = server.port
  val codes = CopyOnWriteArrayList<String>()
  @Volatile var epoch = initialEpoch
    private set
  @Volatile var token: String? = "ab".repeat(32)
    private set
  @Volatile var requiredCode: String? = null
  @Volatile var rejectFreshPulses = false
  private var occupied = false

  init {
    server.useHttps(HandshakeCertificates.Builder().heldCertificate(certificate).build().sslSocketFactory(), false)
    server.dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse = respond(request)
    }
    server.start()
  }

  @Synchronized fun invalidateSlot() {
    token = null
    occupied = false
  }

  @Synchronized fun occupy() {
    token = "ef".repeat(32)
    occupied = true
  }

  @Synchronized fun restart(nextEpoch: String) {
    epoch = nextEpoch
    invalidateSlot()
  }

  @Synchronized private fun respond(request: RecordedRequest): MockResponse {
    val path = request.requestUrl?.encodedPath
    if (path == "/v4/pair") {
      val code = parseJson(request.body.readUtf8())?.text("code").orEmpty()
      codes += code
      if (requiredCode != null && requiredCode != code) return reply(401, """{"reason":"pair_required"}""")
      if (occupied) return reply(409, """{"reason":"occupied"}""")
      token = "cd".repeat(32)
      return reply(200, """{"token":"$token","fingerprint":"$pin","host_name":"desktop"}""")
    }
    if (token == null || request.getHeader("Authorization") != "Bearer $token" ||
      (path == "/v4/pulse" && rejectFreshPulses && codes.isNotEmpty())) {
      return reply(401, """{"reason":"auth"}""")
    }
    return when (path) {
      "/v4/hello" -> reply(200, """{"epoch":"$epoch","rev":1,"capabilities":["send"]}""")
      "/v4/pulse" -> reply(200, """{"epoch":"$epoch","rev":1,"status":{},"conversation":{},"plan":{}}""")
        .setHeadersDelay(30, TimeUnit.MILLISECONDS)
      else -> reply(404, "{}")
    }
  }

  private fun reply(code: Int, json: String): MockResponse = MockResponse().setResponseCode(code).setBody(json)

  override fun close() = server.shutdown()
}
