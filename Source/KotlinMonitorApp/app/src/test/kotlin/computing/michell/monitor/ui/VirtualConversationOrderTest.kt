package computing.michell.monitor.ui

/* A live turn stays at its desktop index. A pending prompt is not drawn after that turn. */

import computing.michell.monitor.ui.model.PendingPromptMark
import computing.michell.monitor.ui.model.PromptDelivery
import computing.michell.monitor.ui.model.WireBlock
import computing.michell.monitor.ui.model.WireTurn
import org.junit.Assert.assertEquals
import org.junit.Test

class VirtualConversationOrderTest {
  private fun turn(index: Int) = WireTurn(index, "t$index", "build", "", "Turn $index", "")

  @Test
  fun liveTurnKeepsItsDesktopIndex() {
    val live = turn(2).copy(id = "live", live = true, prompt = "middle")
    val slots = virtualSlots(listOf(turn(1), turn(3)), live, sending = true)
    assertEquals(listOf(1, 2, 3), slots.map { it.turnIndex })
    assertEquals(listOf(false, true, false), slots.map { it.live })
  }

  @Test
  fun deliveryCaptionClearsWhenThePromptIsSupersededOrRunning() {
    val prompt = PendingPromptMark("cmd", "Prompt", false, delivery = PromptDelivery.Received)
    assertEquals("Received · waiting for sync", promptDeliveryCaption(prompt))
    assertEquals("", promptDeliveryCaption(prompt.copy(showStatus = false)))
    assertEquals("", promptDeliveryCaption(prompt.copy(delivery = PromptDelivery.Running)))
  }

  @Test
  fun emptyUserItemUsesTheTurnPromptBeforeThePreview() {
    val user = WireBlock("user", "prompt", "User", "", "", "", false, true, 0, emptyList())
    val answer = user.copy(kind = "answer", blockId = "answer", title = "", body = "Reply")
    val outline = turn(1).copy(promptPreview = "Preview", blocks = listOf(user, answer))
    assertEquals(listOf("Full prompt", "Reply"), shownBlocks(outline.copy(prompt = "Full prompt"), true, true).map { it.body })
    assertEquals(listOf("Preview", "Reply"), shownBlocks(outline, true, true).map { it.body })
    assertEquals(listOf("Reply"), shownBlocks(outline.copy(promptPreview = ""), true, true).map { it.body })
  }

  @Test
  fun pendingPromptIsInsertedBeforeTheLiveTurn() {
    val rows = conversationRows(listOf(turn(1)), turn(2).copy(id = "live", live = true, prompt = "now"), true, true, true)
    val at = pendingInsertIndex(rows, "live")
    assertEquals(rows.indexOfFirst { it.turnId == "live" }, at)
    assert(at < rows.size)
  }
}
