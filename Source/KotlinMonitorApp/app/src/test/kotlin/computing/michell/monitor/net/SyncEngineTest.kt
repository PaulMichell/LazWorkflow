package computing.michell.monitor.net

/* Sync engine against a fake host. Unchanged pulses fetch nothing. Streaming
   stays single-flight. A stored turn replaces live rows. An epoch change keeps
   cached turns. Dropped and reordered pulses still settle on the host.
   (c) 2026 Michell Computing. */

import computing.michell.monitor.data.HostRow
import computing.michell.monitor.data.ItemRow
import computing.michell.monitor.data.PlanCacheRow
import computing.michell.monitor.ui.projectMonitor
import computing.michell.monitor.ui.model.PlanRow
import computing.michell.monitor.ui.planTabDisplay
import computing.michell.monitor.ui.approvalDelivery
import computing.michell.monitor.data.MonitorDatabase
import computing.michell.monitor.data.TurnRow
import computing.michell.monitor.data.conversation
import computing.michell.monitor.data.host
import computing.michell.monitor.data.item
import computing.michell.monitor.data.openTestDatabase
import computing.michell.monitor.data.turn
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SyncEngineTest {
  @Test
  fun aPulseWithUnchangedEtagsFetchesNothing() {
    val host = scriptHost()
    withEngine(host) { engine, server ->
      engine.onPulse(host.pulse(rev = 1))
      assertTrue(engine.awaitIdle())
      val fetched = server.requestCount
      assertTrue(fetched > 0)
      engine.onPulse(host.pulse(rev = 1))
      assertTrue(engine.awaitIdle())
      assertEquals(fetched, server.requestCount)
    }
  }

  @Test
  fun idleHeartbeatsRetryOnlyTheFailedFinalTurnAfterBackoff() {
    val host = scriptHost()
    host.turns.clear()
    host.turnCount = 0
    host.live = LiveView("t-live", 0, 4, "i-live", "thinking", "running", 3, 5)
    val requests = AtomicInteger()
    var now = 0L
    withEngine(host, retryClock = { now }, dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        if (request.path == "/v4/turns/t-live?bodies=1" && requests.incrementAndGet() == 1) {
          return MockResponse().setResponseCode(503)
        }
        return host.serve(request)
      }
    }) { fixture, server ->
      fixture.onPulse(host.pulse(rev = 1))
      assertTrue(fixture.awaitIdle())
      drain(server)

      host.live = null
      host.conversationEtag = "c-stored"
      host.turnCount = 1
      host.turns += HostTurn("t-live", 0, "t-stored", "hello", "i-live", "complete answer", 8, "done")
      fixture.onPulse(host.pulse(rev = 2))
      assertTrue(fixture.awaitIdle())
      assertEquals(listOf("/v4/turns/t-live?bodies=1"), drain(server).map { it.path })
      assertEquals(LiveTurnOutcome, fixture.databaseTurns().single().outcome)

      now = 999L
      fixture.engine.onHeartbeat(host.epoch, 2)
      assertTrue(fixture.awaitIdle())
      assertEquals(1, requests.get())

      now = 1_000L
      fixture.engine.onHeartbeat(host.epoch, 2)
      assertTrue(fixture.awaitIdle())
      assertEquals(listOf("/v4/turns/t-live?bodies=1"), drain(server).map { it.path })
      assertEquals("complete answer", fixture.databaseItems("t-live").single().body)

      val count = server.requestCount
      repeat(20) {
        now += 1_000L
        fixture.engine.onHeartbeat(host.epoch, 2)
      }
      assertTrue(fixture.awaitIdle())
      assertEquals(count, server.requestCount)
    }
  }

  @Test
  fun switchingChatsKeepsAnUncachedFinalTurnAndHistoryUnderTheOriginalConversation() {
    val first = scriptHost()
    first.turns.clear()
    first.turnCount = 0
    first.live = LiveView("a-final", 0, 1, "a-item", "answer", "running", 1, 4)
    val second = scriptHost()
    second.conversationId = "c2"
    second.listConversations = "list-after-switch"
    val finalReads = AtomicInteger()
    val historyReads = AtomicInteger()
    var now = 0L
    val finalTurn = """{"id":"a-final","etag":"a-line","live":false,"prompt":"A prompt","items":[{"id":"a-item","kind":"answer","state":"done","rev":2,"bytes":8,"body":"A answer"}]}"""
    withEngine(second, retryClock = { now }, dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val url = requireNotNull(request.requestUrl)
        return when (url.encodedPath) {
          "/v4/items/a-item" -> MockResponse().setResponseCode(503)
          "/v4/turns/a-final" -> {
            if (url.queryParameter("bodies") == "0" || finalReads.incrementAndGet() == 1) {
              MockResponse().setResponseCode(503)
            } else MockResponse().setBody(finalTurn)
          }
          "/v4/conversations" -> MockResponse().setBody("""[{"id":"c1","title":"A","current":true},{"id":"c2","title":"B","current":false}]""")
          "/v4/conversations/c1/turns" -> {
            val from = url.queryParameter("from")
            historyReads.incrementAndGet()
            val turns = if (from == "0") "[$finalTurn]" else "[]"
            MockResponse().setBody("""{"id":"c1","etag":"a-page","from":$from,"turns":$turns,"next":null}""")
          }
          else -> second.serve(request)
        }
      }
    }) { fixture, _ ->
      val dao = fixture.database.monitor()
      fixture.onPulse(first.pulse(rev = 1))
      assertTrue(fixture.awaitIdle())
      assertEquals("c1", dao.conversationsForAssistant("desk").single { it.current }.id)
      assertEquals(null, dao.turn("a-final"))

      val pulseB = second.pulse(rev = 2)
      fixture.onPulse(pulseB)
      assertTrue(fixture.awaitIdle())
      assertEquals(1, finalReads.get())
      assertEquals("c2", dao.conversationsForAssistant("desk").single { it.current }.id)

      now = 1_000L
      fixture.engine.onHeartbeat(second.epoch, 2)
      assertTrue(fixture.awaitIdle())
      assertEquals(2, finalReads.get())
      assertEquals("a-final", dao.turnsForAssistant("desk", "c1").single().id)
      assertEquals("A answer", dao.items("a-final").single().body)
      assertTrue(dao.turnsForAssistant("desk", "c2").none { it.id == "a-final" })

      fixture.engine.scrollToHistory("c1")
      assertTrue(fixture.awaitIdle())
      assertEquals(1, historyReads.get())
      assertEquals(listOf("a-final"), dao.turnsForAssistant("desk", "c1").map { it.id })
      assertEquals("c2", dao.conversationsForAssistant("desk").single { it.current }.id)
      val live = projectMonitor(dao, pulseB, LinkState.Connected(0), 0, true, assistantEndpoint = "desk")
      assertEquals("c2", live.conversationId)
      assertEquals(listOf("c2"), live.conversationChoices.filter { it.current }.map { it.id })
      val reviewed = projectMonitor(dao, "", LinkState.Stopped, 0, true, reviewedId = "c1", assistantEndpoint = "desk")
      assertEquals("c2", reviewed.conversationCurrent)
      assertEquals("a-final", reviewed.turns.single().id)
    }
  }

  /** The host lists a chat with the same etag its turns page has. Being listed is not the same as having its turns. */
  @Test
  fun aListedChatReopenedOnTheDesktopStillGetsItsTurns() {
    val first = scriptHost()
    val second = scriptHost()
    second.conversationId = "c2"
    second.conversationEtag = "c2-page"
    second.listConversations = "lc-3"
    second.turns.clear()
    second.turns += HostTurn("b0", 0, "b0", "B prompt", "bi0", "B answer", 1, "done")
    second.turnCount = 1
    withEngine(first, dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val path = request.requestUrl?.encodedPath.orEmpty()
        if (path == "/v4/conversations") return MockResponse().setBody(
          """[{"id":"c1","title":"A","created_at":"2026-12-27T11:20:01Z","turn_count":2,"etag":"c-final"},{"id":"c2","title":"B","created_at":"2026-12-26T09:00:00Z","turn_count":1,"etag":"c2-page"}]"""
        )
        if (path != "/v4/conversations/c2/turns") return first.serve(request)
        if (request.getHeader("If-None-Match").orEmpty().contains("c2-page")) return MockResponse().setResponseCode(304)
        return second.serve(request)
      }
    }) { fixture, _ ->
      val dao = fixture.database.monitor()
      fixture.onPulse(first.pulse(rev = 1))
      assertTrue(fixture.awaitIdle())
      first.listConversations = "lc-2"
      fixture.onPulse(first.pulse(rev = 2))
      assertTrue(fixture.awaitIdle())
      fixture.onPulse(second.pulse(rev = 3))
      assertTrue(fixture.awaitIdle())
      assertEquals(listOf("b0"), dao.turnsForAssistant("desk", "c2").map { it.id })
    }
  }

  /** The desktop's address changed, or its project was copied. The turns are its own, whichever address cached them first. */
  @Test
  fun aChatCachedUnderAnotherAddressIsShownWhenTheDesktopSwitchesToIt() {
    val first = scriptHost()
    val second = scriptHost()
    second.conversationId = "c2"
    second.turns.clear()
    second.turns += HostTurn("b0", 0, "b0", "B prompt", "bi0", "B answer", 1, "done")
    second.turnCount = 1
    withEngine(first, dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse =
        (if (request.path.orEmpty().startsWith("/v4/conversations/c2/")) second else first).serve(request)
    }) { fixture, _ ->
      val dao = fixture.database.monitor()
      dao.replaceHost(host("old-address"))
      dao.replaceConversation(conversation("c2", updatedAt = 1, title = "B").copy(host = "old-address"))
      dao.replaceTurn(turn("b0", index = 0, prompt = "B prompt", conversationId = "c2", host = "old-address").copy(etag = "b0"))
      dao.replaceItem(item("bi0", ordinal = 0, title = "B answer", turnId = "b0"))
      fixture.onPulse(first.pulse(rev = 1))
      assertTrue(fixture.awaitIdle())
      val pulse = second.pulse(rev = 2)
      fixture.onPulse(pulse)
      assertTrue(fixture.awaitIdle())
      val shown = projectMonitor(dao, pulse, LinkState.Connected(0), 0, true, assistantEndpoint = "desk")
      assertEquals(listOf("b0"), shown.turns.map { it.id })
      assertEquals("B answer", shown.turns.single().blocks.single { it.kind == "answer" }.body)
    }
  }

  /** The phone keeps the last answer it streamed until Room has it. That answer belongs to its own chat only. */
  @Test
  fun aSwitchAfterALiveAnswerShowsOnlyTheNewChat() {
    val first = scriptHost()
    first.turns.clear()
    first.turnCount = 0
    first.live = LiveView("a0", 0, 1, "ai0", "answer", "running", 1, 8)
    val second = scriptHost()
    second.conversationId = "c2"
    withEngine(first, dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        if (request.path.orEmpty().startsWith("/v4/conversations/c2/")) return second.serve(request)
        return if (request.path.orEmpty().startsWith("/v4/turns/")) MockResponse().setResponseCode(503) else first.serve(request)
      }
    }) { fixture, _ ->
      val dao = fixture.database.monitor()
      val tail = LiveTail()
      val streamed = first.pulse(
        rev = 1, items = """[{"id":"ai0","kind":"answer","state":"running","revision":1,"bytes":8,"start":0,"text":"A answer","gap":true,"more":false}]"""
      )
      fixture.onPulse(streamed, tail.apply(streamed))
      assertTrue(fixture.awaitIdle())
      val pulse = second.pulse(rev = 2)
      val held = tail.apply(pulse)
      fixture.onPulse(pulse, held)
      assertTrue(fixture.awaitIdle())
      assertEquals(listOf("t0", "t1"), dao.turnsForAssistant("desk", "c2").map { it.id })
      assertEquals("c1", dao.turn("a0")?.conversationId)
      val shown = projectMonitor(dao, pulse, LinkState.Connected(0), 0, true, assistantEndpoint = "desk", tail = held)
      assertEquals(listOf("t0", "t1"), shown.turns.map { it.id })
    }
  }

  /** An earlier app stored the listed etag. Its chats must not stay empty after the update. */
  @Test
  fun aChatLeftEmptyByAStoredListEtagIsReadInFull() {
    val host = scriptHost()
    withEngine(host, dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val turns = request.requestUrl?.encodedPath == "/v4/conversations/c1/turns"
        if (turns && request.getHeader("If-None-Match").orEmpty().contains("c-final")) return MockResponse().setResponseCode(304)
        return host.serve(request)
      }
    }) { fixture, _ ->
      val dao = fixture.database.monitor()
      dao.replaceHost(host("desk"))
      dao.replaceConversation(conversation("c1", updatedAt = 1, title = "Chat").copy(host = "desk", etag = "c-final", turnCount = 2))
      fixture.onPulse(host.pulse(rev = 1))
      assertTrue(fixture.awaitIdle())
      assertEquals(listOf("t0", "t1"), dao.turnsForAssistant("desk", "c1").map { it.id })
    }
  }

  @Test
  fun aPlanClosedOnTheDesktopStaysClosedWhenTheAppStartsOffline() {
    val host = scriptHost()
    withEngine(host) { fixture, _ ->
      val dao = fixture.database.monitor()
      fun offlineStart() = projectMonitor(dao, "", LinkState.Stopped, 0, true, assistantEndpoint = "desk")
      fixture.onPulse(host.pulse(rev = 1))
      assertTrue(fixture.awaitIdle())
      assertEquals("Documents/Plan.md", offlineStart().planPath)

      host.planPath = ""
      host.planEtag = ""
      // No assistant window: the empty path is not a closed plan.
      fixture.onPulse(host.pulse(rev = 2))
      assertTrue(fixture.awaitIdle())
      assertEquals("Documents/Plan.md", offlineStart().planPath)

      fixture.onPulse(host.pulse(rev = 3).replace("\"status\":{", "\"status\":{\"available\":true,"))
      assertTrue(fixture.awaitIdle())
      val closed = offlineStart()
      assertEquals("", closed.planPath)
      assertTrue(closed.planRows.isEmpty())
      assertTrue(closed.planChoices.any { it.path == "Documents/Plan.md" })
    }
  }

  /** The list lands in Room after the pulse that named it was painted. The menu must still take it up. */
  @Test
  fun aListStoredAfterItsPulseReachesTheMenu() {
    val host = scriptHost()
    withEngine(host) { fixture, _ ->
      val dao = fixture.database.monitor()
      val pulse = host.pulse(rev = 1)
      fixture.onPulse(pulse)
      assertTrue(fixture.awaitIdle())
      fun paint(previous: computing.michell.monitor.ui.model.MonitorUi) = projectMonitor(
        dao, pulse, LinkState.Connected(0), 0, true, previous, assistantEndpoint = "desk", tail = LiveTailSnapshot.Empty
      )
      val before = paint(computing.michell.monitor.ui.model.MonitorUi())
      dao.replaceConversation(conversation("c9", updatedAt = 1, title = "Late").copy(host = "desk"))
      assertEquals(before.conversationChoices.map { it.id } + "c9", paint(before).conversationChoices.map { it.id })
    }
  }

  /** The current chat is first stored from a pulse, which has no creation time. The list gives it one. */
  @Test
  fun theListDatesAndOrdersChatsByCreationLikeTheDesktop() {
    val host = scriptHost()
    withEngine(host, clock = { parseMonitorTime("2026-12-28T10:00:00Z") }, dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        if (request.path == "/v4/conversations") return MockResponse().setBody(
          """[{"id":"c1","title":"Older","created_at":"2026-12-20T09:00:00Z"},{"id":"c2","title":"Newer","created_at":"2026-12-27T11:20:01Z"},{"id":"c3","title":"Oldest","created_at":"2026-12-01T09:00:00Z"}]"""
        )
        return host.serve(request)
      }
    }) { fixture, _ ->
      fixture.onPulse(host.pulse(rev = 1))
      assertTrue(fixture.awaitIdle())
      val rows = fixture.database.monitor().conversationsForAssistant("desk")
      assertEquals(listOf("c2", "c1", "c3"), rows.map { it.id })
      assertEquals(parseMonitorTime("2026-12-20T09:00:00Z"), rows.single { it.id == "c1" }.updatedAt)
    }
  }

  @Test
  fun aHistoryPageRepairsTheOwnerOfAnAlreadyCachedTurnWithoutSelectingIt() {
    val host = scriptHost()
    withEngine(host) { fixture, _ ->
      val dao = fixture.database.monitor()
      dao.replaceHost(host("desk"))
      dao.replaceConversation(conversation("c2", updatedAt = 1, title = "B", current = true).copy(host = "desk"))
      dao.replaceTurn(turn("t0", index = 0, prompt = "first", conversationId = "c2", host = "desk").copy(etag = "t0"))
      fixture.engine.scrollToHistory("c1")
      assertTrue(fixture.awaitIdle())
      assertEquals(listOf("t0", "t1"), dao.turnsForAssistant("desk", "c1").map { it.id })
      assertTrue(dao.turnsForAssistant("desk", "c2").isEmpty())
      assertEquals("c2", dao.conversationsForAssistant("desk").single { it.current }.id)
    }
  }

  @Test
  fun aHundredPulsesDuringStreamingNeverOverlapItemRequests() {
    val host = scriptHost()
    host.live = LiveView("t-live", 1, 4, "i-live", "thinking", "running", 9, 4)
    val hold = CountDownLatch(1)
    val started = AtomicInteger()
    val inFlight = AtomicInteger()
    val maxInFlight = AtomicInteger()
    withEngine(host, dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        if (request.path.orEmpty().contains("/v4/items/")) {
          val now = inFlight.incrementAndGet()
          maxInFlight.updateAndGet { current -> maxOf(current, now) }
          started.incrementAndGet()
          if (!hold.await(8, TimeUnit.SECONDS)) return MockResponse().setResponseCode(500)
          inFlight.decrementAndGet()
        }
        return host.serve(request)
      }
    }) { engine, _ ->
      engine.onPulse(host.pulse(rev = 3))
      awaitStarted(started)
      repeat(99) { engine.onPulse(host.pulse(rev = 3)) }
      Thread.sleep(300)
      assertEquals(1, started.get())
      assertEquals(1, maxInFlight.get())
      hold.countDown()
      assertTrue(engine.awaitIdle(8_000))
      assertEquals(1, maxInFlight.get())
    }
  }

  @Test
  fun liveToStoredMakesOneTurnFetchAndLeavesNoLiveRows() {
    val host = scriptHost()
    host.turns.clear()
    host.conversationEtag = "c-live"
    host.turnCount = 0
    host.live = LiveView("t-live", 0, 4, "i-live", "thinking", "running", 3, 5)
    withEngine(host) { engine, server ->
      engine.onPulse(host.pulse(rev = 1))
      assertTrue(engine.awaitIdle())
      assertTrue(engine.databaseTurns().any { it.outcome == LiveTurnOutcome })
      drain(server)
      host.live = null
      host.conversationEtag = "c-stored"
      host.turnCount = 1
      host.turns += HostTurn("t-live", 0, "t-stored", "hello", "i-live", "stored answer", 8, "done")
      engine.onPulse(host.pulse(rev = 2))
      assertTrue(engine.awaitIdle())
      val turnFetches = drain(server)
      assertEquals(1, turnFetches.size)
      assertTrue(turnFetches.single().path.orEmpty().startsWith("/v4/turns/t-live"))
      assertFalse(turnFetches.single().path.orEmpty().contains("bodies=0"))
      assertTrue(engine.databaseTurns().none { it.outcome == LiveTurnOutcome })
      assertEquals("stored answer", engine.databaseItems("t-live").single().body)
    }
  }

  @Test
  fun aTurnLiveUnderTheOldMarkerIsStoredAfterTheStoredTurns() {
    val host = scriptHost()
    host.live = LiveView("t-live", -2, 4, "i-live", "thinking", "running", 3, 5)
    withEngine(host) { engine, _ ->
      engine.onPulse(host.pulse(rev = 1))
      assertTrue(engine.awaitIdle())
      host.live = null
      host.conversationEtag = "c-stored"
      host.turnCount = 3
      host.turns += HostTurn("t-live", 2, "t-stored", "hello", "i-live", "stored answer", 8, "done")
      engine.onPulse(host.pulse(rev = 2))
      assertTrue(engine.awaitIdle())
      val stored = engine.databaseTurns().single { it.id == "t-live" }
      assertEquals("t-stored", stored.etag)
      assertEquals(2, stored.index)
      assertTrue(engine.databaseTurns().none { it.index < 0 })
    }
  }

  @Test
  fun aPageReadMovesATurnStoredUnderTheOldMarker() {
    val host = scriptHost()
    withEngine(host) { fixture, _ ->
      val dao = fixture.database.monitor()
      dao.replaceHost(host("desk"))
      dao.replaceConversation(conversation("c1", updatedAt = 1, title = "Chat", current = true).copy(host = "desk"))
      dao.replaceTurn(turn("t0", index = 0, prompt = "first", conversationId = "c1", host = "desk").copy(etag = "t0"))
      dao.replaceTurn(turn("t1", index = -2, prompt = "second", conversationId = "c1", host = "desk").copy(etag = "t1"))
      fixture.engine.onPulse(host.pulse(rev = 1))
      assertTrue(fixture.awaitIdle())
      val turns = dao.turnsForAssistant("desk", "c1")
      assertEquals(listOf("t0", "t1"), turns.map { it.id })
      assertEquals(listOf(0, 1), turns.map { it.index })
    }
  }

  @Test
  fun anEpochChangeKeepsCachedStoredTurns() {
    val database = openTestDatabase()
    val server = MockWebServer()
    val client = testClient()
    try {
      val dao = database.monitor()
      dao.replaceHost(host("desk", rev = 1).copy(lastEpoch = "epoch-a"))
      dao.replaceConversation(conversation("c1", updatedAt = 1, title = "Chat", current = true).copy(
        host = "desk", etag = "c-same", turnCount = 1
      ))
      dao.replaceTurn(turn("t0", index = 0, prompt = "keep me", conversationId = "c1", host = "desk").copy(etag = "keep"))
      dao.replaceItem(item("i0", ordinal = 0, title = "cached", turnId = "t0").copy(body = "cached-body", epoch = "epoch-a"))
      server.start()
      val script = scriptHost()
      script.epoch = "epoch-a"
      script.conversationEtag = "c-same"
      script.turnCount = 1
      script.turns.clear()
      script.turns += HostTurn("t0", 0, "keep", "keep me", "i0", "replaced-body", 1, "done")
      script.live = LiveView("t-live", 1, 5, "i-live", "thinking", "running", 5, 4)
      server.dispatcher = object : Dispatcher() {
        override fun dispatch(request: RecordedRequest): MockResponse = script.serve(request)
      }
      val engine = SyncEngine(database, client, server.url("/"), "desk", clock = { 1_000L })
      try {
        engine.onPulse(script.pulse(rev = 2))
        assertTrue(engine.awaitIdle())
        drain(server)
        script.epoch = "epoch-b"
        engine.onPulse(script.pulse(rev = 1))
        assertTrue(engine.awaitIdle())
        val epochPaths = drain(server).map { it.path.orEmpty() }
        assertTrue(epochPaths.any { it.contains("/conversations/c1/turns") && it.contains("from=0") })
        assertEquals("cached-body", dao.items("t0").single().body)
        assertEquals("keep me", dao.turns("c1").single { it.id == "t0" }.prompt)
        assertEquals("keep", dao.turn("t0")?.etag)
      } finally {
        engine.close()
      }
    } finally {
      server.shutdown()
      client.dispatcher.executorService.shutdown()
      database.close()
    }
  }

  @Test
  fun aLaterPageIsRequestedByCursor() {
    val host = scriptHost()
    host.pageSize = 1
    host.turnCount = 2
    withEngine(host) { engine, server ->
      engine.onPulse(host.pulse(rev = 1))
      assertTrue(engine.awaitIdle())
      val paths = drain(server).map { it.path.orEmpty() }
      assertTrue(paths.any { it.contains("/conversations/c1/turns") && it.contains("from=0") && it.contains("max_bytes=") })
      assertTrue(paths.any { it.contains("/conversations/c1/turns") && it.contains("from=1") })
      assertEquals(listOf("t0", "t1"), engine.databaseTurns().map { it.id })
    }
  }

  @Test
  fun aNotModifiedPageLeavesTheCachedTurns() {
    val database = openTestDatabase()
    val server = MockWebServer()
    val client = testClient()
    try {
      val dao = database.monitor()
      dao.replaceHost(host("desk", rev = 1).copy(lastEpoch = "epoch-a"))
      dao.replaceConversation(conversation("c1", updatedAt = 1, title = "Chat", current = true).copy(
        host = "desk", etag = "page-etag", turnCount = 1
      ))
      dao.replaceTurn(turn("t0", index = 0, prompt = "keep me", conversationId = "c1", host = "desk").copy(etag = "keep"))
      dao.replaceItem(item("i0", ordinal = 0, title = "cached", turnId = "t0").copy(body = "cached-body", epoch = "epoch-a"))
      server.start()
      val script = scriptHost()
      script.epoch = "epoch-b"
      script.conversationEtag = "page-etag"
      script.turnCount = 1
      script.turns.clear()
      script.turns += HostTurn("t0", 0, "keep", "replaced", "i0", "replaced-body", 1, "done")
      server.dispatcher = object : Dispatcher() {
        override fun dispatch(request: RecordedRequest): MockResponse {
          val validator = request.getHeader("If-None-Match").orEmpty()
          if (request.path.orEmpty().contains("/turns") && validator.contains("page-etag")) {
            return MockResponse().setResponseCode(304)
          }
          return script.serve(request)
        }
      }
      val engine = SyncEngine(database, client, server.url("/"), "desk", clock = { 1_000L })
      try {
        engine.onPulse(script.pulse(rev = 1))
        assertTrue(engine.awaitIdle())
        val paths = drain(server).map { it.path.orEmpty() }
        assertTrue(paths.any { it.contains("/conversations/c1/turns") && it.contains("from=0") })
        assertEquals("cached-body", dao.items("t0").single().body)
        assertEquals("keep me", dao.turns("c1").single { it.id == "t0" }.prompt)
        assertEquals("keep", dao.turn("t0")?.etag)
      } finally {
        engine.close()
      }
    } finally {
      server.shutdown()
      client.dispatcher.executorService.shutdown()
      database.close()
    }
  }

  @Test
  fun aFaultScriptEndsWithRoomMatchingTheHost() {
    val script = scriptHost()
    val pulses = ArrayList<String>()
    script.turnCount = 1
    script.turns.clear()
    script.turns += script.turnsTemplate[0]
    pulses += script.pulse(rev = 1)
    script.live = LiveView("t1", 1, 2, "i1", "thinking", "running", 1, 2)
    pulses += script.pulse(rev = 2)
    script.live = script.live?.copy(itemRev = 4, bytes = 8)
    pulses += script.pulse(rev = 3)
    script.epoch = "e2"
    pulses += script.pulse(rev = 4)
    script.live = null
    script.turnCount = 2
    script.conversationEtag = "c-final"
    script.turns.clear()
    script.turns += script.turnsTemplate
    pulses += script.pulse(rev = 5)
    script.planEtag = "plan-final"
    script.planDocument = "# Done\n"
    pulses += script.pulse(rev = 6)
    val random = java.util.Random(20261124)
    val mixed = pulses.toMutableList()
    mixed.shuffle(random)
    repeat(4) { mixed.add(random.nextInt(mixed.size), pulses[random.nextInt(pulses.lastIndex)]) }
    repeat(12) { mixed += pulses.last() }
    val drops = AtomicInteger()
    withEngine(script, dropEveryThird = drops) { engine, _ ->
      engine.setPlanScreenOpen(true)
      for (pulse in mixed) {
        engine.onPulse(pulse)
        assertTrue("sync did not settle", engine.awaitIdle(8_000))
      }
      assertRoomMatches(engine, script)
      assertTrue(drops.get() > 0)
    }
  }

  @Test
  fun anItemSwitchDoesNotStoreTheOtherItem() {
    val host = scriptHost()
    host.turns.clear()
    host.turnCount = 0
    host.conversationEtag = "c-live"
    host.live = LiveView("t-live", 0, 1, "item-a", "thinking", "running", 1, 4)
    withEngine(host, dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val path = request.path.orEmpty()
        if (path.contains("/v4/items/item-a")) {
          return MockResponse().setBody("""{"id":"item-b","rev":9,"state":"running","total_bytes":4,"start":0,"text":"beta"}""")
        }
        if (path.contains("/v4/turns/t-live") && path.contains("bodies=0")) {
          val item = host.live?.itemId ?: "item-a"
          return MockResponse().setBody(
            """{"id":"t-live","etag":"","live":true,"mode":"build","prompt":"ask","created_at":"2026-11-24T10:15:02.120Z","error":"","items":[{"id":${js(item)},"kind":"thinking","state":"running","title":"Thinking","tool_name":"","rev":1,"duration_ms":0,"bytes":4}]}"""
          )
        }
        return host.serve(request)
      }
    }) { engine, _ ->
      engine.onPulse(host.pulse(rev = 1))
      assertTrue(engine.awaitIdle())
      assertTrue(engine.databaseItems("t-live").none { it.body == "beta" })
      host.live = LiveView("t-live", 0, 2, "item-b", "answer", "running", 3, 4)
      engine.onPulse(host.pulse(rev = 2))
      assertTrue(engine.awaitIdle())
      val items = engine.databaseItems("t-live")
      assertTrue(items.none { it.id == "item-a" })
      assertTrue(items.none { it.body == "beta" })
      assertEquals("item-b", items.single().id)
    }
  }

  @Test
  fun aNewBlockKeepsTheBodyFetchedBeforeItsOutline() {
    val host = scriptHost()
    host.turns.clear()
    host.turnCount = 0
    val first = HostTurn("t-live", 0, "", "", "first", "first body", 1, "done")
    val second = first.copy(itemId = "second", body = "second body", state = "running")
    var blocks = listOf(first)
    withEngine(host, dispatcher = liveBlocks(host, { blocks })) { fixture, _ ->
      host.live = liveBlock(first, 1)
      fixture.onPulse(host.pulse(rev = 1))
      assertTrue(fixture.awaitIdle())
      blocks = listOf(first, second)
      host.live = liveBlock(second, 2)
      val pulse = host.pulse(rev = 2)
      fixture.onPulse(pulse)
      assertTrue(fixture.awaitIdle())
      assertEquals(listOf("first body", "second body"), shownLiveBodies(fixture, pulse))
      assertEquals(listOf(0, 1), fixture.databaseItems("t-live").map { it.ordinal })
    }
  }

  @Test
  fun anOutlinePreservesTheDownloadedRevisionAndAnOlderLiveBlockCanStillBeRetried() {
    val host = scriptHost()
    host.turns.clear()
    host.turnCount = 0
    var now = 0L
    var missNextTail = false
    val first = HostTurn("t-live", 0, "", "", "first", "old body", 1, "running")
    val updated = first.copy(body = "new body", revision = 2, state = "done")
    val second = first.copy(itemId = "second", body = "second body")
    var blocks = listOf(first)
    withEngine(host, retryClock = { now }, dispatcher = liveBlocks(host, { blocks }) { id ->
      (missNextTail && id == first.itemId).also { if (it) missNextTail = false }
    }) { fixture, _ ->
      host.live = liveBlock(first, 1)
      fixture.onPulse(host.pulse(rev = 1))
      assertTrue(fixture.awaitIdle())

      blocks = listOf(updated)
      missNextTail = true
      host.live = liveBlock(updated, 2)
      fixture.onPulse(host.pulse(rev = 2))
      assertTrue(fixture.awaitIdle())
      val stale = fixture.databaseItems("t-live").single()
      assertEquals(2L, stale.revision)
      assertEquals(1L, stale.bodyRevision)
      assertEquals("old body", stale.body)

      blocks = listOf(updated, second)
      host.live = liveBlock(second, 3)
      val pulse = host.pulse(rev = 3)
      fixture.onPulse(pulse)
      assertTrue(fixture.awaitIdle())
      now = 1_000L
      fixture.engine.onHeartbeat(host.epoch, 3)
      assertTrue(fixture.awaitIdle())
      assertEquals(listOf("new body", "second body"), shownLiveBodies(fixture, pulse))
      assertEquals(2L, fixture.databaseItems("t-live").first().bodyRevision)
    }
  }

  @Test
  fun aSameLengthRewriteFetchesTheWholeBodyEvenWhenItsSuffixMatches() {
    val host = scriptHost()
    host.turns.clear()
    host.turnCount = 0
    val old = HostTurn("t-live", 0, "", "", "rewritten", "a" + "x".repeat(64), 1, "running")
    val rewritten = old.copy(body = "b" + "x".repeat(64), revision = 2)
    var current = old
    val fromValues = mutableListOf<String?>()
    val dispatcher = liveBlocks(host, { listOf(current) })
    withEngine(host, dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val url = request.requestUrl
        if (url?.encodedPath == "/v4/items/rewritten") {
          val from = url.queryParameter("from")
          fromValues += from
          if (from == "65") return MockResponse().setBody(
            """{"id":"rewritten","rev":2,"state":"running","total_bytes":65,"start":65,"text":""}"""
          )
        }
        return dispatcher.dispatch(request)
      }
    }) { fixture, _ ->
      host.live = liveBlock(old, 1)
      fixture.onPulse(host.pulse(rev = 1))
      assertTrue(fixture.awaitIdle())
      current = rewritten
      host.live = liveBlock(rewritten, 2)
      val pulse = host.pulse(rev = 2)
      fixture.onPulse(pulse)
      assertTrue(fixture.awaitIdle())
      assertEquals(listOf("0", "0"), fromValues)
      assertEquals(listOf(rewritten.body), shownLiveBodies(fixture, pulse))
    }
  }

  @Test
  fun aUtf8TailIsStoredAtTheReturnedBoundary() {
    assertEquals("café", mergeTail("caf", 3, "é"))
    assertFalse(bodyPositionMatches(4, 10))
    val host = scriptHost()
    host.turns.clear()
    host.turnCount = 0
    host.live = LiveView("t-live", 0, 2, "item-a", "answer", "running", 4, 66)
    val database = openTestDatabase()
    val server = MockWebServer()
    val client = testClient()
    try {
      val dao = database.monitor()
      dao.replaceHost(host("desk", rev = 1).copy(lastEpoch = "e1"))
      dao.replaceConversation(conversation("c1", updatedAt = 1, title = "Chat", current = true).copy(host = "desk", turnCount = 0))
      dao.replaceTurn(turn("t-live", index = 0, prompt = "ask", conversationId = "c1", host = "desk").copy(etag = "", outcome = LiveTurnOutcome))
      val prefix = "a".repeat(65)
      dao.replaceItem(item("item-a", ordinal = 0, title = "Answer", turnId = "t-live").copy(
        body = prefix, byteLength = 65, epoch = "e1", bodyRevision = 3
      ))
      server.dispatcher = object : Dispatcher() {
        override fun dispatch(request: RecordedRequest): MockResponse {
          val path = request.path.orEmpty()
          if (path.contains("/v4/items/item-a")) {
            return MockResponse().setBody("""{"id":"item-a","rev":4,"state":"running","total_bytes":66,"start":64,"text":"é"}""")
          }
          if (path.contains("/v4/turns/")) {
            return MockResponse().setBody("""{"id":"t-live","etag":"","live":true,"prompt":"ask","items":[{"id":"item-a","kind":"answer","state":"running","rev":4,"bytes":5}]}""")
          }
          return host.serve(request)
        }
      }
      server.start()
      val engine = SyncEngine(database, client, server.url("/"), "desk", clock = { 5_000L })
      try {
        engine.onPulse(host.pulse(rev = 2))
        assertTrue(engine.awaitIdle())
        assertEquals(prefix.dropLast(1) + "é", dao.item("item-a")?.body)
      } finally {
        engine.close()
      }
    } finally {
      server.shutdown()
      client.dispatcher.executorService.shutdown()
      database.close()
    }
  }

  @Test
  fun aFailedBodyFetchIsFollowedByAGoodOutline() {
    val host = scriptHost()
    host.turns.clear()
    host.turnCount = 0
    host.live = LiveView("t-live", 0, 3, "item-a", "tool", "running", 2, 0)
    withEngine(host, dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val path = request.path.orEmpty()
        if (path.contains("/v4/items/")) return MockResponse().setResponseCode(500)
        if (path.contains("/v4/turns/t-live")) {
          return MockResponse().setBody(
            """{"id":"t-live","etag":"","live":true,"prompt":"ask","items":[{"id":"item-a","kind":"tool","state":"running","title":"Search","tool_name":"grep","rev":2,"duration_ms":15,"bytes":0,"images":[{"id":"img-1","name":"shot.png"}]}]}"""
          )
        }
        return host.serve(request)
      }
    }) { engine, _ ->
      engine.onPulse(host.pulse(rev = 1))
      assertTrue(engine.awaitIdle())
      val item = engine.databaseItems("t-live").single()
      assertEquals("Search", item.title)
      assertEquals("grep", item.toolName)
      assertEquals(15, item.durationMs)
      assertEquals("", item.body)
      assertEquals("img-1", engine.database.monitor().image("img-1")?.id)
      assertEquals("shot.png", engine.database.monitor().image("img-1")?.name)
    }
  }

  @Test
  fun aFinishedTurnIsRetriedUntilTheStoredLineExists() {
    val host = scriptHost()
    host.turns.clear()
    host.turnCount = 0
    host.conversationEtag = "c-live"
    host.live = LiveView("t-live", 0, 1, "item-a", "thinking", "running", 1, 4)
    val storedHits = AtomicInteger()
    withEngine(host, dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val path = request.path.orEmpty()
        if (path.contains("/v4/turns/t-live") && path.contains("bodies=1")) {
          if (storedHits.incrementAndGet() == 1) return MockResponse().setResponseCode(404)
          return MockResponse().setBody(
            """{"id":"t-live","etag":"stored-line","live":false,"prompt":"ask","items":[{"id":"item-stored","kind":"answer","state":"done","title":"Answer","rev":8,"bytes":6,"body":"stored"}]}"""
          )
        }
        return host.serve(request)
      }
    }) { engine, server ->
      engine.onPulse(host.pulse(rev = 1))
      assertTrue(engine.awaitIdle())
      assertTrue(engine.databaseTurns().any { it.outcome == LiveTurnOutcome })
      drain(server)
      host.live = null
      engine.onPulse(host.pulse(rev = 2))
      assertTrue(engine.awaitIdle())
      assertEquals(1, storedHits.get())
      assertTrue(engine.databaseTurns().any { it.outcome == LiveTurnOutcome })
      engine.onPulse(host.pulse(rev = 3))
      assertTrue(engine.awaitIdle())
      assertTrue(storedHits.get() >= 2)
      assertTrue(engine.databaseTurns().none { it.outcome == LiveTurnOutcome })
      assertEquals("stored", engine.databaseItems("t-live").single().body)
      assertTrue(engine.databaseItems("t-live").none { it.id == "item-a" })
    }
  }

  @Test
  fun theFourRoutesAreStoredForTheConfiguredAssistant() {
    val plans = """{"kind":"plans","items":[{"path":"Documents/Plan.md","title":"Plan"}]}"""
    val tasks = """{"kind":"tasks","items":[{"id":"task-1","title":"Review","needs_note":false}]}"""
    val plan = """{"path":"Documents/Plan.md","title":"Plan","etag":"etag-plan","running":true,"rows":[{"index":1,"title":"Review"}]}"""
    val document = "# Plan\n"
    val approvalCalls = AtomicInteger()
    withEngine(scriptHost(), dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val path = request.path.orEmpty().substringBefore('?')
        return when (path) {
          "/v4/plan" -> MockResponse().setBody(plan)
          "/v4/plan/document" -> MockResponse().setBody(document)
          "/v4/plans" -> MockResponse().setBody(plans)
          "/v4/tasks" -> MockResponse().setBody(tasks)
          "/v4/approval" -> {
            val id = if (approvalCalls.incrementAndGet() == 1) "tool-1" else "other"
            MockResponse().setBody("""{"id":"$id","tool_name":"run_build","summary":"Run","mode_caption":"Ask","decisions_accepted":true}""")
          }
          else -> MockResponse().setResponseCode(404)
        }
      }
    }) { engine, _ ->
      engine.setPlanScreenOpen(true)
      engine.onPulse(cachePulse("tool-1"))
      assertTrue(engine.awaitIdle())
      val dao = engine.database.monitor()
      val stored = dao.plan("desk", "Documents/Plan.md")
      assertEquals("Plan", stored?.title)
      assertTrue(stored?.rowsJson.orEmpty().contains("Review"))
      assertEquals(document, stored?.documentText)
      assertTrue(dao.plan("desk", TaskCachePath)?.rowsJson.orEmpty().contains("task-1") == true)
      assertTrue(dao.plan("other", "Documents/Plan.md") == null)
      assertEquals(1, approvalCalls.get())
      assertTrue(engine.engine.approvalDetail().contains("tool-1"))
      engine.onPulse(cachePulse("tool-1"))
      assertTrue(engine.awaitIdle())
      assertEquals(1, approvalCalls.get())
      engine.onPulse(cachePulse("tool-2"))
      assertTrue(engine.awaitIdle())
      assertTrue(engine.engine.approvalDetail().contains("tool-1"))
      assertFalse(engine.engine.approvalDetail().contains("other"))
      assertEquals("allow", approvalDelivery("tool-1", "", "tool-1", "allow"))
      assertEquals(null, approvalDelivery("tool-1", "tool-1", "tool-1", "deny"))
      assertEquals(null, approvalDelivery("tool-1", "", "other", "allow"))
    }
  }

  @Test
  fun planProgressArrivesWhileThePreviousDocumentIsBlocked() {
    val started = CountDownLatch(1)
    val release = CountDownLatch(1)
    val tag = java.util.concurrent.atomic.AtomicReference("old")
    withEngine(scriptHost(), dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        return when (request.path.orEmpty().substringBefore('?')) {
          "/v4/plan/document" -> {
            started.countDown()
            release.await(10, TimeUnit.SECONDS)
            MockResponse().setBody("# Plan")
          }
          "/v4/plan" -> {
            val revision = tag.get()
            val status = if (revision == "new") "in progress" else "not started"
            MockResponse().setBody("""{"etag":"$revision","rows":[{"title":"1.1","status":"$status"}]}""")
          }
          else -> MockResponse().setBody("[]")
        }
      }
    }) { engine, _ ->
      val dao = engine.database.monitor()
      engine.onPulse(planPulse("old", false, ""))
      assertTrue(engine.awaitIdle(5_000))
      engine.setPlanScreenOpen(true)
      try {
        assertTrue(started.await(5, TimeUnit.SECONDS))
        tag.set("new")
        engine.onPulse(planPulse("new", true, "1.1"))
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
        while (dao.plan("desk", "Documents/Plan.md")?.etag != "new" && System.nanoTime() < deadline) Thread.sleep(10)
        val updated = dao.plan("desk", "Documents/Plan.md")
        assertEquals("new", updated?.etag)
        assertTrue(updated?.rowsJson.orEmpty().contains("in progress"))
      } finally {
        release.countDown()
      }
      assertTrue(engine.awaitIdle(5_000))
    }
  }

  @Test
  fun planStartDuringAnOlderReadRefreshesRowsWithoutAnotherPulse() {
    val started = CountDownLatch(1)
    val release = CountDownLatch(1)
    val calls = AtomicInteger()
    withEngine(scriptHost(), dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        if (request.path.orEmpty().substringBefore('?') != "/v4/plan") return MockResponse().setBody("[]")
        val first = calls.incrementAndGet() == 1
        if (first) {
          started.countDown()
          release.await(5, TimeUnit.SECONDS)
        }
        val status = if (first) "not started" else "in progress"
        val tag = if (first) "old" else "new"
        return MockResponse().setBody("""{"etag":"$tag","rows":[{"index":1,"title":"1.1","status":"$status"}]}""")
      }
    }) { engine, _ ->
      engine.onPulse(planPulse("old", false, ""))
      assertTrue(started.await(5, TimeUnit.SECONDS))
      engine.onPulse(planPulse("new", true, "1.1"))
      release.countDown()
      assertTrue(engine.awaitIdle(8_000))
      val row = engine.database.monitor().plan("desk", "Documents/Plan.md")
      assertEquals("new", row?.etag)
      assertTrue(row?.rowsJson.orEmpty().contains("in progress"))
    }
  }

  @Test
  fun aPlanTabReloadUpdatesTheDisplayAndFetchesOnce() {
    val before = planTabDisplay("Documents/Plan.md", "", true, "4.1", emptyList(), -1, "")
    assertTrue(before.running)
    assertEquals("4.1", before.item)
    assertTrue(before.rows.isEmpty())
    val tagged = planTabDisplay(
      "Documents/Plan.md", "Plan", true, "4.1",
      listOf(PlanRow(1, 2, "4.1", "", "in progress", true)), -1, ""
    )
    assertEquals("in progress", tagged.rows.single().status)
    val switched = planTabDisplay("Documents/Other.md", "", true, "4.2", emptyList(), -1, "")
    assertEquals("Documents/Other.md", switched.path)
    assertEquals("4.2", switched.item)
    assertTrue(switched.running)
    assertTrue(switched.rows.isEmpty())
    val closed = planTabDisplay("", "Plan", true, "4.1", tagged.rows, 0, "# old")
    assertEquals("", closed.path)
    assertEquals("", closed.item)
    assertTrue(closed.rows.isEmpty())
    assertFalse(closed.running)
    val calls = AtomicInteger()
    val rows = """[{"index":1,"level":2,"title":"4.1","status":"in progress","actionable":true}]"""
    val plan = """{"path":"Documents/Plan.md","title":"Plan","etag":"etag-2","running":true,"rows":$rows}"""
    withEngine(scriptHost(), dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val path = request.path.orEmpty().substringBefore('?')
        return when (path) {
          "/v4/plan" -> {
            calls.incrementAndGet()
            MockResponse().setBody(plan).setBodyDelay(300, TimeUnit.MILLISECONDS)
          }
          "/v4/plan/document" -> MockResponse().setBody("# Plan\n")
          else -> MockResponse().setResponseCode(404)
        }
      }
    }) { engine, _ ->
      engine.setPlanScreenOpen(true)
      repeat(8) { engine.onPulse(planPulse("etag-2", true, "4.1")) }
      assertTrue(engine.awaitIdle(8_000))
      assertEquals(1, calls.get())
      assertTrue(engine.database.monitor().plan("desk", "Documents/Plan.md")?.rowsJson.orEmpty().contains("in progress"))
    }
  }

  @Test
  fun openingThePlanTabRefreshesEvenWhenTheEtagMatches() {
    val offline = openTestDatabase()
    offline.monitor().replaceHost(HostRow("desk", "", "desk", "e1", 1))
    offline.monitor().replacePlan(PlanCacheRow(
      "desk", "Documents/Plan.md", "Plan", "etag-1",
      """[{"index":1,"title":"Cached","status":"blocked","actionable":true}]""", "# Cached"
    ))
    val shown = projectMonitor(offline.monitor(), "", LinkState.Stopped, 0L, false, assistantEndpoint = "desk")
    assertEquals("Cached", shown.planRows.single().title)
    offline.close()
    var rows = """[{"index":1,"title":"Old","status":"not started","actionable":true}]"""
    val planCalls = AtomicInteger()
    val documentCalls = AtomicInteger()
    val planArrived = CountDownLatch(1)
    val releasePlan = CountDownLatch(1)
    var hold = false
    withEngine(scriptHost(), dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val path = request.path.orEmpty().substringBefore('?')
        return when (path) {
          "/v4/plan" -> {
            planCalls.incrementAndGet()
            if (hold) {
              planArrived.countDown()
              releasePlan.await(5, TimeUnit.SECONDS)
            }
            MockResponse().setBody("""{"path":"Documents/Plan.md","title":"Plan","etag":"etag-1","running":false,"rows":$rows}""")
          }
          "/v4/plan/document" -> {
            documentCalls.incrementAndGet()
            MockResponse().setBody("# Plan\n")
          }
          else -> MockResponse().setResponseCode(404)
        }
      }
    }) { engine, _ ->
      engine.onPulse(planPulse("etag-1", false, ""))
      assertTrue(engine.awaitIdle())
      val seeded = planCalls.get()
      assertTrue(seeded >= 1)
      assertEquals(0, documentCalls.get())
      rows = """[{"index":1,"title":"Fresh","status":"in progress","actionable":true}]"""
      engine.setPlanScreenOpen(true)
      assertTrue(engine.awaitIdle())
      assertTrue(planCalls.get() > seeded)
      assertEquals(1, documentCalls.get())
      assertTrue(engine.database.monitor().plan("desk", "Documents/Plan.md")?.rowsJson.orEmpty().contains("Fresh"))
      engine.setPlanScreenOpen(false)
      hold = true
      engine.setPlanScreenOpen(true)
      assertTrue(planArrived.await(5, TimeUnit.SECONDS))
      engine.setPlanScreenOpen(false)
      releasePlan.countDown()
      assertTrue(engine.awaitIdle())
      assertEquals(1, documentCalls.get())
    }
  }

  @Test
  fun aCurrentTailIsNotFetchedAndAGapIsOneItemGet() {
    val host = scriptHost()
    host.turns.clear()
    host.turnCount = 0
    val prefix = "a".repeat(70)
    host.live = LiveView("t-live", 0, 1, "item-a", "answer", "running", 1, prefix.length.toLong())
    val paths = mutableListOf<String>()
    withEngine(host, dispatcher = recording(host, paths)) { fixture, _ ->
      val held = """[{"id":"item-a","kind":"answer","state":"running","revision":1,"bytes":70,"start":0,"text":"$prefix","gap":false,"more":false}]"""
      val first = host.pulse(1, held)
      fixture.onPulse(first, LiveTail().apply(first))
      assertTrue(fixture.awaitIdle())
      assertFalse(paths.any { it.contains("/v4/items/") })
      val gap = """[{"id":"item-a","kind":"answer","state":"running","revision":2,"bytes":80,"text":"","gap":true,"more":false}]"""
      host.live = LiveView("t-live", 0, 2, "item-a", "answer", "running", 2, 80)
      val second = host.pulse(2, gap)
      val tail = LiveTail()
      tail.apply(first)
      fixture.onPulse(second, tail.apply(second))
      assertTrue(fixture.awaitIdle())
      val itemGets = paths.filter { it.contains("/v4/items/item-a") }
      assertEquals(1, itemGets.size)
      assertTrue(itemGets.single().contains("from=70"))
      assertTrue(itemGets.single().contains("check="))
    }
  }

  @Test
  fun aRevisionJumpWithAMatchingCursorIsASuffix() {
    val host = scriptHost()
    host.turns.clear()
    host.turnCount = 0
    val prefix = "b".repeat(70)
    host.live = LiveView("t-live", 0, 1, "item-a", "answer", "running", 1, 70)
    val fromValues = mutableListOf<String?>()
    withEngine(host, dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val url = request.requestUrl
        if (url?.encodedPath == "/v4/items/item-a") {
          val from = url.queryParameter("from")
          fromValues += from
          return if (from == "70") MockResponse().setBody(
            """{"id":"item-a","rev":8,"state":"running","total_bytes":75,"start":70,"text":"more!"}"""
          ) else MockResponse().setBody(
            """{"id":"item-a","rev":1,"state":"running","total_bytes":70,"start":0,"text":"$prefix"}"""
          )
        }
        return host.serve(request)
      }
    }) { fixture, _ ->
      fixture.onPulse(host.pulse(1))
      assertTrue(fixture.awaitIdle())
      host.live = LiveView("t-live", 0, 8, "item-a", "answer", "running", 8, 75)
      fixture.onPulse(host.pulse(2))
      assertTrue(fixture.awaitIdle())
      assertEquals(listOf("0", "70"), fromValues)
    }
  }

  @Test
  fun followHeadFalseSkipsTheItemGet() {
    val host = scriptHost()
    host.turns.clear()
    host.turnCount = 0
    host.live = LiveView("t-live", 0, 1, "item-a", "answer", "running", 2, 40)
    val paths = mutableListOf<String>()
    withEngine(host, dispatcher = recording(host, paths)) { fixture, _ ->
      fixture.engine.followHead = false
      val gap = """[{"id":"item-a","kind":"answer","state":"running","revision":2,"bytes":40,"text":"kept","gap":false,"more":true}]"""
      val json = host.pulse(1, gap)
      fixture.onPulse(json, LiveTail().apply(json))
      assertTrue(fixture.awaitIdle())
      assertFalse(paths.any { it.contains("/v4/items/") })
    }
  }

  @Test
  fun anItemGetDoesNotWaitOnTheCatalogueLane() {
    val host = scriptHost()
    val pageEntered = CountDownLatch(1)
    val itemSeen = CountDownLatch(1)
    withEngine(host, dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val path = request.path.orEmpty()
        if (path.contains("/conversations/") && path.contains("/turns")) {
          pageEntered.countDown()
          return host.serve(request).setBodyDelay(3, TimeUnit.SECONDS)
        }
        if (path.contains("/v4/items/")) itemSeen.countDown()
        return host.serve(request)
      }
    }) { fixture, _ ->
      host.live = null
      fixture.onPulse(host.pulse(1))
      assertTrue(pageEntered.await(2, TimeUnit.SECONDS))
      host.live = LiveView("t-live", 0, 1, "item-a", "answer", "running", 1, 4)
      fixture.onPulse(host.pulse(2))
      assertTrue(itemSeen.await(2, TimeUnit.SECONDS))
      assertTrue(fixture.awaitIdle(8_000))
    }
  }

  @Test
  fun theLiveBodyIsWrittenOnASlowCadenceNotEveryPulse() {
    val host = scriptHost()
    host.turns.clear()
    host.turnCount = 0
    var now = 5_000L
    val paths = mutableListOf<String>()
    withEngine(host, dispatcher = quiet(paths), clock = { now }) { fixture, _ ->
      val tail = LiveTail()
      host.live = LiveView("t-live", 0, 1, "item-a", "answer", "running", 1, 5)
      val firstJson = host.pulse(1, itemText("hello", 1, 5, "running", 0))
      fixture.onPulse(firstJson, tail.apply(firstJson))
      assertTrue(fixture.awaitIdle())
      assertEquals("hello", fixture.databaseItems("t-live").single().body)
      assertFalse(paths.any { it.contains("/v4/items/") })
      host.live = LiveView("t-live", 0, 2, "item-a", "answer", "running", 2, 11)
      val secondJson = host.pulse(2, itemText(" world", 2, 11, "running", 5))
      fixture.onPulse(secondJson, tail.apply(secondJson))
      assertTrue(fixture.awaitIdle())
      assertEquals("hello", fixture.databaseItems("t-live").single().body)
      now += 500
      host.live = LiveView("t-live", 0, 3, "item-a", "answer", "running", 3, 12)
      val thirdJson = host.pulse(3, itemText("!", 3, 12, "running", 11))
      fixture.onPulse(thirdJson, tail.apply(thirdJson))
      assertTrue(fixture.awaitIdle())
      assertEquals("hello world!", fixture.databaseItems("t-live").single().body)
    }
  }

  @Test
  fun aClosedItemIsWrittenWithoutWaitingForTheCadence() {
    val host = scriptHost()
    host.turns.clear()
    host.turnCount = 0
    withEngine(host, dispatcher = quiet(mutableListOf())) { fixture, _ ->
      val tail = LiveTail()
      host.live = LiveView("t-live", 0, 1, "item-a", "answer", "running", 1, 5)
      val firstJson = host.pulse(1, itemText("hello", 1, 5, "running", 0))
      fixture.onPulse(firstJson, tail.apply(firstJson))
      assertTrue(fixture.awaitIdle())
      host.live = LiveView("t-live", 0, 2, "item-a", "answer", "done", 2, 6)
      val closedJson = host.pulse(2, itemText("!", 2, 6, "done", 5))
      fixture.onPulse(closedJson, tail.apply(closedJson))
      assertTrue(fixture.awaitIdle())
      assertEquals("hello!", fixture.databaseItems("t-live").single().body)
    }
  }

  /** Both lanes run at once: the pulse lane takes a thousand pulses while the catalogue lane reads outlines and stored
      turns, and a second caller sends heartbeats. Lane faults are reported, not swallowed. */
  @Test
  fun aThousandPulsesWithOutlinesAndStoredTurnsSettleWithoutAFault() {
    val turnTotal = 100
    val pulsesPerTurn = 10
    val stored = AtomicInteger()
    val outlineReads = AtomicInteger()
    val storedReads = AtomicInteger()
    fun shortStored(index: Int) = index % 10 == 3
    fun answer(index: Int) = if (shortStored(index)) "s" else "stored answer $index"
    fun toolOutput(index: Int) = if (shortStored(index)) "t" else "tool output $index"
    fun storedTurn(index: Int): String {
      val answerBody = answer(index)
      val toolBody = toolOutput(index)
      return """{"id":"t$index","etag":"s$index","live":false,"mode":"build","prompt":"ask $index","created_at":"2026-11-24T10:15:02.120Z","error":"","items":[""" +
        """{"id":"i$index","kind":"answer","state":"done","rev":100,"bytes":${answerBody.length},"body":${js(answerBody)}},""" +
        """{"id":"i$index-tool","kind":"tool","state":"done","rev":100,"bytes":${toolBody.length},"body":${js(toolBody)}}]}"""
    }
    val dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val url = request.requestUrl ?: return MockResponse().setResponseCode(404)
        val path = url.encodedPath
        val done = stored.get()
        return when {
          path == "/v4/conversations/c1/turns" -> {
            val from = url.queryParameter("from")?.toIntOrNull() ?: 0
            val turns = (from until done).joinToString(",") { storedTurn(it) }
            MockResponse().setBody("""{"id":"c1","etag":"c$done","from":$from,"turns":[$turns],"next":null}""")
          }
          path.startsWith("/v4/turns/t") -> {
            val index = path.removePrefix("/v4/turns/t").toIntOrNull() ?: -1
            if (url.queryParameter("bodies") == "0") {
              outlineReads.incrementAndGet()
              MockResponse().setBody(
                """{"id":"t$index","etag":"","live":true,"prompt":"ask $index","items":[""" +
                  """{"id":"i$index","kind":"answer","state":"running","rev":1,"bytes":0},""" +
                  """{"id":"i$index-tool","kind":"tool","state":"done","rev":1,"bytes":0}]}"""
              )
            } else {
              storedReads.incrementAndGet()
              if (index in 0 until done) MockResponse().setBody(storedTurn(index)) else MockResponse().setResponseCode(404)
            }
          }
          path.startsWith("/v4/items/") -> MockResponse().setResponseCode(404)
          else -> MockResponse().setBody("[]")
        }
      }
    }
    val faults = ConcurrentLinkedQueue<Throwable>()
    withEngine(scriptHost(), dispatcher = dispatcher, retryClock = { TimeUnit.NANOSECONDS.toMillis(System.nanoTime()) }) { fixture, _ ->
      fixture.engine.onLaneFault = { faults += it }
      val tail = LiveTail()
      var rev = 0L
      var epoch = "e1"
      val cursor = AtomicReference(epoch to rev)
      val stop = AtomicBoolean()
      val beats = Thread {
        while (!stop.get()) {
          val (beatEpoch, beatRev) = cursor.get()
          fixture.engine.onHeartbeat(beatEpoch, beatRev)
          Thread.sleep(1)
        }
      }.apply { start() }
      fun pulse(live: String): String {
        rev += 1
        cursor.set(epoch to rev)
        val done = stored.get()
        return """{"epoch":"$epoch","rev":$rev,"server_time":"2026-11-24T10:15:02.120Z","status":{"busy":true},""" +
          """"conversation":{"id":"c1","title":"Chat","etag":"c$done","turn_count":$done},"live":$live,""" +
          """"plan":{"path":"","etag":"","running":false,"item":""},"lists":{"conversations":"lc","plans":"lp","tasks":"lt"},"approval":null}"""
      }
      try {
        for (index in 0 until turnTotal) {
          stored.set(index)
          if (index == turnTotal / 2) epoch = "e2"
          for (step in 0 until pulsesPerTurn) {
            val text = "w".repeat(step + 1)
            val answerItem = """{"id":"i$index","kind":"answer","state":"running","revision":${step + 1},"bytes":${text.length},"start":0,"text":"$text","gap":true,"more":false}"""
            // From the sixth pulse a tool card joins the turn, so the card shape changes and the outline is read again.
            val toolItem = if (step < 5) "" else
              """,{"id":"i$index-tool","kind":"tool","state":"done","revision":1,"bytes":4,"start":0,"text":"tool","gap":true,"more":false}"""
            val live = """{"turn_id":"t$index","turn_index":$index,"rev":${step + 1},""" +
              """"item":{"id":"i$index","kind":"answer","state":"running","rev":${step + 1},"bytes":${text.length}},"items":[$answerItem$toolItem]}"""
            val json = pulse(live)
            fixture.onPulse(json, tail.apply(json))
            if (rev % 25L == 0L) Thread.sleep(1)
          }
        }
        stored.set(turnTotal)
        repeat(3) {
          val json = pulse("null")
          fixture.onPulse(json, tail.apply(json))
          assertTrue(fixture.awaitIdle(30_000))
        }
      } finally {
        stop.set(true)
        beats.join(2_000)
      }
      assertTrue(fixture.awaitIdle(30_000))
      faults.firstOrNull()?.let { throw AssertionError("A lane swallowed an exception.", it) }
      assertTrue(outlineReads.get() > turnTotal)
      assertTrue(storedReads.get() > 0)
      val dao = fixture.database.monitor()
      val turns = dao.turns("c1").sortedBy { it.index }
      assertEquals((0 until turnTotal).map { "t$it" }, turns.map { it.id })
      assertTrue(turns.none { it.outcome == LiveTurnOutcome })
      assertEquals(turnTotal, dao.conversations().single().turnCount)
      for (index in 0 until turnTotal) {
        assertEquals("s$index", turns[index].etag)
        if (shortStored(index)) continue
        assertEquals(listOf(answer(index), toolOutput(index)), dao.items("t$index").sortedBy { it.ordinal }.map { it.body })
      }
    }
  }

  private fun assertRoomMatches(engine: EngineFixture, script: ScriptHost) {
    val dao = engine.database.monitor()
    val conversation = dao.conversations().single()
    assertEquals(script.conversationId, conversation.id)
    assertEquals(script.conversationEtag, conversation.etag)
    assertEquals(script.turnCount, conversation.turnCount)
    val turns = dao.turns(script.conversationId).filter { it.outcome != LiveTurnOutcome }
    assertEquals(script.turns.map { it.id }, turns.map { it.id })
    for ((expected, actual) in script.turns.zip(turns)) {
      assertEquals(expected.index, actual.index)
      assertEquals(expected.etag, actual.etag)
      assertEquals(expected.prompt, actual.prompt)
      assertEquals("", actual.outcome)
      val items = dao.items(actual.id)
      assertEquals(listOf(expected.body), items.map { it.body })
      assertEquals(expected.state, items.single().state)
    }
    val plan = dao.plans().filter { it.path != TaskCachePath }.single()
    assertEquals(script.planPath, plan.path)
    assertEquals(script.planEtag, plan.etag)
    assertEquals(script.planRows, plan.rowsJson)
    assertEquals(script.planDocument, plan.documentText)
    assertTrue(dao.turns(script.conversationId).none { it.outcome == LiveTurnOutcome })
  }
}

