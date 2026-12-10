package computing.michell.monitor.net

/* Command sender against a fake host. Offline prompts leave in order. A reset
   resends the same id. Stop does not wait. The save question keeps the id.
   (c) 2026 Michell Computing. */

import computing.michell.monitor.data.OutboxFailed
import computing.michell.monitor.data.OutboxSending
import computing.michell.monitor.data.OutboxSent
import computing.michell.monitor.data.openTestDatabase
import computing.michell.monitor.ui.beginApprovalSubmission
import computing.michell.monitor.ui.finishApprovalSubmission
import computing.michell.monitor.ui.model.ApprovalNotice
import computing.michell.monitor.ui.model.MonitorUi
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okhttp3.mockwebserver.SocketPolicy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CommandSenderTest {
  @Test
  fun navigationUsesHostArgumentsAndReportsRefusals() {
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val command = parseJson(request.body.clone().readUtf8())
        return if (command?.text("type") == "close_plan") MockResponse().setResponseCode(409)
          .setBody("""{"reason":"busy","message":"Wait for the plan to finish."}""")
        else MockResponse().setBody("""{"state":"done"}""")
      }
    }) { sender, server, _ ->
      val commands = listOf("select_conversation" to "chat-id", "select_plan" to "Documents/Plan.md",
        "new_conversation" to "", "new_plan" to "", "close_plan" to "")
      for ((type, value) in commands) {
        assertEquals(if (type == "close_plan") "Wait for the plan to finish." else null, sender.navigationFailure(type, value))
        val request = server.takeRequest(5, TimeUnit.SECONDS) ?: error("No navigation request")
        val command = parseJson(request.body.readUtf8())
        assertEquals(type, command?.text("type"))
        val args = command?.field("args")
        when (type) {
          "select_conversation" -> assertEquals(value, args?.text("id"))
          "select_plan" -> assertEquals(value, args?.text("path"))
          else -> assertEquals(JsonValue.Obj(emptyMap()), args)
        }
      }
    }
  }

  @Test
  fun commandSenderPostsThePascalControlCharacterFixture() {
    val prompt = "prefix\t\n\r\"\\ \u00e9\u6f22\ud83d\udca1 " + (0..31).map(Int::toChar).joinToString("") + " suffix"
    val fixture = generateSequence(java.io.File(".").canonicalFile) { it.parentFile }
      .map { java.io.File(it, "Tests/Fixtures/Monitor/v4/request-send-controls.json") }
      .first { it.isFile }.readText().trimEnd()
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse =
        MockResponse().setBody("""{"state":"done","turn_id":"turn-1"}""")
    }) { sender, server, _ ->
      sender.onPulse(pulse(canSend = true, live = null))
      val id = sender.send(prompt)
      val request = server.takeRequest(5, TimeUnit.SECONDS) ?: error("No send request")
      assertEquals("/v4/commands", request.path)
      assertEquals(fixture.replace("control-fixture", id), request.body.readUtf8())
    }
  }

  @Test
  fun threePromptsQueuedOfflineAreSentInOrderOneAtATime() {
    val bodies = ArrayList<String>()
    val inFlight = AtomicInteger()
    val maxInFlight = AtomicInteger()
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val now = inFlight.incrementAndGet()
        maxInFlight.updateAndGet { current -> maxOf(current, now) }
        val raw = request.body.readUtf8()
        bodies += raw
        val response = MockResponse().setBody("""{"state":"accepted","turn_id":"t${bodies.size}"}""")
        inFlight.decrementAndGet()
        return response
      }
    }) { sender, server, _ ->
      sender.linkUp = false
      sender.send("one")
      sender.send("two")
      sender.send("three")
      assertEquals(0, server.requestCount)
      sender.linkUp = true
      sender.onPulse(pulse(canSend = true, live = null))
      assertEquals(1, server.requestCount)
      assertTrue(bodies[0].contains("one"))
      sender.onPulse(pulse(canSend = false, live = "t1"))
      assertEquals(1, server.requestCount)
      sender.onPulse(pulse(canSend = true, live = null))
      assertEquals(2, server.requestCount)
      assertTrue(bodies[1].contains("two"))
      sender.onPulse(pulse(canSend = false, live = "t2"))
      assertEquals(2, server.requestCount)
      sender.onPulse(pulse(canSend = true, live = null))
      assertEquals(3, server.requestCount)
      assertTrue(bodies[2].contains("three"))
      assertEquals(1, maxInFlight.get())
    }
  }

  @Test
  fun aRecreatedSenderKeepsOlderQueuedPromptsFirstAfterTheClockMovesBack() {
    val started = mutableListOf<String>()
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val id = jsonId(request.body.readUtf8())
        started.add(id)
        return MockResponse().setBody("""{"state":"done","turn_id":"turn-$id"}""")
      }
    }) { sender, server, database ->
      sender.noteLink(false)
      val first = sender.send("first")
      val recreated = CommandSender(database, OkHttpClient(), server.url("/"), "desk", clock = { 500L })
      val second = recreated.send("second")
      recreated.onPulse(pulse(canSend = true, live = null))
      assertEquals(listOf(first), started)
      recreated.onPulse(pulse(canSend = true, live = null))
      assertEquals(listOf(first, second), started)
    }
  }

  @Test
  fun aResetAfterAcceptanceResendsTheSameIdAndStartsNoSecondTurn() {
    val ids = ArrayList<String>()
    var requests = 0
    var started = 0
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        requests += 1
        val raw = request.body.readUtf8()
        val id = jsonId(raw)
        if (ids.contains(id)) return MockResponse().setBody("""{"state":"done","turn_id":"turn-1"}""")
        ids += id
        started += 1
        return MockResponse().setBody("{\"state\":\"accep").setSocketPolicy(SocketPolicy.DISCONNECT_DURING_RESPONSE_BODY)
      }
    }) { sender, _, _ ->
      sender.onPulse(pulse(canSend = true, live = null))
      sender.send("hello")
      assertEquals(2, requests)
      assertEquals(1, started)
      assertEquals(1, ids.size)
    }
  }

  @Test
  fun aPlanPromptSetsModeBeforeTheSendAndADropRetriesTheSameTurn() {
    val types = ArrayList<String>()
    val ids = ArrayList<String>()
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val raw = request.body.readUtf8()
        val type = jsonType(raw)
        val id = jsonId(raw)
        types += type
        ids += id
        if (type == "set_mode" && !raw.contains("\"plan\"")) {
          return MockResponse().setResponseCode(400).setBody("""{"state":"failed","reason":"unknown"}""")
        }
        if (type == "send" && ids.count { it == id } == 1) {
          return MockResponse().setBody("{\"state\":\"accep").setSocketPolicy(SocketPolicy.DISCONNECT_DURING_RESPONSE_BODY)
        }
        return MockResponse().setBody("""{"state":"done","turn_id":"turn-plan"}""")
      }
    }) { sender, server, database ->
      sender.linkUp = false
      sender.send("Rewrite the next item", "plan")
      assertEquals(0, server.requestCount)
      assertTrue(database.monitor().outboxForAssistant("desk").single().argsJson.contains("plan"))
      sender.linkUp = true
      sender.onPulse(pulse(canSend = true, live = null))
      assertEquals(listOf("set_mode", "send", "send"), types)
      assertEquals(ids[1], ids[2])
      assertEquals(1, ids.filter { it.endsWith(":mode") }.size)
      assertTrue(database.monitor().plans().isEmpty())
    }
  }

  @Test
  fun aFailedModeChangeDoesNotSendThePrompt() {
    val types = ArrayList<String>()
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        types += jsonType(request.body.readUtf8())
        return MockResponse().setResponseCode(400).setBody("""{"state":"failed","reason":"unknown"}""")
      }
    }) { sender, _, database ->
      sender.onPulse(pulse(canSend = true, live = null))
      val id = sender.send("Do not send this", "plan")
      assertEquals(listOf("set_mode"), types)
      assertEquals(OutboxFailed, database.monitor().outboxItem(id)?.state)
    }
  }

  @Test
  fun aPromptWaitsForCanSendButStopDoesNot() {
    val types = ArrayList<String>()
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        types += jsonType(request.body.readUtf8())
        return MockResponse().setBody("""{"state":"done"}""")
      }
    }) { sender, server, _ ->
      sender.onPulse(pulse(canSend = false, live = null))
      sender.send("waiting")
      assertEquals(0, server.requestCount)
      sender.stop()
      assertEquals(listOf("stop"), types)
      sender.onPulse(pulse(canSend = true, live = null))
      assertEquals(listOf("stop", "send"), types)
    }
  }

  @Test
  fun stopAndApprovalCannotReleaseAnOutstandingPromptClaim() {
    val promptArrived = CountDownLatch(1)
    val finishPrompt = CountDownLatch(1)
    val started = mutableListOf<String>()
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val raw = request.body.readUtf8()
        if (jsonType(raw) != "send") return MockResponse().setBody("""{"state":"done"}""")
        val id = jsonId(raw)
        val first = synchronized(started) {
          started.add(id)
          started.size == 1
        }
        if (first) {
          promptArrived.countDown()
          check(finishPrompt.await(10, TimeUnit.SECONDS))
        }
        return MockResponse().setBody("""{"state":"done","turn_id":"turn-$id"}""")
      }
    }) { sender, server, database ->
      sender.noteLink(false)
      val first = sender.send("first")
      val second = sender.send("second")
      sender.onPulse(pulse(canSend = true, live = null))
      val reconnect = thread { sender.noteLink(true) }
      val staleRequest = System.nanoTime()
      try {
        assertTrue(promptArrived.await(10, TimeUnit.SECONDS))
        assertEquals(OutboxSending, database.monitor().outboxItem(first)?.state)
        sender.stop()
        sender.approval("tool-1", "allow")
        sender.onPulse(pulse(canSend = true, live = null), staleRequest)
        assertEquals(3, server.requestCount)
      } finally {
        finishPrompt.countDown()
        reconnect.join(10_000L)
      }
      assertFalse(reconnect.isAlive)
      sender.onPulse(pulse(canSend = true, live = null), staleRequest)
      assertEquals(3, server.requestCount)
      sender.onPulse(pulse(canSend = false, live = "turn-$first"))
      assertEquals(3, server.requestCount)
      sender.onPulse(pulse(canSend = true, live = null))
      assertEquals(listOf(first, second), started)
    }
  }

  @Test
  fun lostFinalReplyAndProvisionalReceiptKeepTheSameHeadUntilTheHostFindsItsTurn() {
    val commands = mutableListOf<String>()
    val turnsByClientCommandId = linkedMapOf<String, String>()
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val id = jsonId(request.body.readUtf8())
        commands.add(id)
        val turn = turnsByClientCommandId.getOrPut(id) { "turn-${turnsByClientCommandId.size + 1}" }
        return when (commands.size) {
          1 -> MockResponse().setBody("""{"state":"done","turn_id":"$turn"}""")
            .setSocketPolicy(SocketPolicy.DISCONNECT_DURING_RESPONSE_BODY)
          2 -> MockResponse().setBody("""{"state":"accepted"}""")
          else -> MockResponse().setBody("""{"state":"done","turn_id":"$turn"}""")
        }
      }
    }) { sender, server, database ->
      sender.noteLink(false)
      val first = sender.send("first")
      val second = sender.send("second")
      sender.onPulse(pulse(canSend = true, live = null))
      sender.noteLink(true)
      assertEquals(listOf(first, first), commands)
      assertEquals(OutboxSending, database.monitor().outboxItem(first)?.state)
      sender.onPulse(pulse(canSend = false, live = "turn-1"))
      assertEquals(2, server.requestCount)
      sender.onPulse(pulse(canSend = true, live = null))
      assertEquals(listOf(first, first, first), commands)
      assertEquals(OutboxSent, database.monitor().outboxItem(first)?.state)
      sender.onPulse(pulse(canSend = true, live = null))
      assertEquals(listOf(first, first, first, second), commands)
      assertEquals(listOf(first, second), turnsByClientCommandId.keys.toList())
    }
  }

  @Test
  fun theSaveQuestionRoundTripKeepsTheId() {
    val bodies = ArrayList<String>()
    var asked: String? = null
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val raw = request.body.readUtf8()
        bodies += raw
        if (!raw.contains("\"save_first\":true")) {
          return MockResponse().setResponseCode(409).setBody("""{"reason":"unsaved_edits","message":"Save first."}""")
        }
        return MockResponse().setBody("""{"state":"done","turn_id":"t-saved"}""")
      }
    }, onSaveQuestion = { asked = it.id }) { sender, _, _ ->
      sender.onPulse(pulse(canSend = true, live = null))
      val id = sender.send("edit me")
      assertEquals(id, asked)
      sender.confirmSave(id)
      assertEquals(2, bodies.size)
      assertTrue(bodies[0].contains(id))
      assertTrue(bodies[1].contains(id))
      assertFalse(bodies[0].contains("\"save_first\":true"))
      assertTrue(bodies[1].contains("\"save_first\":true"))
    }
  }

  @Test
  fun anApprovalWithALostReplyReplaysTheSameCommandId() {
    val requests = mutableListOf<String>()
    val applied = mutableSetOf<String>()
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val id = jsonId(request.body.readUtf8())
        requests.add(id)
        val reply = MockResponse().setBody("""{"state":"done"}""")
        return if (applied.add(id)) reply.setSocketPolicy(SocketPolicy.DISCONNECT_DURING_RESPONSE_BODY) else reply
      }
    }) { sender, _, _ ->
      assertEquals(null, sender.approvalFailure("tool-1", "allow"))
      assertEquals(2, requests.size)
      assertEquals(listOf(requests.first()), applied.toList())
    }
  }

  @Test
  fun failedApprovalEnablesAnotherTapForTheSameWaitingTool() {
    val requests = mutableListOf<String>()
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        requests.add(jsonId(request.body.readUtf8()))
        return if (requests.size == 1) {
          MockResponse().setResponseCode(503).setBody("""{"reason":"busy","message":"Try again."}""")
        } else MockResponse().setBody("""{"state":"done"}""")
      }
    }) { sender, _, _ ->
      val ui = MonitorUi(approval = approvalNoticeFor("tool-1"))
      val first = requireNotNull(ui.beginApprovalSubmission("allow"))
      val sending = ui.copy(approvalSubmission = first)
      assertEquals(null, sending.beginApprovalSubmission("deny"))
      val failed = sending.finishApprovalSubmission(first, sender.approvalFailure(first.toolId, "allow"))
      assertEquals("Try again.", failed.approvalSubmission?.failure)
      val retry = requireNotNull(failed.beginApprovalSubmission("allow"))
      val delivered = failed.copy(approvalSubmission = retry)
        .finishApprovalSubmission(retry, sender.approvalFailure(retry.toolId, "allow"))
      assertEquals(null, delivered.approvalSubmission?.failure)
      assertEquals(null, delivered.beginApprovalSubmission("deny"))
      assertEquals(2, requests.distinct().size)
    }
  }

  @Test
  fun aReplyAfterTheDesktopEndsAnApprovalLeavesTheNextToolAvailable() {
    val posted = CountDownLatch(1)
    val desktopEnded = CountDownLatch(1)
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        posted.countDown()
        check(desktopEnded.await(10, TimeUnit.SECONDS))
        return MockResponse().setResponseCode(409)
          .setBody("""{"reason":"protocol","message":"That approval is no longer waiting."}""")
      }
    }) { sender, _, _ ->
      val ui = MonitorUi(approval = approvalNoticeFor("tool-1"))
      val request = requireNotNull(ui.beginApprovalSubmission("allow"))
      var failure: String? = null
      val post = thread { failure = sender.approvalFailure(request.toolId, "allow") }
      val next = try {
        assertTrue(posted.await(10, TimeUnit.SECONDS))
        ui.copy(approval = approvalNoticeFor("tool-2"))
      } finally {
        desktopEnded.countDown()
        post.join(10_000L)
      }
      assertFalse(post.isAlive)
      assertEquals("That approval is no longer waiting.", failure)
      assertEquals(next, next.finishApprovalSubmission(request, failure))
      assertEquals("tool-2", next.beginApprovalSubmission("deny")?.toolId)
    }
  }

  @Test
  fun confirmingRunPlanSavePostsTheSameIdWithSaveFirst() {
    val requests = mutableListOf<String>()
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val body = request.body.readUtf8()
        requests.add(body)
        return if (parseJson(body)?.field("args")?.bool("save_first") == true) {
          MockResponse().setBody("""{"state":"done"}""")
        } else {
          MockResponse().setResponseCode(409).setBody("""{"reason":"unsaved_edits"}""")
        }
      }
    }) { sender, _, database ->
      val id = sender.runPlan()
      sender.confirmSave(id)
      assertEquals(listOf(id, id), requests.map(::jsonId))
      assertEquals(OutboxSent, database.monitor().outboxItem(id)?.state)
    }
  }

  @Test
  fun decliningRunPlanSaveLeavesTheHostRefusalAsTheOnlyRequest() {
    var question: SaveQuestion? = null
    val results = mutableListOf<CommandResult>()
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse =
        MockResponse().setResponseCode(409).setBody("""{"reason":"unsaved_edits"}""")
    }, onSaveQuestion = { question = it }, onResult = results::add) { sender, server, database ->
      val id = sender.runPlan()
      assertEquals(SaveQuestion(id, "run_plan", ""), question)
      sender.declineSave(id)
      sender.confirmSave(id)
      assertEquals(1, server.requestCount)
      assertEquals(null, database.monitor().outboxItem(id))
      assertEquals("declined", results.single().state)
    }
  }

  @Test
  fun idleHeartbeatsBackOffBeforeRetryingTheSameQueuedSend() {
    val ids = mutableListOf<String>()
    var now = 0L
    withSender(retryClock = { now }, dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        ids += jsonId(request.body.readUtf8())
        return if (ids.size <= 2) MockResponse().setResponseCode(503).setBody("""{"reason":"no_session"}""")
        else MockResponse().setBody("""{"state":"done","turn_id":"t-ready"}""")
      }
    }) { sender, _, database ->
      val idle = pulse(canSend = true, live = null)
      sender.onPulse(idle)
      val id = sender.send("queued")
      now = 999L
      sender.onPulse(idle)
      assertEquals(listOf(id), ids)
      now = 1_000L
      sender.onPulse(idle)
      assertEquals(listOf(id, id), ids)
      now = 2_999L
      sender.onPulse(idle)
      assertEquals(listOf(id, id), ids)
      now = 3_000L
      sender.onPulse(idle)
      assertEquals(listOf(id, id, id), ids)
      assertEquals(OutboxSent, database.monitor().outboxItem(id)?.state)
    }
  }

  @Test
  fun aBusyRefusalIsRetriedWithTheSameId() {
    val ids = ArrayList<String>()
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val raw = request.body.readUtf8()
        ids += jsonId(raw)
        if (ids.size == 1) {
          return MockResponse().setResponseCode(409).setBody("""{"reason":"busy","message":"Busy."}""")
        }
        return MockResponse().setBody("""{"state":"done","turn_id":"t-busy"}""")
      }
    }) { sender, server, _ ->
      sender.onPulse(pulse(canSend = true, live = null))
      sender.send("later")
      assertEquals(1, server.requestCount)
      sender.onPulse(pulse(canSend = false, live = null))
      assertEquals(1, server.requestCount)
      sender.onPulse(pulse(canSend = true, live = null))
      assertEquals(2, server.requestCount)
      assertEquals(ids[0], ids[1])
    }
  }

  @Test
  fun aTerminalErrorDoesNotBlockTheNextPrompt() {
    val texts = ArrayList<String>()
    withSender(dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val raw = request.body.readUtf8()
        texts += raw
        if (raw.contains("bad")) return MockResponse().setResponseCode(400).setBody("""{"reason":"protocol","message":"No."}""")
        return MockResponse().setBody("""{"state":"done","turn_id":"t-next"}""")
      }
    }) { sender, server, database ->
      sender.linkUp = false
      val bad = sender.send("bad")
      val next = sender.send("next")
      sender.linkUp = true
      sender.onPulse(pulse(canSend = true, live = null))
      assertEquals(2, server.requestCount)
      assertTrue(texts[0].contains("bad"))
      assertTrue(texts[1].contains("next"))
      assertEquals(OutboxFailed, database.monitor().outboxItem(bad)?.state)
      assertEquals(OutboxSent, database.monitor().outboxItem(next)?.state)
    }
  }

  @Test
  fun shutdownDuringAQueuedSendResumesTheSamePrompt() {
    val database = openTestDatabase()
    val server = MockWebServer()
    val client = OkHttpClient.Builder().retryOnConnectionFailure(false).build()
    val bodies = ArrayList<String>()
    server.dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        bodies += request.body.readUtf8()
        return MockResponse().setBody("""{"state":"done","turn_id":"t-resumed"}""")
      }
    }
    server.start()
    try {
      val first = CommandSender(database, client, server.url("/"), "desk", clock = { 1_000L })
      first.linkUp = false
      val id = first.send("queued")
      val row = database.monitor().outboxItem(id)
      database.monitor().replaceOutbox(row!!.copy(state = OutboxSending))
      val resumed = CommandSender(database, client, server.url("/"), "desk", clock = { 2_000L })
      assertEquals(OutboxSending, database.monitor().outboxItem(id)?.state)
      resumed.linkUp = true
      resumed.onPulse(pulse(canSend = true, live = null))
      assertEquals(1, server.requestCount)
      assertTrue(bodies.single().contains(id))
      assertTrue(bodies.single().contains("queued"))
    } finally {
      server.shutdown()
      client.dispatcher.executorService.shutdownNow()
      database.close()
    }
  }
}

