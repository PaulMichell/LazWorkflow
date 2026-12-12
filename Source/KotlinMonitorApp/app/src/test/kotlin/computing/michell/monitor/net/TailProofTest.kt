package computing.michell.monitor.net

/* Host-tail proofs for the phone (c) 2026 Michell Computing. */

import computing.michell.monitor.data.OutboxPending
import computing.michell.monitor.data.OutboxRow
import computing.michell.monitor.data.host
import computing.michell.monitor.data.openTestDatabase
import computing.michell.monitor.ui.model.MonitorUi
import computing.michell.monitor.ui.projectMonitor
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

class TailProofTest {
  @Test
  fun threePulseSuffixesUpdateTheTailAndLiveBlockWithNoRoomWrite() {
    val database = openTestDatabase()
    try {
      val dao = database.monitor()
      val tail = LiveTail()
      var previous = MonitorUi(showThinking = true, showTools = true)
      var body = ""
      listOf("one", " two", " three").forEach { part ->
        val start = body.toByteArray(Charsets.UTF_8).size
        body += part
        val bytes = body.toByteArray(Charsets.UTF_8).size
        val json = livePulse(bytes, start, gap = false, text = part)
        val applied = tail.apply(json)
        previous = projectMonitor(dao, json, LinkState.Connected(1L), 1L, true, previous, tail = applied, assistantEndpoint = "desk")
        assertEquals(body, applied.blocks.single().body)
        assertEquals(body, previous.live?.blocks?.single()?.body.orEmpty())
        assertNull(dao.item("answer"))
      }
    } finally {
      database.close()
    }
  }

  @Test
  fun aGapReplacesTheBody() {
    val database = openTestDatabase()
    try {
      val dao = database.monitor()
      val tail = LiveTail()
      val first = livePulse(11, 0, gap = false, text = "hello world")
      var previous = projectMonitor(dao, first, LinkState.Connected(1L), 1L, true, MonitorUi(showThinking = true), tail = tail.apply(first))
      val gap = livePulse(8, 0, gap = true, text = "replaced")
      val applied = tail.apply(gap)
      previous = projectMonitor(dao, gap, LinkState.Connected(1L), 1L, true, previous, tail = applied)
      assertEquals("replaced", applied.blocks.single().body)
      assertEquals("replaced", previous.live?.blocks?.single()?.body.orEmpty())
      assertFalse(previous.live?.blocks?.single()?.body.orEmpty().contains("hello world"))
    } finally {
      database.close()
    }
  }

  @Test
  fun aMismatchedCheckDoesNotAppend() {
    val prefix = "a".repeat(70)
    val fromValues = CopyOnWriteArrayList<String>()
    val sawZero = CountDownLatch(1)
    val release = CountDownLatch(1)
    withItemServer({ request ->
      val from = request.requestUrl?.queryParameter("from").orEmpty()
      if (request.path.orEmpty().contains("/items/")) fromValues.add(from)
      when (from) {
        "70" -> MockResponse().setBody(itemJson("STITCH", start = 10, bytes = 80))
        "0" -> {
          sawZero.countDown()
          release.await(5, TimeUnit.SECONDS)
          MockResponse().setBody(itemJson("FULLTEXT", start = 0, bytes = 8))
        }
        else -> MockResponse().setResponseCode(400)
      }
    }) { engine, database ->
      val tail = LiveTail()
      tail.apply(livePulse(prefix.length, 0, gap = false, text = prefix, itemId = "item-a"))
      val gap = gapPulse("epoch", 1, 80)
      val held = tail.apply(gap)
      assertEquals(prefix, held.blocks.single { it.id == "item-a" }.body)
      engine.onPulse(gap, held)
      assertTrue(sawZero.await(3, TimeUnit.SECONDS))
      assertEquals(listOf("70", "0"), fromValues)
      val mid = database.monitor().item("item-a")?.body
      assertFalse(mid == prefix + "STITCH")
      assertFalse(mid.orEmpty().contains("STITCH"))
      release.countDown()
      assertTrue(engine.awaitIdle())
      assertEquals("FULLTEXT", database.monitor().item("item-a")?.body.orEmpty())
      assertFalse(database.monitor().item("item-a")?.body.orEmpty().contains("STITCH"))
    }
  }