private fun quiet(paths: MutableList<String>): Dispatcher = object : Dispatcher() {
  override fun dispatch(request: RecordedRequest): MockResponse {
    paths += request.path.orEmpty()
    if (request.path.orEmpty().contains("/v4/items/")) return MockResponse().setResponseCode(404)
    return MockResponse().setBody("{}")
  }
}

private fun itemText(text: String, revision: Long, bytes: Int, state: String, start: Int): String {
  return """[{"id":"item-a","kind":"answer","state":"$state","revision":$revision,"bytes":$bytes,"start":$start,"text":"$text","gap":false,"more":false}]"""
}

private fun recording(host: ScriptHost, paths: MutableList<String>): Dispatcher = object : Dispatcher() {
  override fun dispatch(request: RecordedRequest): MockResponse {
    paths += request.path.orEmpty()
    return host.serve(request)
  }
}

private fun liveBlock(block: HostTurn, outlineRev: Long): LiveView =
  LiveView(block.id, block.index, outlineRev, block.itemId, "answer", block.state, block.revision, block.body.toByteArray().size.toLong())

private fun liveBlocks(host: ScriptHost, blocks: () -> List<HostTurn>, missBody: (String) -> Boolean = { false }): Dispatcher =
  object : Dispatcher() {
    override fun dispatch(request: RecordedRequest): MockResponse {
      val path = request.requestUrl?.encodedPath.orEmpty()
      if (path == "/v4/turns/t-live") {
        val items = blocks().joinToString(",") { block ->
          """{"id":${js(block.itemId)},"kind":"answer","state":${js(block.state)},"rev":${block.revision},"bytes":${block.body.toByteArray().size}}"""
        }
        return MockResponse().setBody("""{"id":"t-live","live":true,"prompt":"ask","items":[$items]}""")
      }
      val block = blocks().firstOrNull { path == "/v4/items/${it.itemId}" } ?: return host.serve(request)
      if (missBody(block.itemId)) return MockResponse().setResponseCode(503)
      return MockResponse().setBody(
        """{"id":${js(block.itemId)},"rev":${block.revision},"state":${js(block.state)},"total_bytes":${block.body.toByteArray().size},"start":0,"text":${js(block.body)}}"""
      )
    }
  }

