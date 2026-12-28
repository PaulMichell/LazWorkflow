package computing.michell.monitor.data

/* Retention removes the oldest rows of the configured assistant and keeps its
   current conversation and unsent commands. Another assistant is left alone.
   (c) 2026 Michell Computing. */

import org.junit.Assert.assertEquals
import org.junit.Test

class RetentionTest {
  @Test
  fun oldestConversationsAndImagesGoAndCurrentAndUnsentStay() {
    val database = openTestDatabase()
    try {
      val dao = database.monitor()
      dao.replaceHost(host("10.0.0.8:56122"))
      dao.replaceConversation(conversation("current", updatedAt = 1, title = "Current", current = true))
      dao.replaceConversation(conversation("old", updatedAt = 2, title = "Old"))
      dao.replaceConversation(conversation("mid", updatedAt = 3, title = "Mid"))
      dao.replaceConversation(conversation("new", updatedAt = 4, title = "New"))
      dao.replaceTurn(turn("t-old", index = 0, prompt = "old", conversationId = "old"))
      dao.replaceTurn(turn("t-current", index = 0, prompt = "now", conversationId = "current"))
      dao.replaceItem(item("i-old", ordinal = 0, title = "old", turnId = "t-old"))
      dao.replaceItem(item("i-current", ordinal = 0, title = "now", turnId = "t-current"))
      dao.replaceImage(image("old-pic", name = "old.png", modifiedAt = 10, size = 50, turnId = "t-old"))
      dao.replaceImage(image("mid-pic", name = "mid.png", modifiedAt = 20, size = 50, turnId = "t-current"))
      dao.replaceImage(image("new-pic", name = "new.png", modifiedAt = 30, size = 40, turnId = "t-current"))
      dao.replaceOutbox(outbox("pending-1", createdAt = 1, type = "send", state = OutboxPending))
      dao.replaceOutbox(outbox("sent-1", createdAt = 2, type = "stop", state = OutboxSent))

      val removed = database.retain("10.0.0.8:56122", RetentionLimits(conversationCap = 2, imageBudgetBytes = 80))
      val left = dao.conversations().map { it.id }
      assertEquals(listOf("old"), removed.conversations.map { it.id })
      assertEquals(listOf("new", "mid", "current"), left)
      // The dropped chat's picture is returned as well, so its file is deleted.
      assertEquals(listOf("old-pic", "mid-pic"), removed.images.map { it.id })
      assertEquals(listOf("new-pic"), dao.images().map { it.id })
      assertEquals(listOf("pending-1", "sent-1"), dao.outbox().map { it.commandId })
      assertEquals(OutboxPending, dao.outbox().first().state)
    } finally {
      database.close()
    }
  }

  @Test
  fun defaultsMatchTheOldCacheLimits() {
    assertEquals(50, DefaultConversationCap)
    assertEquals(128L * 1024L * 1024L, DefaultImageBudgetBytes)
    assertEquals(emptyList<String>(), conversationsToDrop(emptyList(), -1, "10.0.0.8:56122").map { it.id })
    assertEquals(emptyList<String>(), imagesToDrop(emptyList(), -1).map { it.id })
  }

  @Test
  fun twoAssistantKeysStaySeparateUnderTheConfiguredQueryAndRetention() {
    val configured = "10.0.0.8:56122"
    val other = "10.0.0.2:56122"
    val database = openTestDatabase()
    try {
      val dao = database.monitor()
      dao.replaceHost(host(configured))
      dao.replaceHost(host(other))
      dao.replaceConversation(conversation("same", updatedAt = 1, title = "Configured", current = true).copy(host = configured))
      dao.replaceConversation(conversation("same", updatedAt = 1, title = "Other", current = true).copy(host = other))
      dao.replaceConversation(conversation("old", updatedAt = 2, title = "Old").copy(host = configured))
      dao.replaceConversation(conversation("other-old", updatedAt = 2, title = "Other old").copy(host = other))
      dao.replaceTurn(turn("t-same", index = 0, prompt = "now", conversationId = "same", host = configured))
      dao.replaceTurn(turn("t-other", index = 0, prompt = "other", conversationId = "same", host = other))
      dao.replaceImage(image("pic-configured", name = "a.png", modifiedAt = 10, size = 50, turnId = "t-same"))
      dao.replaceImage(image("pic-other", name = "b.png", modifiedAt = 1, size = 50, turnId = "t-other"))
      dao.replaceOutbox(outbox("pending-c", createdAt = 1, type = "send", state = OutboxPending).copy(host = configured))
      dao.replaceOutbox(outbox("pending-o", createdAt = 1, type = "send", state = OutboxPending).copy(host = other))

      assertEquals(listOf("old", "same"), dao.conversationsForAssistant(configured).map { it.id })
      assertEquals(listOf(configured), dao.conversationsForAssistant(configured).map { it.host }.distinct())
      assertEquals(listOf("other-old", "same"), dao.conversationsForAssistant(other).map { it.id })
      assertEquals(listOf("pending-c"), dao.outboxForAssistant(configured).map { it.commandId })

      val removed = database.retain(configured, RetentionLimits(conversationCap = 0, imageBudgetBytes = 0))
      assertEquals(listOf("old"), removed.conversations.map { it.id })
      assertEquals(listOf("same"), dao.conversationsForAssistant(configured).map { it.id })
      assertEquals(true, dao.conversationsForAssistant(configured).single().current)
      assertEquals(listOf("other-old", "same"), dao.conversationsForAssistant(other).map { it.id })
      assertEquals("Other", dao.conversation(other, "same")?.title)
      assertEquals(listOf("pic-other"), dao.images().map { it.id })
      assertEquals(listOf("pending-c", "pending-o"), dao.outbox().map { it.commandId }.sorted())
      assertEquals(OutboxPending, dao.outboxForAssistant(configured).single().state)
    } finally {
      database.close()
    }
  }
}
