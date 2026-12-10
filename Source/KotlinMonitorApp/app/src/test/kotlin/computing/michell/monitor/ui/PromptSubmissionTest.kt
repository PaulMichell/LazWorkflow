package computing.michell.monitor.ui

/* Composer submission and outbox ownership (c) 2026 Michell Computing. */

import computing.michell.monitor.data.OutboxPending
import computing.michell.monitor.data.openTestDatabase
import computing.michell.monitor.net.CommandSender
import okhttp3.OkHttpClient
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Test

class PromptSubmissionTest {
  @Test
  fun recordedPromptSurvivesDisconnectAndGoesToItsOriginalDesktop() {
    val database = openTestDatabase()
    try {
      MockWebServer().use { server ->
        server.start()
        val sender = CommandSender(database, OkHttpClient(), server.url("/"), "original")
        val id = sender.recordSend("first draft", "build")
        sender.linkUp = false
        sender.flushPrompts()

        val row = database.monitor().outboxForAssistant("original").single()
        assertEquals(id, row.commandId)
        assertEquals(OutboxPending, row.state)
        assertEquals(0, server.requestCount)
        assertEquals(0, database.monitor().outboxForAssistant("other").size)

        server.enqueue(MockResponse().setBody("""{"state":"done"}"""))
        server.enqueue(MockResponse().setBody("""{"state":"accepted","turn_id":"t-1"}"""))
        // On an idle reconnect the latest snapshot arrives before the link wakes the drain.
        sender.onPulse("""{"epoch":"e","rev":1,"status":{"can_send":true},"conversation":{"id":"c","title":"","etag":"","turn_count":0},"live":null,"plan":{"path":"","etag":""},"lists":{"conversations":"","plans":"","tasks":""},"approval":null}""")
        assertEquals(0, server.requestCount)
        sender.noteLink(true)
        assertEquals(2, server.requestCount)
        assertFalse(sender.editPrompt(id, "late edit"))
        assertEquals(2, server.requestCount)
      }
    } finally {
      database.close()
    }
  }

  @Test
  fun recordingFailsWhenStorageIsUnavailable() {
    val database = openTestDatabase()
    val sender = CommandSender(database, OkHttpClient(), "http://localhost/".toHttpUrl(), "desk")
    database.close()

    assertThrows(IllegalStateException::class.java) { sender.recordSend("keep this draft", "") }
  }

  @Test
  fun steeringReportsLinkAndDesktopFailures() {
    val database = openTestDatabase()
    try {
      MockWebServer().use { server ->
        server.start()
        val sender = CommandSender(database, OkHttpClient(), server.url("/"), "desk")
        sender.linkUp = false
        assertEquals("The link is down.", sender.steerFailure("draft"))
        assertEquals(0, server.requestCount)

        sender.linkUp = true
        server.enqueue(MockResponse().setResponseCode(409).setBody("""{"reason":"busy","message":"Try again."}"""))
        assertEquals("Try again.", sender.steerFailure("draft"))
        server.enqueue(MockResponse().setBody("""{"state":"done"}"""))
        assertEquals(null, sender.steerFailure("draft"))
      }
    } finally {
      database.close()
    }
  }
}