private fun shownLiveBodies(fixture: EngineFixture, pulse: String): List<String> =
  projectMonitor(fixture.database.monitor(), pulse, LinkState.Connected(0), 0, true, assistantEndpoint = "desk")
    .live?.blocks.orEmpty().filter { it.kind == "answer" }.map { it.body }

private class EngineFixture(
  val engine: SyncEngine,
  val database: MonitorDatabase
) {
  fun onPulse(json: String, tail: LiveTailSnapshot = LiveTailSnapshot.Empty) = engine.onPulse(json, tail)
  fun awaitIdle(timeoutMs: Long = 5_000) = engine.awaitIdle(timeoutMs)
  fun databaseTurns(): List<TurnRow> = database.monitor().turns("c1")
  fun databaseItems(turnId: String): List<ItemRow> = database.monitor().items(turnId)
  fun setPlanScreenOpen(open: Boolean) {
    engine.planScreenOpen = open
  }
}

private fun withEngine(
  script: ScriptHost,
  dispatcher: Dispatcher? = null,
  dropEveryThird: AtomicInteger? = null,
  retryClock: () -> Long = { 0L },
  clock: () -> Long = { 5_000L },
  body: (EngineFixture, MockWebServer) -> Unit
) {
  val database = openTestDatabase()
  val server = MockWebServer()
  val client = testClient()
  val seen = AtomicInteger()
  server.dispatcher = dispatcher ?: object : Dispatcher() {
    override fun dispatch(request: RecordedRequest): MockResponse {
      val count = seen.incrementAndGet()
      if (dropEveryThird != null && count % 3 == 0) {
        dropEveryThird.incrementAndGet()
        return MockResponse().setResponseCode(500).setBody("""{"reason":"dropped"}""")
      }
      return script.serve(request)
    }
  }
  server.start()
  val engine = SyncEngine(database, client, server.url("/"), "desk", clock = clock, retryClock = retryClock)
  val fixture = EngineFixture(engine, database)
  try {
    body(fixture, server)
  } finally {
    engine.close()
    server.shutdown()
    client.dispatcher.executorService.shutdown()
    database.close()
  }
}