  @Test
  fun anEpochChangeClearsTheCursor() {
    val prefix = "b".repeat(70)
    val fromValues = CopyOnWriteArrayList<String>()
    withItemServer({ request ->
      val from = request.requestUrl?.queryParameter("from").orEmpty()
      if (request.path.orEmpty().contains("/items/")) fromValues.add(from)
      val text = if (from == "70") "more!" else "fresh-body"
      val start = if (from == "70") 70 else 0
      val bytes = if (from == "70") 75 else text.length
      MockResponse().setBody(itemJson(text, start, bytes))
    }) { engine, _ ->
      val tail = LiveTail()
      val seeded = tail.apply(livePulse(prefix.length, 0, gap = false, text = prefix, itemId = "item-a"))
      engine.onPulse(gapPulse("e1", 1, 80), seeded)
      assertTrue(engine.awaitIdle())
      assertEquals(listOf("70"), fromValues.toList())
      fromValues.clear()
      val cleared = tail.apply(gapPulse("e2", 2, 90))
      assertEquals("", cleared.blocks.single().body)
      engine.onPulse(gapPulse("e2", 2, 90), cleared)
      assertTrue(engine.awaitIdle())
      assertEquals(listOf("0"), fromValues.toList())
    }
  }

  @Test
  fun aCatalogueJobStartedBeforeThePulseDoesNotDelayTheTailApply() {
    val started = CountDownLatch(1)
    val release = CountDownLatch(1)
    val database = openTestDatabase()
    val server = MockWebServer()
    val client = OkHttpClient.Builder().readTimeout(10, TimeUnit.SECONDS).build()
    server.dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        if (request.path.orEmpty().contains("/turns")) {
          started.countDown()
          release.await(5, TimeUnit.SECONDS)
          return MockResponse().setBody("""{"id":"c1","etag":"e","from":0,"turns":[],"next":null}""")
        }
        return MockResponse().setResponseCode(400)
      }
    }
    server.start()
    val engine = SyncEngine(database, client, server.url("/"), "desk", clock = { 5_000L })
    try {
      engine.onPulse(historyPulse())
      assertTrue(started.await(2, TimeUnit.SECONDS))
      val tail = LiveTail()
      val json = livePulse(5, 0, gap = false, text = "hello")
      val began = System.nanoTime()
      val applied = tail.apply(json)
      val projected = projectMonitor(
        database.monitor(), json, LinkState.Connected(1L), 1L, true, MonitorUi(showThinking = true), tail = applied, assistantEndpoint = "desk"
      )
      engine.onPulse(json, applied)
      val elapsedMs = (System.nanoTime() - began) / 1_000_000
      assertTrue("tail apply waited ${elapsedMs}ms on the catalogue job", elapsedMs < 400)
      assertEquals(1, release.count)
      assertEquals("hello", applied.blocks.single().body)
      assertEquals("hello", projected.live?.blocks?.single()?.body.orEmpty())
    } finally {
      release.countDown()
      engine.close()
      server.shutdown()
      database.close()
    }
  }

  @Test
  fun projectMonitorDoesNotDeleteAnOutboxRow() {
    val database = openTestDatabase()
    try {
      val dao = database.monitor()
      dao.replaceHost(host("desk"))
      dao.replaceOutbox(OutboxRow("cmd-1", "desk", "send", """{"text":"fix this"}""", 10, OutboxPending, ""))
      val tail = LiveTail()
      val first = livePulse(4, 0, gap = false, text = "held")
      var previous = projectMonitor(dao, first, LinkState.Connected(1L), 1L, true, MonitorUi(showThinking = true), tail = tail.apply(first), assistantEndpoint = "desk")
      val second = livePulse(9, 4, gap = false, text = " more")
      previous = projectMonitor(dao, second, LinkState.Connected(1L), 2L, true, previous, tail = tail.apply(second), assistantEndpoint = "desk")
      assertEquals("held more", previous.live?.blocks?.single()?.body.orEmpty())
      assertNotNull(dao.outboxItem("cmd-1"))
      assertEquals(1, dao.outbox().size)
    } finally {
      database.close()
    }
  }

  /** Forty token pulses must not invalidate conversation, turn, or item between body flushes. */
  @Test
  fun fortySuffixPulsesWriteNoRoomRowsOutsideTheBodyFlush() {
    val database = openTestDatabase()
    val server = MockWebServer()
    val outlineReads = AtomicInteger(0)
    val otherReads = CopyOnWriteArrayList<String>()
    server.dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val path = request.path.orEmpty()
        if (path.startsWith("/v4/turns/t-live")) {
          outlineReads.incrementAndGet()
          return MockResponse().setBody(
            """{"id":"t-live","etag":"","live":true,"mode":"build","prompt":"ask","created_at":"2026-12-12T10:00:00Z",""" +
              """"error":"","items":[{"id":"answer","kind":"answer","state":"running","rev":1,"bytes":4}]}"""
          )
        }
        otherReads.add(path)
        return MockResponse().setResponseCode(400)
      }
    }
    server.start()
    val now = AtomicLong(10_000L)
    val client = OkHttpClient.Builder().readTimeout(10, TimeUnit.SECONDS).build()
    val engine = SyncEngine(database, client, server.url("/"), "desk", clock = { now.get() })
    val changes = CopyOnWriteArrayList<Set<String>>()
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    try {
      val tail = LiveTail()
      var body = "seed"
      val seed = suffixPulse(1, body, 0, body)
      engine.onPulse(seed, tail.apply(seed))
      assertTrue(engine.awaitIdle())
      assertEquals(1, outlineReads.get())
      assertEquals(1L, database.monitor().host("desk")?.lastRev)

      scope.launch {
        database.invalidationTracker.createFlow("conversation", "turn", "item").collect { changes.add(it) }
      }
      waitFor { changes.isNotEmpty() }
      Thread.sleep(300)
      changes.clear()

      for (rev in 2L..41L) {
        val start = body.toByteArray(Charsets.UTF_8).size
        val part = " w$rev"
        body += part
        now.addAndGet(5L)
        val json = suffixPulse(rev, part, start, body)
        engine.onPulse(json, tail.apply(json))
      }
      assertTrue(engine.awaitIdle())
      Thread.sleep(300)
      assertEquals("token pulses invalidated $changes", emptyList<Set<String>>(), changes.toList())
      assertEquals("the outline was read again", 1, outlineReads.get())
      assertEquals("the cursor was saved on a token pulse", 1L, database.monitor().host("desk")?.lastRev)

      now.addAndGet(600L)
      val start = body.toByteArray(Charsets.UTF_8).size
      body += " flush"
      val flush = suffixPulse(42, " flush", start, body)
      engine.onPulse(flush, tail.apply(flush))
      assertTrue(engine.awaitIdle())
      waitFor { changes.any { "item" in it } }
      assertTrue("the tracker did not see the body flush", changes.any { "item" in it })
      assertEquals(body, database.monitor().item("answer")?.body)
      assertEquals(1, outlineReads.get())
      // The one outline read may queue one GET for a block body Room lacks. Token pulses add none.
      assertTrue("unexpected reads $otherReads", otherReads.size <= 1 && otherReads.all { it.startsWith("/v4/items/answer") })
    } finally {
      scope.cancel()
      engine.close()
      server.shutdown()
      database.close()
    }
  }

  /** A flush asked for while the previous one is still writing must reach Room, not be dropped as in flight. */
  @Test
  fun aFlushRequestedWhileThePreviousOneRunsIsWritten() {
    val database = openTestDatabase()
    val server = MockWebServer()
    server.dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        if (request.path.orEmpty().startsWith("/v4/turns/t-live")) {
          return MockResponse().setBody(
            """{"id":"t-live","etag":"","live":true,"mode":"build","prompt":"ask","created_at":"2026-12-12T10:00:00Z",""" +
              """"error":"","items":[{"id":"answer","kind":"answer","state":"running","rev":1,"bytes":5}]}"""
          )
        }
        return MockResponse().setResponseCode(400)
      }
    }
    server.start()
    val now = AtomicLong(10_000L)
    val client = OkHttpClient.Builder().readTimeout(10, TimeUnit.SECONDS).build()
    val engine = SyncEngine(database, client, server.url("/"), "desk", clock = { now.get() })
    val flushes = AtomicInteger(0)
    val accepted = AtomicInteger(0)
    val firstFlushRunning = CountDownLatch(1)
    val release = CountDownLatch(1)
    engine.onBodyFlush = {
      if (flushes.incrementAndGet() == 1) {
        firstFlushRunning.countDown()
        release.await(5, TimeUnit.SECONDS)
      }
    }
    engine.onPulseAccepted = { accepted.incrementAndGet() }
    try {
      val tail = LiveTail()
      var body = "first"
      val first = suffixPulse(1, body, 0, body)
      engine.onPulse(first, tail.apply(first))
      assertTrue("the first flush did not start", firstFlushRunning.await(3, TimeUnit.SECONDS))

      now.addAndGet(600L)
      val start = body.toByteArray(Charsets.UTF_8).size
      body += " second"
      val second = suffixPulse(2, " second", start, body)
      engine.onPulse(second, tail.apply(second))
      waitFor { accepted.get() >= 2 }
      assertEquals("the second pulse was not accepted", 2, accepted.get())

      release.countDown()
      assertTrue(engine.awaitIdle())
      assertEquals(body, database.monitor().item("answer")?.body)
      assertEquals(2, flushes.get())
    } finally {
      release.countDown()
      engine.close()
      server.shutdown()
      database.close()
    }
  }

  @Test
  fun aNewCardReadsTheOutlineOnceMore() {
    val database = openTestDatabase()
    val server = MockWebServer()
    val outlineReads = AtomicInteger(0)
    server.dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        if (request.path.orEmpty().startsWith("/v4/turns/t-live")) {
          outlineReads.incrementAndGet()
          return MockResponse().setBody(
            """{"id":"t-live","etag":"","live":true,"mode":"build","prompt":"ask","created_at":"","error":"","items":[]}"""
          )
        }
        return MockResponse().setResponseCode(400)
      }
    }
    server.start()
    val client = OkHttpClient.Builder().readTimeout(10, TimeUnit.SECONDS).build()
    val engine = SyncEngine(database, client, server.url("/"), "desk", clock = { 10_000L })
    try {
      engine.onPulse(suffixPulse(1, "a", 0, "a"))
      assertTrue(engine.awaitIdle())
      engine.onPulse(suffixPulse(2, "b", 1, "ab"))
      assertTrue(engine.awaitIdle())
      assertEquals("a token read the outline again", 1, outlineReads.get())
      engine.onPulse(suffixPulse(3, "c", 2, "abc", toolCard = true))
      assertTrue(engine.awaitIdle())
      assertEquals("a new card did not read the outline", 2, outlineReads.get())
    } finally {
      engine.close()
      server.shutdown()
      database.close()
    }
  }

  /** A finished tool result too large for the pulse is sent as a gap with no text on every pulse. It is fetched once,
      fills the tool block, and the chip leaves Catching up while the answer keeps running. The outline read fails, so
      the fetch cannot come from the catalogue lane. */
  @Test
  fun aLargeFinishedToolResultInTheLiveTurnIsFetchedOnce() {
    val database = openTestDatabase()
    val server = MockWebServer()
    val toolBody = "r".repeat(40 * 1024)
    val toolReads = AtomicInteger(0)
    val otherItemReads = CopyOnWriteArrayList<String>()
    server.dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val path = request.path.orEmpty()
        if (path.startsWith("/v4/items/tool-1")) {
          toolReads.incrementAndGet()
          return MockResponse().setBody(
            """{"id":"tool-1","rev":3,"state":"done","total_bytes":${toolBody.length},"start":0,"text":${quote(toolBody)}}"""
          )
        }
        if (path.startsWith("/v4/items/")) otherItemReads.add(path)
        return MockResponse().setResponseCode(400)
      }
    }
    server.start()
    val client = OkHttpClient.Builder().readTimeout(10, TimeUnit.SECONDS).build()
    val engine = SyncEngine(database, client, server.url("/"), "desk", clock = { 10_000L })
    val tail = LiveTail()
    val latest = AtomicReference(LiveTailSnapshot.Empty)
    engine.onLiveBody = { id, body, revision, total -> tail.acceptFetch(id, body, revision, total) { latest.set(it) } }
    engine.onLiveFetch = { id, open -> tail.noteFetch(id, open) { latest.set(it) } }
    try {
      var body = ""
      for (rev in 1L..20L) {
        val start = body.toByteArray(Charsets.UTF_8).size
        val part = "w$rev "
        body += part
        val json = toolGapPulse(rev, part, start, body, toolBody.length)
        tail.apply(json) { latest.set(it) }
        engine.onPulse(json, latest.get())
        assertTrue(engine.awaitIdle())
      }
      waitFor { latest.get().blocks.firstOrNull { it.id == "tool-1" }?.body == toolBody }
      val snapshot = latest.get()
      val tool = snapshot.blocks.first { it.id == "tool-1" }
      assertEquals("the tool block has no text", toolBody.length, tool.body.length)
      assertFalse("the tool block is still waiting", tool.gap)
      assertEquals(body, snapshot.blocks.first { it.id == "answer" }.body)
      assertFalse("the chip is still Catching up", snapshot.gapOpen || !snapshot.matchesRunning)
      assertEquals("the tool result was not fetched once", 1, toolReads.get())
      assertEquals("the running answer was fetched", emptyList<String>(), otherItemReads.toList())
    } finally {
      engine.close()
      server.shutdown()
      database.close()
    }
  }

  private fun toolGapPulse(rev: Long, text: String, start: Int, body: String, toolBytes: Int): String {
    val bytes = body.toByteArray(Charsets.UTF_8).size
    return """{"epoch":"epoch","rev":$rev,"status":{"available":true,"busy":true,"sending":true,"mode":"build"},""" +
      """"conversation":{"id":"c1","title":"Chat","etag":"e","turn_count":0},""" +
      """"live":{"turn_id":"t-live","turn_index":0,"rev":1,""" +
      """"item":{"id":"answer","kind":"answer","state":"running","rev":$rev,"bytes":$bytes},""" +
      """"items":[{"id":"tool-1","kind":"tool","state":"done","title":"build","tool_name":"run_compile","revision":3,""" +
      """"bytes":$toolBytes,"text":"","gap":true,"more":false},""" +
      """{"id":"answer","kind":"answer","state":"running","title":"Reply","tool_name":"","revision":$rev,""" +
      """"bytes":$bytes,"start":$start,"text":${quote(text)},"more":false,"gap":false}]},""" +
      """"closed_turn":null,"plan":{"path":"","etag":"","running":false,"item":""},""" +
      """"lists":{"conversations":"","plans":"","tasks":""},"approval":null}"""
  }

  private fun waitFor(condition: () -> Boolean) {
    val deadline = System.currentTimeMillis() + 3_000L
    while (!condition() && System.currentTimeMillis() < deadline) Thread.sleep(10)
  }

  private fun suffixPulse(rev: Long, text: String, start: Int, body: String, toolCard: Boolean = false): String {
    val bytes = body.toByteArray(Charsets.UTF_8).size
    val tool = if (toolCard) {
      """,{"id":"tool-1","kind":"tool","state":"running","title":"build","tool_name":"run_compile","revision":1,"bytes":0}"""
    } else ""
    return """{"epoch":"epoch","rev":$rev,"status":{"available":true,"busy":true,"sending":true,"mode":"build"},""" +
      """"conversation":{"id":"c1","title":"Chat","etag":"e","turn_count":0},""" +
      """"live":{"turn_id":"t-live","turn_index":0,"rev":$rev,""" +
      """"item":{"id":"answer","kind":"answer","state":"running","rev":$rev,"bytes":$bytes},""" +
      """"items":[{"id":"answer","kind":"answer","state":"running","title":"Reply","tool_name":"","revision":$rev,""" +
      """"bytes":$bytes,"start":$start,"text":${quote(text)},"more":false,"gap":false}$tool]},""" +
      """"closed_turn":null,"plan":{"path":"","etag":"","running":false,"item":""},""" +
      """"lists":{"conversations":"","plans":"","tasks":""},"approval":null}"""
  }

  /** Item 4.7: the tail, the engine and the projection read tracked byte counts, so a pulse that adds 10 bytes to a
      1 MB body encodes only the suffix and the 64-byte check. Every UTF-8 encoding goes through liveTextEncoder. */
  @Test
  fun aTenBytePulseOnAMegabyteBodyEncodesOnlyTheSuffixAndTheCheck() {
    val body = "a".repeat(1_048_576)
    val suffix = "0123456789"
    val first = parsePulse(countedPulse(1, body.length, 0, body))
    val second = parsePulse(countedPulse(2, body.length + suffix.length, body.length, suffix))
    assertNotNull(first)
    assertNotNull(second)
    val database = openTestDatabase()
    val server = MockWebServer()
    server.dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse = MockResponse().setResponseCode(400)
    }
    server.start()
    val client = OkHttpClient.Builder().readTimeout(10, TimeUnit.SECONDS).build()
    val engine = SyncEngine(database, client, server.url("/"), "desk", clock = { 5_000L })
    val original = liveTextEncoder
    val encoded = AtomicLong()
    liveTextEncoder = { text -> original(text).also { encoded.addAndGet(it.size.toLong()) } }
    try {
      val tail = LiveTail()
      val dao = database.monitor()
      val firstTail = tail.apply(first!!)
      engine.onPulse(first, firstTail)
      assertTrue(engine.awaitIdle())
      var shown = projectMonitor(dao, first, LinkState.Connected(1L), 1L, true,
        MonitorUi(showThinking = true, showTools = true), tail = firstTail, assistantEndpoint = "desk")

      encoded.set(0L)
      val secondTail = tail.apply(second!!)
      val cursor = tail.heldCursor()
      engine.onPulse(second, secondTail)
      assertTrue(engine.awaitIdle())
      shown = projectMonitor(dao, second, LinkState.Connected(2L), 2L, true, shown, tail = secondTail, assistantEndpoint = "desk")
      val spent = encoded.get()

      assertTrue("a 10-byte pulse encoded $spent bytes", spent <= suffix.length + HeldCheckBytes)
      val whole = (body + suffix).toByteArray(Charsets.UTF_8)
      assertEquals(whole.size, cursor.bytes)
      assertEquals(monitorHash(whole, whole.size - HeldCheckBytes, HeldCheckBytes), cursor.check)
      assertEquals((body + suffix).length, shown.live?.blocks?.single()?.body?.length)
    } finally {
      liveTextEncoder = original
      engine.close()
      server.shutdown()
      database.close()
    }
  }

  @Test
  fun theHeldCheckMatchesTheWholeBodyAcrossMultiByteAppends() {
    val tail = LiveTail()
    var body = ""
    val parts = listOf("é".repeat(40), "😀".repeat(20), "x", "ü😀z", "a".repeat(70), "😀")
    parts.forEachIndexed { index, part ->
      val start = body.toByteArray(Charsets.UTF_8).size
      body += part
      val bytes = body.toByteArray(Charsets.UTF_8)
      tail.apply(countedPulse(index + 1L, bytes.size, start, part))
      val cursor = tail.heldCursor()
      val expected = if (bytes.size >= HeldCheckBytes) monitorHash(bytes, bytes.size - HeldCheckBytes, HeldCheckBytes) else ""
      assertEquals("bytes after part $index", bytes.size, cursor.bytes)
      assertEquals("check after part $index", expected, cursor.check)
    }
    val replaced = "ö".repeat(50)
    val bytes = replaced.toByteArray(Charsets.UTF_8)
    tail.apply(countedPulse(9L, bytes.size, 0, replaced, gap = true))
    val cursor = tail.heldCursor()
    assertEquals(bytes.size, cursor.bytes)
    assertEquals(monitorHash(bytes, bytes.size - HeldCheckBytes, HeldCheckBytes), cursor.check)
  }

  private fun countedPulse(rev: Long, bytes: Int, start: Int, text: String, gap: Boolean = false): String {
    return """{"epoch":"epoch","rev":$rev,"status":{"busy":true,"sending":true},""" +
      """"conversation":{"id":"c1","title":"Chat","etag":"e","turn_count":0},""" +
      """"live":{"turn_id":"t-live","turn_index":0,"rev":1,""" +
      """"item":{"id":"answer","kind":"answer","state":"running","rev":$rev,"bytes":$bytes},""" +
      """"items":[{"id":"answer","kind":"answer","state":"running","title":"Reply","revision":$rev,"bytes":$bytes,""" +
      """"start":$start,"text":"$text","gap":$gap,"more":false}]},""" +
      """"plan":{"path":"","etag":"","running":false,"item":""},"lists":{"conversations":"","plans":"","tasks":""},"approval":null}"""
  }

  private fun withItemServer(
    answer: (RecordedRequest) -> MockResponse,
    body: (SyncEngine, computing.michell.monitor.data.MonitorDatabase) -> Unit
  ) {
    val database = openTestDatabase()
    val server = MockWebServer()
    val client = OkHttpClient.Builder().readTimeout(10, TimeUnit.SECONDS).build()
    server.dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        if (request.path.orEmpty().contains("/items/")) return answer(request)
        return MockResponse().setResponseCode(400)
      }
    }
    server.start()
    val engine = SyncEngine(database, client, server.url("/"), "desk", clock = { 5_000L })
    engine.followMs = 0
    try {
      body(engine, database)
    } finally {
      engine.close()
      server.shutdown()
      database.close()
    }
  }

  private fun livePulse(bytes: Int, start: Int, gap: Boolean, text: String, itemId: String = "answer"): String {
    return """{"epoch":"epoch","rev":1,"status":{"available":true,"busy":true,"sending":true,"mode":"build","phase":"tool","status_text":"Running","activity":"Running"},"conversation":{"id":"c1","title":"Chat","etag":"etag","turn_count":1},"live":{"turn_id":"t-live","turn_index":1,"rev":1,"item":{"id":"$itemId","kind":"answer","state":"running","rev":1,"bytes":$bytes},"items":[{"id":"$itemId","kind":"answer","state":"running","title":"Reply","revision":1,"bytes":$bytes,"start":$start,"text":${quote(text)},"gap":$gap,"more":false}]},"closed_turn":null,"plan":{"path":"","etag":"","running":false,"item":""},"lists":{"conversations":"c","plans":"p","tasks":"t"},"approval":null}"""
  }

  private fun gapPulse(epoch: String, rev: Long, itemBytes: Int): String {
    return """{"epoch":"$epoch","rev":$rev,"status":{"sending":true,"busy":true},"conversation":{"id":"c1","title":"Chat","etag":"e","turn_count":0},"live":{"turn_id":"t-live","turn_index":1,"rev":$rev,"item":{"id":"item-a","kind":"answer","state":"running","rev":$rev,"bytes":$itemBytes},"items":[{"id":"item-a","kind":"answer","state":"running","revision":$rev,"bytes":$itemBytes,"text":"","gap":true,"more":false}]},"plan":{"path":"","etag":"","running":false,"item":""},"lists":{"conversations":"","plans":"","tasks":""},"approval":null}"""
  }

  private fun historyPulse(): String {
    return """{"epoch":"epoch","rev":1,"status":{"sending":false},"conversation":{"id":"c1","title":"Chat","etag":"e","turn_count":2},"live":null,"plan":{"path":"","etag":"","running":false,"item":""},"lists":{"conversations":"","plans":"","tasks":""},"approval":null}"""
  }

  private fun itemJson(text: String, start: Int, bytes: Int): String {
    return """{"id":"item-a","rev":1,"state":"running","total_bytes":$bytes,"start":$start,"text":${quote(text)}}"""
  }

  private fun quote(text: String): String {
    return buildString {
      append('"')
      text.forEach { char ->
        when (char) {
          '\\' -> append("\\\\")
          '"' -> append("\\\"")
          else -> append(char)
        }
      }
      append('"')
    }
  }
}