private fun approvalNoticeFor(id: String) = ApprovalNotice(true, id, "tool", "", "", true)

private fun pulse(canSend: Boolean, live: String?): String {
  val liveJson = if (live == null) "null" else """{"turn_id":"$live","turn_index":1,"rev":1,"item":null}"""
  return """{"epoch":"e","rev":1,"status":{"can_send":$canSend},"conversation":{"id":"c","title":"","etag":"","turn_count":0},"live":$liveJson,"plan":{"path":"","etag":""},"lists":{"conversations":"","plans":"","tasks":""},"approval":null}"""
}

private fun jsonId(body: String): String = parseJson(body)?.text("id").orEmpty()

private fun jsonType(body: String): String = parseJson(body)?.text("type").orEmpty()

private fun withSender(
  dispatcher: Dispatcher,
  onSaveQuestion: (SaveQuestion) -> Unit = {},
  onResult: (CommandResult) -> Unit = {},
  retryClock: () -> Long = java.util.concurrent.atomic.AtomicLong().let { time -> { time.addAndGet(15_000L) } },
  body: (CommandSender, MockWebServer, computing.michell.monitor.data.MonitorDatabase) -> Unit
) {
  val database = openTestDatabase()
  val server = MockWebServer()
  val client = OkHttpClient.Builder().retryOnConnectionFailure(false).build()
  server.dispatcher = dispatcher
  server.start()
  val sender = CommandSender(
    database, client, server.url("/"), "desk", clock = { 1_000L }, onSaveQuestion = onSaveQuestion, onResult = onResult,
    retryClock = retryClock
  )
  try {
    body(sender, server, database)
  } finally {
    server.shutdown()
    client.dispatcher.executorService.shutdownNow()
    database.close()
  }
}