private fun testClient(): OkHttpClient {
  return OkHttpClient.Builder()
    .connectTimeout(2, TimeUnit.SECONDS)
    .readTimeout(10, TimeUnit.SECONDS)
    .retryOnConnectionFailure(false)
    .build()
}

private fun awaitStarted(started: AtomicInteger) {
  val deadline = System.currentTimeMillis() + 5_000
  while (started.get() == 0 && System.currentTimeMillis() < deadline) Thread.sleep(10)
  assertTrue(started.get() > 0)
}

private fun drain(server: MockWebServer): List<RecordedRequest> {
  val rows = ArrayList<RecordedRequest>()
  while (true) {
    val request = server.takeRequest(50, TimeUnit.MILLISECONDS) ?: break
    rows += request
  }
  return rows
}

private data class LiveView(
  val turnId: String,
  val turnIndex: Int,
  val turnRev: Long,
  val itemId: String,
  val kind: String,
  val state: String,
  val itemRev: Long,
  val bytes: Long
)

private data class HostTurn(
  val id: String,
  val index: Int,
  val etag: String,
  val prompt: String,
  val itemId: String,
  val body: String,
  val revision: Long,
  val state: String
)

private class ScriptHost {
  var epoch = "e1"
  var conversationId = "c1"
  var title = "Chat"
  var conversationEtag = "c-final"
  var turnCount = 2
  var planPath = "Documents/Plan.md"
  var planTitle = "Plan"
  var planEtag = "plan-1"
  val planRows = """[{"index":0,"level":2,"title":"Start","parent_title":"","status":"not started","actionable":true}]"""
  var planDocument = "# Start\n"
  var listConversations = "lc"
  var listPlans = "lp"
  var listTasks = "lt"
  val turns = ArrayList<HostTurn>()
  var live: LiveView? = null
  var pageSize = 0
  val turnsTemplate = listOf(
    HostTurn("t0", 0, "t0", "first", "i0", "one", 1, "done"),
    HostTurn("t1", 1, "t1", "second", "i1", "two", 6, "done")
  )

