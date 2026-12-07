package computing.michell.monitor.ui

/* Offline prompts and a cached conversation with no host (c) 2026 Michell Computing. */

import computing.michell.monitor.data.ConversationRow
import computing.michell.monitor.data.HostRow
import computing.michell.monitor.data.PlanCacheRow
import computing.michell.monitor.data.TurnRow
import computing.michell.monitor.data.openTestDatabase
import computing.michell.monitor.net.CommandSender
import computing.michell.monitor.net.LinkState
import computing.michell.monitor.ui.model.MonitorLink
import computing.michell.monitor.ui.model.waitingPromptBanner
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
      sender.send("first prompt")
      sender.send("second prompt")
      var screen = projectMonitor(dao, "", LinkState.Stopped, 0L, paired = true)
      assertEquals(ChipOffline, monitorChip(screen.linkKind, screen.statusBusy).label)
      assertEquals(waitingPromptBanner(2), screen.banner)
      assertEquals("first prompt", screen.pendingPrompt)
      assertFalse(promptShown(screen, "first prompt"))
      assertTrue(screen.sendWhileOffline)

      sender.linkUp = true
      sender.onPulse(pulse(canSend = true, live = null))
      assertTrue(bodies[0].contains("first prompt"))
      dao.replaceTurn(TurnRow("t-1", "c1", 1, "e1", "first prompt", "build", 1L, "", 0, "", "", "desk"))
      screen = projectMonitor(dao, "", LinkState.Stopped, 0L, paired = true, previous = screen)
      assertTrue(promptShown(screen.copy(pendingPrompt = "first prompt"), "first prompt"))
      assertEquals("second prompt", screen.pendingPrompt)
      assertEquals(waitingPromptBanner(1), screen.banner)

      sender.onPulse(pulse(canSend = false, live = "t-1"))
      sender.onPulse(pulse(canSend = true, live = null))
      assertTrue(bodies[1].contains("second prompt"))
      dao.replaceTurn(TurnRow("t-2", "c1", 2, "e2", "second prompt", "build", 2L, "", 0, "", "", "desk"))
      screen = projectMonitor(dao, "", LinkState.Connected(2L), 2L, paired = true, previous = screen)
      assertEquals("", screen.pendingPrompt)
      assertFalse(waitingPromptBanner(screen.banner))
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
      assertEquals(listOf("c1"), cacheRecords(dao.conversations()).map { it.id })
    } finally {
      database.close()
    }
  }
}

private fun pulse(canSend: Boolean, live: String?): String {
  val liveJson = if (live == null) "null" else """{"turn_id":"$live","turn_index":1,"rev":1,"item":null}"""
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
