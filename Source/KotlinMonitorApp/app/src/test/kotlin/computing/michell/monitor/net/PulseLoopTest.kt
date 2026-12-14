package computing.michell.monitor.net

/* Pulse loop against a fake clock. One change is delivered once. A late attempt is discarded.
   (c) 2026 Michell Computing. */

import computing.michell.monitor.data.ConversationRow
import computing.michell.monitor.data.host
import computing.michell.monitor.data.openTestDatabase
import computing.michell.monitor.ui.linkPhaseOf
import computing.michell.monitor.ui.projectMonitor
import computing.michell.monitor.ui.screenActivity
import java.util.ArrayDeque
import java.util.Random
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Request
import okhttp3.Response
import okio.Timeout
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class PulseLoopTest {
  @Test
  fun idleReconnectRefreshesCommandReadinessAtTheSameRevision() {
    val source = script(okPulse("e", 1), PulseFetch.Reset, okPulse("e", 1))
    val clock = VirtualClock()
    val loop = PulseLoop(source, clock) { 999 }
    try {
      loop.start()
      await("reconnect scheduled") { scheduledRetry(loop, clock, 2, source.calls) }
      val before = checkNotNull(loop.heartbeats.replayCache.lastOrNull())
      clock.advanceTo(1_000L)
      await("same-revision heartbeat") { loop.heartbeats.replayCache.lastOrNull() !== before }
      val after = checkNotNull(loop.heartbeats.replayCache.lastOrNull())
      assertEquals(before.epoch, after.epoch)
      assertEquals(before.rev, after.rev)
      assertTrue(after.requestedAtNanos - before.requestedAtNanos > 0)
      assertEquals(before, loop.pulses.replayCache.single())
    } finally {
      loop.close()
    }
  }

  @Test
  fun aSameRevisionHeartbeatCarriesStopSetAndClearWithoutPublishingContent() {
    val set = CountDownLatch(1)
    val clear = CountDownLatch(1)
    val replies = java.util.concurrent.atomic.AtomicInteger()
    val clock = VirtualClock()
    val source = PulseSource {
      val reply = replies.incrementAndGet()
      when (reply) {
        1 -> Unit
        2 -> check(set.await(3, TimeUnit.SECONDS))
        3 -> check(clear.await(3, TimeUnit.SECONDS))
        else -> CountDownLatch(1).await()
      }
      okPulse("e", 2, envelope("e", 2).replace(""""status":{}""", """"status":{"stop_pending":${reply == 2}}"""))
    }
    val loop = PulseLoop(source, clock)
    try {
      loop.start()
      await("initial heartbeat") { loop.heartbeats.replayCache.lastOrNull()?.at == 0L }
      val content = loop.pulses.replayCache.single()
      clock.advanceTo(100)
      set.countDown()
      await("Stop set") { loop.heartbeats.replayCache.lastOrNull()?.stopPending == true }
      assertEquals(100L, loop.heartbeats.replayCache.lastOrNull()?.at)
      clock.advanceTo(200)
      clear.countDown()
      await("Stop cleared") { loop.heartbeats.replayCache.lastOrNull()?.at == 200L }
      assertEquals(false, loop.heartbeats.replayCache.lastOrNull()?.stopPending)
      assertEquals(content, loop.pulses.replayCache.single())
    } finally {
      loop.close()
    }
  }

  @Test
  fun a503ATimeoutAndAResetEachRetryOnTheSchedule() {
    val source = script(PulseFetch.Status(503), PulseFetch.TimedOut, PulseFetch.Reset, okPulse("e", 1))
    val clock = VirtualClock()
    val loop = PulseLoop(source, clock) { 999 }
    try {
      loop.start()
      val expected = longArrayOf(1_000L, 2_000L, 4_000L)
      var step = 0
      var previous = 0L
      for (delay in expected) {
        await("failure ${step + 1}") { scheduledRetry(loop, clock, step + 1, source.calls) }
        val retry = loop.state.value as LinkState.Retrying
        assertEquals(previous + delay, retry.nextAttemptAt)
        assertTrue(clock.now() < retry.nextAttemptAt)
        previous = retry.nextAttemptAt
        clock.advanceTo(retry.nextAttemptAt)
        step += 1
      }
      await("success") { loop.state.value is LinkState.Connected }
      assertEquals(4, source.calls)
    } finally {
      loop.close()
    }
  }

  @Test
  fun aTimeoutAloneUsesTheFirstDelay() {
    assertFirstDelay(PulseFetch.TimedOut)
  }

  @Test
  fun aResetAloneUsesTheFirstDelay() {
    assertFirstDelay(PulseFetch.Reset)
  }

  @Test
  fun aTouchDuringBackoffRetriesAtOnce() {
    nudgeRetriesAtOnce { it.touch() }
  }

  @Test
  fun aForegroundReturnDuringBackoffRetriesAtOnce() {
    nudgeRetriesAtOnce { it.foreground() }
  }

  @Test
  fun aForegroundReturnAfterDisconnectPollsAgain() {
    val started = CountDownLatch(1)
    val release = AtomicBoolean(false)
    val calls = java.util.concurrent.atomic.AtomicInteger()
    val source = object : PulseSource {
      override fun fetch(query: PulseQuery): PulseFetch {
        val count = calls.incrementAndGet()
        if (count == 1) {
          started.countDown()
          while (!release.get()) Thread.sleep(1)
        }
        return okPulse("e", count.toLong())
      }
    }
    val loop = PulseLoop(source)
    try {
      loop.start()
      assertTrue(started.await(3, TimeUnit.SECONDS))
      loop.disconnect()
      assertEquals(LinkState.Stopped, loop.state.value)
      release.set(true)
      loop.foreground()
      await("resumed") { calls.get() >= 2 && loop.state.value is LinkState.Connected }
    } finally {
      release.set(true)
      loop.close()
    }
  }

  @Test
  fun aWakeReconnectsUnlessTheLinkIsLiveOrAwaitingAPin() {
    assertTrue(wakeShouldReconnect(LinkState.Stopped, false))
    assertTrue(wakeShouldReconnect(LinkState.Unpaired, false))
    assertTrue(wakeShouldReconnect(LinkState.Retrying(1L), false))
    assertFalse(wakeShouldReconnect(LinkState.Connected(1L), false))
    assertFalse(wakeShouldReconnect(LinkState.PinMismatch, false))
    assertFalse(wakeShouldReconnect(LinkState.Stopped, true))
  }

  @Test
  fun aWifiChangeDuringBackoffRetriesAtOnce() {
    nudgeRetriesAtOnce { it.wifiChanged() }
  }

  @Test
  fun aReconnectTapDuringBackoffRetriesAtOnce() {
    nudgeRetriesAtOnce { it.reconnect() }
  }

  @Test
  fun a403StopsUntilANewPairing() {
    val source = script(PulseFetch.Unauthorized(403), okPulse("e", 4, "{}"))
    val clock = VirtualClock()
    val loop = PulseLoop(source, clock) { 999 }
    try {
      loop.start()
      await("unpaired") { loop.state.value is LinkState.Unpaired }
      assertEquals(1, source.calls)
      loop.touch()
      loop.foreground()
      loop.wifiChanged()
      loop.reconnect()
      loop.acceptPin()
      clock.advance(60_000L)
      Thread.sleep(30)
      assertEquals(1, source.calls)
      assertTrue(loop.state.value is LinkState.Unpaired)
      loop.pairedAgain("next-token")
      await("paired") { loop.state.value is LinkState.Connected }
      assertEquals(2, source.calls)
      assertEquals("next-token", source.queries.last().token)
    } finally {
      loop.close()
    }
  }

  @Test
  fun aPinMismatchStopsUntilTheNewPinIsAccepted() {
    val source = script(PulseFetch.PinMismatch, okPulse("e", 2, "{}"))
    val clock = VirtualClock()
    val loop = PulseLoop(source, clock) { 999 }
    try {
      loop.start()
      await("pin") { loop.state.value is LinkState.PinMismatch }
      loop.touch()
      loop.foreground()
      loop.wifiChanged()
      loop.reconnect()
      loop.pairedAgain("still-old")
      clock.advance(60_000L)
      Thread.sleep(30)
      assertEquals(1, source.calls)
      assertTrue(loop.state.value is LinkState.PinMismatch)
      loop.acceptPin()
      await("accepted") { loop.state.value is LinkState.Connected }
      assertEquals(2, source.calls)
    } finally {
      loop.close()
    }
  }

  @Test(timeout = 15_000)
  fun aThousandRandomFailuresThenSuccessReachConnected() {
    val random = Random(20261124L)
    val failures = Array(1000) {
      when (random.nextInt(3)) {
        0 -> PulseFetch.Status(503)
        1 -> PulseFetch.TimedOut
        else -> PulseFetch.Reset
      }
    }
    val source = script(*failures, okPulse("epoch-z", 9, "{}"))
    val clock = VirtualClock()
    val loop = PulseLoop(source, clock) { 999 }
    try {
      loop.start()
      var seen = 0
      while (seen < 1000) {
        await("step $seen") { scheduledRetry(loop, clock, seen + 1, source.calls) }
        val retry = loop.state.value as LinkState.Retrying
        assertTrue(retry.nextAttemptAt > clock.now())
        clock.advanceTo(retry.nextAttemptAt)
        seen += 1
      }
      await("connected") { loop.state.value is LinkState.Connected }
      assertEquals(1001, source.calls)
      assertTrue(loop.state.value !is LinkState.Unpaired)
      assertTrue(loop.state.value !is LinkState.PinMismatch)
    } finally {
      loop.close()
    }
  }

  @Test
  fun aPulseOlderThanTwentySecondsIsNotConnected() {
    val clock = VirtualClock()
    val source = object : PulseSource {
      var calls = 0
      var release = false
      override fun fetch(query: PulseQuery): PulseFetch {
        calls += 1
        if (calls == 1) return okPulse("e", 1)
        clock.delayUntil(Long.MAX_VALUE) { release }
        return okPulse("e", 2, "{}")
      }
    }
    val loop = PulseLoop(source, clock) { 999 }
    try {
      loop.start()
      await("first pulse") { loop.state.value is LinkState.Connected }
      clock.advanceTo(ConnectedWindowMs)
      Thread.sleep(20)
      assertTrue(loop.state.value is LinkState.Connected)
      clock.advance(1)
      await("stale") { loop.state.value is LinkState.Retrying }
      source.release = true
      clock.wake()
      await("late pulse") { loop.state.value is LinkState.Connected }
    } finally {
      loop.close()
    }
  }

  @Test
  fun thePulseRequestCarriesTheTokenAndMapsStatus() {
    val server = MockWebServer()
    server.start()
    val client = OkHttpClient()
    try {
      server.enqueue(MockResponse().setResponseCode(503).setBody("{\"reason\":\"no_session\"}"))
      server.enqueue(MockResponse().setResponseCode(403).setBody("{\"reason\":\"revoked\"}"))
      server.enqueue(MockResponse().setResponseCode(401).setBody("{\"reason\":\"auth\"}"))
      val invalidBodies = listOf("", "{", """{"epoch":"abc","rev":12,"status":{}}""")
      for (body in invalidBodies) server.enqueue(MockResponse().setBody(body))
      server.enqueue(MockResponse().setBody(ValidPulse))
      val url = server.url("/").newBuilder().encodedPath("/").build()
      val base = "http://${server.hostName}:${server.port}/".toHttpUrl()
      val denied = requestPulse(client, base, PulseQuery(0, "", 250, "secret-token"))
      assertTrue(denied is PulseFetch.Status && denied.code == 503)
      val revoked = requestPulse(client, base, PulseQuery(0, "", 250, "secret-token"))
      assertTrue(revoked is PulseFetch.Unauthorized && revoked.code == 403)
      val unknown = requestPulse(client, base, PulseQuery(0, "", 250, "secret-token"))
      assertTrue(unknown is PulseFetch.Unauthorized && unknown.code == 401)
      for (body in invalidBodies) {
        assertEquals("Invalid envelope: $body", PulseFetch.Status(502), requestPulse(client, base, PulseQuery(0, "", 250, "")))
      }
      val ok = requestPulse(client, base, PulseQuery(3, "old", 250, "secret-token"))
      assertTrue(ok is PulseFetch.Ok)
      assertEquals("abc", (ok as PulseFetch.Ok).epoch)
      assertEquals(12L, ok.rev)
      val recorded = server.takeRequest()
      assertEquals("/v4/pulse?after=0&epoch=&interval=250", recorded.path)
      assertEquals("Bearer secret-token", recorded.getHeader("Authorization"))
      assertEquals(url.host, server.hostName)
    } finally {
      client.dispatcher.executorService.shutdown()
      server.shutdown()
    }
  }

  @Test
  fun thePulseRequestCarriesTheHeldCursor() {
    val server = MockWebServer()
    server.start()
    val client = OkHttpClient()
    try {
      server.enqueue(MockResponse().setBody(ValidPulse))
      val base = "http://${server.hostName}:${server.port}/".toHttpUrl()
      val fetched = requestPulse(client, base, PulseQuery(3, "old", 250, "secret-token", "think", 11, "abcd"))
      assertTrue(fetched is PulseFetch.Ok)
      assertEquals(
        "/v4/pulse?after=3&epoch=old&interval=250&held_id=think&held_bytes=11&held_check=abcd",
        server.takeRequest().path
      )
    } finally {
      client.dispatcher.executorService.shutdown()
      server.shutdown()
    }
  }

  @Test
  fun thePulseRequestSaysAppliedOnlyWhenTheQueryDoes() {
    val server = MockWebServer()
    server.start()
    val client = OkHttpClient()
    try {
      server.enqueue(MockResponse().setBody(ValidPulse))
      server.enqueue(MockResponse().setBody(ValidPulse))
      val base = "http://${server.hostName}:${server.port}/".toHttpUrl()
      assertTrue(requestPulse(client, base, PulseQuery(3, "old", 250, "secret-token", applied = true)) is PulseFetch.Ok)
      assertEquals("/v4/pulse?after=3&epoch=old&interval=250&applied=1", server.takeRequest().path)
      assertTrue(requestPulse(client, base, PulseQuery(3, "old", 250, "secret-token")) is PulseFetch.Ok)
      assertEquals("/v4/pulse?after=3&epoch=old&interval=250", server.takeRequest().path)
    } finally {
      client.dispatcher.executorService.shutdown()
      server.shutdown()
    }
  }

  @Test
  fun withoutAnApplyHookAfterIsTheRevisionReceivedAndIsNotClaimedApplied() {
    val source = script(okPulse("e", 1), okPulse("e", 2))
    val clock = VirtualClock()
    val loop = PulseLoop(source, clock) { 999 }
    try {
      loop.start()
      await("second request") { source.calls == 2 }
      val queries = synchronized(source) { source.queries.toList() }
      assertEquals(listOf(0L, 1L), queries.map { it.after })
      assertTrue(queries.none { it.applied })
    } finally {
      loop.close()
    }
  }

  @Test
  fun afterAdvancesOnlyWhenThePulseApplies() {
    val source = script(okPulse("e", 1), okPulse("e", 1), okPulse("e", 2))
    val clock = VirtualClock()
    val hooked = java.util.Collections.synchronizedList(ArrayList<String>())
    val loop = PulseLoop(source, clock, onPulse = { pulse ->
      hooked.add(pulse.json)
      hooked.size > 1
    }) { 999 }
    try {
      loop.start()
      await("first apply fails") { hooked.size == 1 && loop.state.value is LinkState.Connected }
      assertTrue("A pulse that did not apply is not published", loop.pulses.replayCache.isEmpty())
      assertEquals(1, source.calls)
      clock.advanceTo(PulseIntervalDefaultMs)
      await("third request") { source.calls == 3 }
      val queries = synchronized(source) { source.queries.toList() }
      assertEquals("The failed pulse is requested again, then rev 1 is acknowledged", listOf(0L, 0L, 1L), queries.map { it.after })
      assertEquals(listOf("", "", "e"), queries.map { it.epoch })
      assertTrue(queries.all { it.applied })
      await("rev 2 published") { loop.pulses.replayCache.lastOrNull()?.rev == 2L }
      assertEquals(3, hooked.size)
    } finally {
      loop.close()
    }
  }

  @Test
  fun aPulseAtTheAppliedRevisionDoesNotApplyAgain() {
    val source = script(okPulse("e", 1), okPulse("e", 1), okPulse("e", 2))
    val clock = VirtualClock()
    val hooked = java.util.concurrent.atomic.AtomicInteger()
    val loop = PulseLoop(source, clock, onPulse = { hooked.incrementAndGet(); true }) { 999 }
    try {
      loop.start()
      await("rev 2 published") { loop.pulses.replayCache.lastOrNull()?.rev == 2L }
      assertEquals(2, hooked.get())
    } finally {
      loop.close()
    }
  }

  @Test
  fun disconnectCancelsASilentRequestAndRestartCanPublish() {
    val server = MockWebServer()
    server.start()
    server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.NO_RESPONSE))
    server.enqueue(MockResponse().setBody(ValidPulse))
    server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.NO_RESPONSE))
    val client = OkHttpClient.Builder().readTimeout(30, TimeUnit.SECONDS).build()
    val loop = PulseLoop(httpPulseSource(client, server.url("/")) {})
    try {
      loop.start()
      assertTrue(server.takeRequest(3, TimeUnit.SECONDS) != null)
      loop.disconnect()
      assertEquals(LinkState.Stopped, loop.state.value)
      assertTrue(loop.pulses.replayCache.isEmpty())
      loop.start()
      await("fresh request after cancellation") { loop.pulses.replayCache.lastOrNull()?.rev == 12L }
      assertTrue(loop.state.value is LinkState.Connected)
    } finally {
      loop.close()
      server.shutdown()
    }
  }

  @Test
  fun aResultThatArrivesAfterDisconnectIsNotConnected() {
    val release = AtomicBoolean(false)
    val started = CountDownLatch(1)
    val source = object : PulseSource {
      override fun fetch(query: PulseQuery): PulseFetch {
        started.countDown()
        while (!release.get()) Thread.sleep(1)
        return okPulse("e", 1)
      }
    }
    val loop = PulseLoop(source)
    try {
      loop.start()
      assertTrue(started.await(3, TimeUnit.SECONDS))
      loop.disconnect()
      release.set(true)
      Thread.sleep(50)
      assertEquals(LinkState.Stopped, loop.state.value)
      assertTrue(loop.pulses.replayCache.isEmpty())
    } finally {
      release.set(true)
      loop.close()
    }
  }

  @Test
  fun aWifiChangeDiscardsTheInFlightPulse() {
    val release = AtomicBoolean(false)
    val started = CountDownLatch(1)
    val source = object : PulseSource {
      var calls = 0
      override fun fetch(query: PulseQuery): PulseFetch {
        val call = synchronized(this) { calls += 1; calls }
        if (call == 1) {
          started.countDown()
          while (!release.get()) Thread.sleep(1)
          return okPulse("old", 1, "{}")
        }
        return okPulse("new", 2, "{}")
      }
    }
    val loop = PulseLoop(source)
    try {
      loop.start()
      assertTrue(started.await(3, TimeUnit.SECONDS))
      loop.wifiChanged()
      release.set(true)
      await("replacement") { loop.pulses.replayCache.lastOrNull()?.epoch == "new" }
      assertTrue(loop.pulses.replayCache.none { it.epoch == "old" })
      assertTrue(loop.state.value is LinkState.Connected)
    } finally {
      release.set(true)
      loop.close()
    }
  }

  @Test
  fun anOlderEpochIsRejectedAndTheAcceptedPulseRemains() {
    val source = script(
      okPulse("old", 1, "{}"),
      okPulse("new", 1, "{}"),
      okPulse("old", 99, "{}"),
      okPulse("new", 2, "{}")
    )
    val clock = VirtualClock()
    val loop = PulseLoop(source, clock) { 999 }
    try {
      loop.start()
      await("moved on") { source.calls >= 2 && loop.pulses.replayCache.lastOrNull()?.epoch == "new" }
      await("rejected") { source.calls >= 3 && loop.state.value is LinkState.Retrying }
      assertEquals("new", loop.pulses.replayCache.last().epoch)
      assertEquals(1L, loop.pulses.replayCache.last().rev)
      clock.advanceTo((loop.state.value as LinkState.Retrying).nextAttemptAt)
      await("resumed") { loop.pulses.replayCache.lastOrNull()?.rev == 2L }
      assertEquals("new", loop.pulses.replayCache.last().epoch)
    } finally {
      loop.close()
    }
  }

  @Test
  fun jitterStaysOnTheSchedule() {
    assertEquals(1_000L, pulseRetryDelayMs(0, 999))
    assertEquals(500L, pulseRetryDelayMs(0, 0))
    assertEquals(2_000L, pulseRetryDelayMs(1, 999))
    assertEquals(4_000L, pulseRetryDelayMs(2, 999))
    assertEquals(8_000L, pulseRetryDelayMs(3, 999))
    assertEquals(15_000L, pulseRetryDelayMs(4, 0))
    assertEquals(15_000L, pulseRetryDelayMs(80, 999))
    assertEquals(PulseFetch.PinMismatch, classifyPulseFailure(PinMismatchException("aa")))
    assertEquals(PulseFetch.Reset, classifyPulseFailure(java.net.SocketException("Connection reset")))
    assertEquals(PulseFetch.TimedOut, classifyPulseFailure(java.net.SocketTimeoutException("timed out")))
  }

  @Test
  fun oneChangeIsDeliveredOnce() {
    val releaseSame = AtomicBoolean(false)
    val releaseNext = AtomicBoolean(false)
    val source = object : PulseSource {
      var calls = 0
      override fun fetch(query: PulseQuery): PulseFetch {
        val call = synchronized(this) { calls += 1; calls }
        return when (call) {
          1 -> okPulse("e", 1)
          2 -> {
            while (!releaseSame.get()) Thread.sleep(1)
            okPulse("e", 1)
          }
          else -> {
            while (!releaseNext.get()) Thread.sleep(1)
            okPulse("e", 2)
          }
        }
      }
    }
    val loop = PulseLoop(source)
    try {
      loop.start()
      await("first") { loop.pulses.replayCache.lastOrNull()?.rev == 1L }
      val first = loop.pulses.replayCache.last()
      releaseSame.set(true)
      await("same rev fetched") { source.calls >= 2 }
      Thread.sleep(30)
      assertTrue(loop.pulses.replayCache.last() === first)
      assertEquals(1L, first.rev)
      releaseNext.set(true)
      await("next rev") { loop.pulses.replayCache.lastOrNull()?.rev == 2L }
      assertTrue(loop.pulses.replayCache.last() !== first)
      assertEquals(2L, loop.pulses.replayCache.last().rev)
    } finally {
      releaseSame.set(true)
      releaseNext.set(true)
      loop.close()
    }
  }

  @Test
  fun idleAfterFailureDoesNotSpin() {
    val source = script(PulseFetch.TimedOut, okPulse("e", 1))
    val clock = VirtualClock()
    val loop = PulseLoop(source, clock) { 999 }
    try {
      loop.start()
      await("backoff") { scheduledRetry(loop, clock, 1, source.calls) }
      val at = (loop.state.value as LinkState.Retrying).nextAttemptAt
      clock.advanceTo(at - 1)
      Thread.sleep(40)
      assertEquals(1, source.calls)
      assertTrue(loop.state.value is LinkState.Retrying)
      assertTrue(clock.now() < at)
    } finally {
      loop.close()
    }
  }

  @Test
  fun anInvalidEnvelopeDoesNotShowConnected() {
    val source = script(okPulse("e", 1, "{"), okPulse("e", 2))
    val clock = VirtualClock()
    val loop = PulseLoop(source, clock) { 999 }
    try {
      loop.start()
      await("rejected") { scheduledRetry(loop, clock, 1, source.calls) }
      assertTrue(loop.pulses.replayCache.isEmpty())
      assertTrue(loop.state.value !is LinkState.Connected)
      clock.advanceTo((loop.state.value as LinkState.Retrying).nextAttemptAt)
      await("valid") { loop.state.value is LinkState.Connected }
      assertEquals("e", loop.pulses.replayCache.last().epoch)
      assertEquals(2L, loop.pulses.replayCache.last().rev)
    } finally {
      loop.close()
    }
  }

  @Test
  fun aSupersededAttemptDoesNotPublish() {
    val started = CountDownLatch(1)
    val cancelled = AtomicBoolean(false)
    val allowFresh = AtomicBoolean(false)
    val clock = VirtualClock(5_000L)
    val source = object : PulseSource {
      var calls = 0
      override fun fetch(query: PulseQuery): PulseFetch = fetch(query) { true }
      override fun fetch(query: PulseQuery, register: (Call) -> Boolean): PulseFetch {
        val callNumber = synchronized(this) { calls += 1; calls }
        if (callNumber == 1) {
          val wake = CountDownLatch(1)
          val call = StubCall {
            cancelled.set(true)
            wake.countDown()
          }
          if (!register(call)) wake.countDown()
          started.countDown()
          assertTrue(wake.await(3, TimeUnit.SECONDS))
          return okPulse("stale", 1, envelope("stale", 1, "1999-01-01T00:00:00.000Z"))
        }
        while (!allowFresh.get()) Thread.sleep(1)
        return okPulse("fresh", 2, envelope("fresh", 2, "2026-11-24T10:15:02.120Z"))
      }
    }
    val loop = PulseLoop(source, clock) { 999 }
    try {
      loop.useToken("old-token")
      loop.start()
      assertTrue(started.await(3, TimeUnit.SECONDS))
      loop.useToken("new-token")
      await("discarded") { source.calls >= 2 && loop.pulses.replayCache.isEmpty() }
      assertTrue(cancelled.get())
      assertTrue(loop.state.value !is LinkState.Connected)
      clock.advanceTo(9_000L)
      allowFresh.set(true)
      await("fresh") { loop.pulses.replayCache.lastOrNull()?.epoch == "fresh" }
      val message = loop.pulses.replayCache.last()
      assertEquals(9_000L, message.at)
      assertTrue(message.json.contains("2026-11-24T10:15:02.120Z"))
      assertTrue(!message.json.contains("1999-01-01"))
      assertEquals("fresh", message.epoch)
    } finally {
      allowFresh.set(true)
      loop.close()
    }
  }

  @Test
  fun anOccupiedPulseRetriesAfterBackoff() {
    val source = script(PulseFetch.Status(409), okPulse("e", 3))
    val clock = VirtualClock()
    val loop = PulseLoop(source, clock) { 999 }
    try {
      loop.useToken("saved")
      loop.start()
      await("occupied backoff") { scheduledRetry(loop, clock, 1, source.calls) }
      assertEquals(1_000L, (loop.state.value as LinkState.Retrying).nextAttemptAt)
      clock.advanceTo(999)
      assertEquals(1, source.calls)
      clock.advanceTo(1_000)
      await("slot available") { loop.state.value is LinkState.Connected }
      assertEquals(2, source.calls)
      assertEquals("saved", source.queries.last().token)
    } finally {
      loop.close()
    }
  }

  @Test
  fun theCaptionAdvancesWithoutANewPulse() {
    val database = openTestDatabase()
    try {
      val dao = database.monitor()
      val endpoint = "10.0.0.8:56122"
      dao.replaceHost(host(endpoint))
      dao.replaceConversation(ConversationRow("c1", endpoint, "Chat", "etag", 1, true, 1L))
      val since = "2026-11-24T10:11:36.004Z"
      val serverTime = "2026-11-24T10:15:02.120Z"
      val json = """{"epoch":"epoch","rev":9,"server_time":"$serverTime","status":{"available":true,"busy":true,"sending":true,"activity":"Thinking…","activity_since":"$since","phase":"tool","status_text":"Ready"},"conversation":{"id":"c1"},"plan":{}}"""
      val source = script(okPulse("epoch", 9, json))
      val seen = parseMonitorTime(serverTime)
      val clock = VirtualClock()
      val loop = PulseLoop(source, clock) { 999 }
      try {
        loop.start()
        await("pulse") { loop.pulses.replayCache.lastOrNull()?.rev == 9L }
        val message = loop.pulses.replayCache.last()
        val ui = projectMonitor(dao, message.json, loop.state.value, seen, true)
        val phase = linkPhaseOf(ui.linkKind)
        assertEquals("Thinking…", ui.view.phase)
        assertEquals("Thinking… 3:26", screenActivity(ui, phase, seen, false))
        assertEquals("Thinking… 3:31", screenActivity(ui, phase, seen + 5_000L, false))
        assertEquals(message.json, loop.pulses.replayCache.last().json)
      } finally {
        loop.close()
      }
    } finally {
      database.close()
    }
  }

  @Test
  fun thePulseViewCarriesPublishedMsAndServerTime() {
    val json = """{"epoch":"e","rev":3,"server_time":"2026-11-24T10:15:02.120Z","published_ms":1795515302080,"status":{},"conversation":{},"plan":{}}"""
    val view = parsePulse(json)!!
    assertEquals(1_795_515_302_080L, view.publishedMs)
    assertEquals(1_795_515_302_120L, view.serverTimeMs)
    assertEquals(0L, parsePulse(envelope("e", 3))!!.publishedMs)
  }

  @Test
  fun lagUsesTheSmallestServerTimeOffsetInTheWindow() {
    // The phone clock runs 5 seconds behind the host. The first pulse had the faster trip.
    val host = 1_795_515_302_000L
    val skew = -5_000L
    val meter = LagMeter()
    meter.note(host + 1_040L + skew + 10L, host + 1_040L, host + 1_000L, 1.5)
    meter.note(host + 2_050L + skew + 60L, host + 2_050L, host + 2_000L, 2.5)
    val figures = meter.figures(host + 2_200L + skew)
    assertEquals(2, figures.samples)
    // 40 ms from publish to answer, then the fastest trip. The second adds 10 ms of hold and 50 ms of jitter.
    assertEquals(100L, figures.lastLagMs)
    assertEquals(40L, figures.medianLagMs)
    assertEquals(100L, figures.p95LagMs)
    assertEquals(2.5, figures.lastApplyMs, 0.0001)
    assertEquals(1.5, figures.medianApplyMs, 0.0001)
  }

  @Test
  fun pulseRateCoversTheLastFiveSecondsAndOldSamplesLeaveTheWindow() {
    val meter = LagMeter()
    val start = 1_000_000L
    for (index in 0 until 10) meter.note(start + index * 100L, start + index * 100L, start + index * 100L - 20L, 1.0)
    val figures = meter.figures(start + 1_000L)
    assertEquals(2.0, figures.pulsesPerSecond, 0.0001)
    assertEquals(10, figures.samples)
    val later = meter.figures(start + LagWindowMs + 1_000L)
    assertEquals(0, later.samples)
    assertEquals(0.0, later.pulsesPerSecond, 0.0001)
  }

  @Test
  fun aPulseWithoutPublishedMsCountsTowardTheRateButNotTheLag() {
    val meter = LagMeter()
    meter.note(5_000L, 5_000L, 0L, 0.8)
    val figures = meter.figures(5_100L)
    assertEquals(0, figures.samples)
    assertEquals(0.2, figures.pulsesPerSecond, 0.0001)
    assertTrue(figures.describe().contains("no published_ms"))
    meter.clear()
    assertEquals(LagFigures(), meter.figures(5_100L))
  }

  @Test
  fun nearestRankPicksTheRankAtOrAboveTheFraction() {
    val values = (1L..20L).toList()
    assertEquals(10L, nearestRank(values, 0.5))
    assertEquals(19L, nearestRank(values, 0.95))
    assertEquals(null, nearestRank(emptyList<Long>(), 0.5))
  }

  private fun assertFirstDelay(failure: PulseFetch) {
    val source = script(failure, okPulse("e", 1))
    val clock = VirtualClock()
    val loop = PulseLoop(source, clock) { 999 }
    try {
      loop.start()
      await(failure.toString()) { scheduledRetry(loop, clock, 1, source.calls) }
      assertEquals(1_000L, (loop.state.value as LinkState.Retrying).nextAttemptAt)
      val at = (loop.state.value as LinkState.Retrying).nextAttemptAt
      clock.advanceTo(at - 1)
      Thread.sleep(30)
      assertEquals(1, source.calls)
      clock.advanceTo(at)
      await("retried now=${clock.now()} state=${loop.state.value} calls=${source.calls}") { source.calls == 2 }
    } finally {
      loop.close()
    }
  }

  private fun nudgeRetriesAtOnce(nudge: (PulseLoop) -> Unit) {
    val source = script(PulseFetch.Status(503), okPulse("e", 1))
    val clock = VirtualClock()
    val loop = PulseLoop(source, clock) { 999 }
    try {
      loop.start()
      await("backoff") { scheduledRetry(loop, clock, 1, source.calls) }
      val retry = loop.state.value as LinkState.Retrying
      assertEquals(1_000L, retry.nextAttemptAt)
      nudge(loop)
      await("immediate") { loop.state.value is LinkState.Connected }
      assertEquals(0L, clock.now())
      assertEquals(2, source.calls)
    } finally {
      loop.close()
    }
  }
}