  init {
    turns += turnsTemplate
  }

  fun pulse(rev: Long, items: String = ""): String {
    val itemsJson = if (items.isEmpty()) "" else ""","items":$items"""
    val liveJson = live?.let { row ->
      """{"turn_id":${js(row.turnId)},"turn_index":${row.turnIndex},"rev":${row.turnRev},"item":{"id":${js(row.itemId)},"kind":${js(row.kind)},"state":${js(row.state)},"rev":${row.itemRev},"bytes":${row.bytes}}$itemsJson}"""
    } ?: "null"
    return """{"epoch":${js(epoch)},"rev":$rev,"server_time":"2026-11-24T10:15:02.120Z","status":{"busy":false},"conversation":{"id":${js(conversationId)},"title":${js(title)},"etag":${js(conversationEtag)},"turn_count":$turnCount},"live":$liveJson,"plan":{"path":${js(planPath)},"etag":${js(planEtag)},"running":false,"item":""},"lists":{"conversations":${js(listConversations)},"plans":${js(listPlans)},"tasks":${js(listTasks)}},"approval":null}"""
  }

  fun serve(request: RecordedRequest): MockResponse {
    val path = request.path.orEmpty().substringBefore('?')
    val query = request.path.orEmpty().substringAfter('?', "")
    val body = when {
      path.startsWith("/v4/items/") -> itemJson(path.removePrefix("/v4/items/"))
      path.startsWith("/v4/turns/") -> turnJson(path.removePrefix("/v4/turns/"), bodies = !query.contains("bodies=0"))
      path.contains("/turns") -> pageJson(queryValue(query, "from").toIntOrNull() ?: 0)
      path == "/v4/plan/document" -> return MockResponse().setBody(planDocument).setHeader("Content-Type", "text/markdown")
      path == "/v4/plan" -> planJson()
      path == "/v4/conversations" -> """[{"id":${js(conversationId)},"title":${js(title)},"created_at":"2026-11-24T10:15:02.000Z","turn_count":$turnCount,"etag":${js(conversationEtag)},"current":true}]"""
      path == "/v4/plans" -> """[{"path":${js(planPath)},"title":${js(planTitle)}}]"""
      path == "/v4/tasks" -> "[]"
      path == "/v4/approval" -> """{"id":"","tool_name":"","summary":"","mode":""}"""
      else -> return MockResponse().setResponseCode(404)
    }
    return if (body == null) MockResponse().setResponseCode(404) else MockResponse().setBody(body)
  }

