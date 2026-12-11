package computing.michell.monitor.ui

/* Offline prompts and a cached conversation with no host (c) 2026 Michell Computing. */

import computing.michell.monitor.data.ConversationRow
import computing.michell.monitor.data.HostRow
import computing.michell.monitor.data.OutboxRow
import computing.michell.monitor.data.OutboxSent
import computing.michell.monitor.data.PlanCacheRow
import computing.michell.monitor.data.TurnRow
import computing.michell.monitor.data.openTestDatabase
import computing.michell.monitor.net.CommandSender
import computing.michell.monitor.net.LinkState
import computing.michell.monitor.ui.model.MonitorLink
import computing.michell.monitor.ui.model.PromptDelivery
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class OfflinePromptTest {
  @Test
  fun twoOfflinePromptsAreSentInOrderAndClearAsTurnsAppear() {
    val database = openTestDatabase()
    val server = MockWebServer()
    val client = OkHttpClient.Builder().retryOnConnectionFailure(false).build()
    val bodies = ArrayList<String>()
    server.dispatcher = object : Dispatcher() {
      override fun dispatch(request: RecordedRequest): MockResponse {
        val raw = request.body.readUtf8()
        bodies += raw
        return MockResponse().setBody("""{"state":"accepted","turn_id":"t-${bodies.size}"}""")
      }
    }
    server.start()
    val sender = CommandSender(database, client, server.url("/"), "desk", clock = { 1_000L })
    sender.linkUp = false
    try {
      val dao = database.monitor()
      dao.replaceHost(HostRow("desk", "", "desk", "", 0))
      dao.replaceConversation(ConversationRow("c1", "desk", "Notes", "e", 0, true, 1L))
      val firstId = sender.send("first prompt")
      val secondId = sender.send("second prompt")
      var screen = projectMonitor(dao, "", LinkState.Stopped, 0L, paired = true)
      assertEquals(ChipOffline, monitorChip(screen.linkKind, screen.statusBusy).label)
      assertEquals("", screen.banner)
      assertEquals(listOf(PromptDelivery.Queued, PromptDelivery.Queued), screen.pendingPrompts.map { it.delivery })
      assertEquals("first prompt", screen.pendingPrompt)
      assertFalse(promptShown(screen, "first prompt"))
      assertTrue(screen.sendWhileOffline)
      val repeated = projectMonitor(dao, "", LinkState.Stopped, 1L, paired = true, previous = screen)
      assertEquals(listOf(firstId, secondId), repeated.pendingPrompts.map { it.id })

      sender.linkUp = true
      sender.onPulse(pulse(canSend = true, live = null))
      assertTrue(bodies[0].contains("first prompt"))
      dao.replaceTurn(TurnRow("t-1", "c1", 1, "e1", "first prompt", "build", 1L, "", 0, "", firstId, "desk"))
      screen = projectMonitor(dao, "", LinkState.Stopped, 0L, paired = true, previous = screen)
      assertEquals("first prompt", screen.pendingPrompt)
      assertEquals(OutboxSent, dao.outboxItem(firstId)?.state)
      sender.onPulse(pulse(canSend = false, live = "t-1", commandId = firstId))
      screen = projectMonitor(dao, "", LinkState.Stopped, 1L, paired = true, previous = screen)
      assertEquals(null, dao.outboxItem(firstId))
      assertEquals("second prompt", screen.pendingPrompt)
      assertEquals("", screen.banner)

      sender.onPulse(pulse(canSend = true, live = null))
      assertTrue(bodies[1].contains("second prompt"))
      dao.replaceTurn(TurnRow("t-2", "c1", 2, "e2", "second prompt", "build", 2L, "", 0, "", secondId, "desk"))
      screen = projectMonitor(dao, "", LinkState.Connected(2L), 2L, paired = true, previous = screen)
      assertEquals("second prompt", screen.pendingPrompt)
      sender.onPulse(pulse(canSend = false, live = "t-2", commandId = secondId))
      screen = projectMonitor(dao, "", LinkState.Connected(3L), 3L, paired = true, previous = screen)
      assertEquals("", screen.pendingPrompt)
      assertFalse(screen.banner.contains("prompt waiting") || screen.banner.contains("prompts waiting"))
      assertEquals(listOf("first prompt", "second prompt"), bodies.map { textOf(it) })
    } finally {
      server.shutdown()
      client.dispatcher.executorService.shutdownNow()
      database.close()
    }
  }

  @Test
  fun aCachedConversationOpensWithNoHost() {
    val database = openTestDatabase()
    try {
      val dao = database.monitor()
      dao.replaceHost(HostRow("desk", "", "desk", "", 0))
      dao.replaceConversation(ConversationRow("c1", "desk", "Notes", "e", 1, true, 5L))
      dao.replaceTurn(TurnRow("t-1", "c1", 1, "e1", "stored prompt", "build", 1L, "", 0, "", "", "desk"))
      dao.replacePlan(PlanCacheRow("desk", "Documents/Plan.md", "Plan", "p", """[{"index":0,"level":1,"title":"Start","parent_title":"","status":"not started","actionable":true}]""", "body"))
      val screen = projectMonitor(dao, "", LinkState.Stopped, 0L, paired = false, reviewedId = "c1")
      assertEquals("c1", screen.conversationId)
      assertEquals("stored prompt", screen.turns.single().prompt)
      assertEquals("Documents/Plan.md", screen.planPath)
      assertEquals("Start", screen.planRows.single().title)
      assertEquals(MonitorLink.Unpaired, screen.linkKind)
      assertTrue(screen.disconnected)
      assertEquals(listOf("c1"), dao.conversations().map { it.id })
    } finally {
      database.close()
    }
  }

  @Test
  fun aProjectionDoesNotClearAPromptThePulseHasNotNamed() {
    val database = openTestDatabase()
    try {
      val dao = database.monitor()
      dao.replaceHost(HostRow("desk", "", "desk", "", 0))
      dao.replaceOutbox(OutboxRow(
        "cmd-stuck", "desk", "send", """{"text":"?FishAudioDrama3","save_first":false}""", 1L, OutboxSent, ""
      ))
      val stuck = projectMonitor(dao, "", LinkState.Stopped, 0L, paired = true)
      assertEquals("", stuck.banner)
      assertEquals(PromptDelivery.Received, stuck.pendingPrompts.single().delivery)
      assertEquals(OutboxSent, dao.outboxItem("cmd-stuck")?.state)
      dao.deleteOutbox("cmd-stuck")
      dao.replaceConversation(ConversationRow("c1", "desk", "Notes", "e", 0, true, 1L))

      val kept = """{"text":"?FishAudioDrama3","save_first":false,"turn_id":"live-turn"}"""
      dao.replaceOutbox(OutboxRow("cmd-live", "desk", "send", kept, 2L, OutboxSent, ""))
      val during = projectMonitor(dao, pulse(true, "live-turn"), LinkState.Connected(1L), 1L, paired = true)
      assertEquals("", during.banner)
      assertEquals(PromptDelivery.Running, during.pendingPrompts.single().delivery)
      val after = projectMonitor(dao, pulse(true, "next-turn"), LinkState.Connected(2L), 2L, paired = true)
      assertEquals(PromptDelivery.Received, after.pendingPrompts.single().delivery)
      assertEquals(OutboxSent, dao.outboxItem("cmd-live")?.state)
      dao.replaceTurn(TurnRow("live-turn", "c1", 1, "e", "?FishAudioDrama3", "build", 3L, "", 0, "", "", "desk"))
      val synced = projectMonitor(dao, pulse(true, null), LinkState.Connected(3L), 3L, paired = true)
      val repeated = projectMonitor(dao, pulse(true, null), LinkState.Connected(4L), 4L, paired = true, previous = synced)
      assertEquals(PromptDelivery.Received, repeated.pendingPrompts.single().delivery)
      assertEquals(OutboxSent, dao.outboxItem("cmd-live")?.state)
      val named = projectMonitor(dao, pulse(true, "live-turn", "cmd-live"), LinkState.Connected(5L), 5L, paired = true, previous = repeated)
      assertTrue(named.pendingPrompts.isEmpty())
      assertEquals(OutboxSent, dao.outboxItem("cmd-live")?.state)
    } finally {
      database.close()
    }
  }

  @Test
  fun failedPromptOffersRetryOnlyWithBlankComposerAndReusesCommandId() {
    val database = openTestDatabase()
    val client = OkHttpClient()
    val server = MockWebServer()
    server.start()
    try {
      val dao = database.monitor()
      val sender = CommandSender(database, client, server.url("/"), "desk", newId = { "same-id" })
      sender.recordSend("keep this prompt", "", "c1")
      dao.replaceConversation(ConversationRow("c1", "desk", "Notes", "e", 0, true, 1L))
      server.enqueue(MockResponse().setResponseCode(403).setBody("""{"state":"failed","reason":"refused"}"""))
      sender.onPulse(pulse(true, null))
      val original = server.takeRequest().body.readUtf8()
      val failed = projectMonitor(dao, pulse(true, null), LinkState.Connected(1L), 1L, paired = true)
      assertEquals(PromptDelivery.Failed, failed.pendingPrompts.single().delivery)
      assertEquals("same-id", retryablePrompt(failed)?.id)
      assertEquals(null, retryablePrompt(failed.copy(draft = "new draft")))
      assertEquals("same-id", retryablePrompt(failed.copy(draft = ""))?.id)

      sender.linkUp = false
      assertFalse(sender.retryPrompt("same-id", "another-chat"))
      assertTrue(sender.retryPrompt("same-id", "c1"))
      val queued = projectMonitor(dao, "", LinkState.Stopped, 2L, paired = true)
      assertEquals(PromptDelivery.Queued, queued.pendingPrompts.single().delivery)
      assertEquals(null, retryablePrompt(queued))
      server.enqueue(MockResponse().setBody("""{"state":"accepted","turn_id":"t1"}"""))
      sender.linkUp = true
      sender.onPulse(pulse(true, null))
      assertEquals(original, server.takeRequest().body.readUtf8())
      assertFalse(original.contains("phone_conversation_id"))
    } finally {
      server.shutdown()
      client.dispatcher.executorService.shutdownNow()
      database.close()
    }
  }
}

private fun pulse(canSend: Boolean, live: String?, commandId: String = ""): String {
  val command = if (commandId.isEmpty()) "" else ""","client_command_id":"$commandId""""
  val liveJson = if (live == null) "null" else """{"turn_id":"$live","turn_index":1,"rev":1,"item":null$command}"""
  return """{"epoch":"e","rev":1,"server_time":"2026-11-24T10:15:02.120Z","status":{"available":true,"busy":false,"sending":false,"can_send":$canSend},"conversation":{"id":"c1","title":"Notes","etag":"e","turn_count":1},"live":$liveJson,"plan":{"path":"","etag":"","running":false,"item":""},"lists":{"conversations":"","plans":"","tasks":""},"approval":null}"""
}

private fun textOf(body: String): String {
  val marker = "\"text\":\""
  val start = body.indexOf(marker)
  if (start < 0) return ""
  val from = start + marker.length
  val end = body.indexOf('"', from)
  if (end < 0) return ""
  return body.substring(from, end)
}