private const val ValidPulse = """{"epoch":"abc","rev":12,"status":{},"conversation":{},"plan":{}}"""

private fun envelope(epoch: String, rev: Long, serverTime: String = "2026-11-24T10:15:02.120Z"): String {
  return """{"epoch":"$epoch","rev":$rev,"server_time":"$serverTime","status":{},"conversation":{},"plan":{}}"""
}

private fun okPulse(epoch: String, rev: Long, json: String = "{}"): PulseFetch.Ok {
  val body = if (json == "{}") envelope(epoch, rev) else json
  return PulseFetch.Ok(epoch, rev, body)
}

private class StubCall(private val onCancel: () -> Unit) : Call {
  override fun cancel() = onCancel()
  override fun request(): Request = Request.Builder().url("https://monitor.test/v4/pulse").build()
  override fun execute(): Response = error("unused")
  override fun enqueue(responseCallback: Callback) {}
  override fun isExecuted(): Boolean = true
  override fun isCanceled(): Boolean = false
  override fun timeout(): Timeout = Timeout()
  override fun clone(): Call = StubCall(onCancel)
}

private class ScriptedPulse(private val script: ArrayDeque<PulseFetch>) : PulseSource {
  var calls = 0
    private set
  val queries = ArrayList<PulseQuery>()

  override fun fetch(query: PulseQuery): PulseFetch {
    synchronized(this) {
      while (script.isEmpty()) (this as Object).wait()
      calls += 1
      queries.add(query)
      return script.removeFirst()
    }
  }
}

private fun script(vararg steps: PulseFetch): ScriptedPulse {
  return ScriptedPulse(ArrayDeque(steps.toList()))
}

private fun scheduledRetry(loop: PulseLoop, clock: VirtualClock, calls: Int, seen: Int): Boolean {
  val phase = loop.state.value
  return seen >= calls && phase is LinkState.Retrying && phase.nextAttemptAt > clock.now()
}

private fun await(label: String, condition: () -> Boolean) {
  val deadline = System.nanoTime() + 3_000_000_000L
  while (!condition()) {
    if (System.nanoTime() > deadline) fail("timed out waiting for $label")
    Thread.sleep(1)
  }
}