  private fun itemJson(id: String): String? {
    val turn = turns.firstOrNull { it.itemId == id }
    if (turn != null) {
      return """{"id":${js(turn.itemId)},"rev":${turn.revision},"state":${js(turn.state)},"total_bytes":${turn.body.toByteArray().size},"start":0,"text":${js(turn.body)}}"""
    }
    val row = live?.takeIf { it.itemId == id } ?: return null
    return """{"id":${js(row.itemId)},"rev":${row.itemRev},"state":${js(row.state)},"total_bytes":4,"start":0,"text":"tail"}"""
  }

  private fun turnJson(id: String, bodies: Boolean): String? {
    val turn = turns.firstOrNull { it.id == id } ?: live?.takeIf { it.turnId == id }?.let {
      HostTurn(it.turnId, it.turnIndex, "", "", it.itemId, "", it.itemRev, it.state)
    } ?: return null
    return turnObject(turn, bodies)
  }

  private fun pageJson(from: Int): String {
    val page = turns.drop(from)
    val limited = if (pageSize > 0) page.take(pageSize) else page
    val next = if (pageSize > 0 && from + limited.size < turns.size) from + limited.size else null
    val nextJson = if (next == null) "null" else next.toString()
    val rendered = limited.joinToString(",") { turnObject(it, bodies = true) }
    return """{"id":${js(conversationId)},"etag":${js(conversationEtag)},"from":$from,"turns":[$rendered],"next":$nextJson}"""
  }

  private fun turnObject(turn: HostTurn, bodies: Boolean): String {
    val body = if (bodies) ""","body":${js(turn.body)}""" else ""
    return """{"id":${js(turn.id)},"etag":${js(turn.etag)},"live":false,"mode":"build","prompt":${js(turn.prompt)},"created_at":"2026-11-24T10:15:02.120Z","error":"","items":[{"id":${js(turn.itemId)},"kind":"answer","state":${js(turn.state)},"rev":${turn.revision},"bytes":${turn.body.toByteArray().size}$body}]}"""
  }

  private fun planJson(): String {
    return """{"path":${js(planPath)},"title":${js(planTitle)},"etag":${js(planEtag)},"running":false,"rows":$planRows}"""
  }
}

private fun scriptHost(): ScriptHost = ScriptHost()

private fun cachePulse(approvalId: String): String {
  val approval = if (approvalId.isEmpty()) "null" else
    """{"id":"$approvalId","tool_name":"run_build","summary":"Run","mode":"Ask","decisions":true}"""
  return """{"epoch":"e1","rev":1,"server_time":"2026-11-24T10:15:02.120Z","status":{"busy":false},"conversation":{"id":"c1","title":"Chat","etag":"c","turn_count":0},"live":null,"plan":{"path":"Documents/Plan.md","etag":"etag-plan","running":true,"item":""},"lists":{"conversations":"lc","plans":"lp","tasks":"lt"},"approval":$approval}"""
}

private fun planPulse(etag: String, running: Boolean, item: String): String {
  val flag = if (running) "true" else "false"
  return """{"epoch":"e1","rev":2,"server_time":"2026-11-24T10:15:02.120Z","status":{"busy":false,"plan_running":$flag},"conversation":{"id":"c1","title":"Chat","etag":"c","turn_count":0},"live":null,"plan":{"path":"Documents/Plan.md","etag":"$etag","running":$flag,"item":"$item"},"lists":{"conversations":"lc","plans":"lp","tasks":"lt"},"approval":null}"""
}

private fun js(text: String): String {
  val out = StringBuilder("\"")
  for (ch in text) {
    when (ch) {
      '\\' -> out.append("\\\\")
      '"' -> out.append("\\\"")
      '\n' -> out.append("\\n")
      else -> out.append(ch)
    }
  }
  out.append('"')
  return out.toString()
}

private fun queryValue(query: String, name: String): String {
  return query.split('&').firstOrNull { it.substringBefore('=') == name }?.substringAfter('=') ?: ""
}
