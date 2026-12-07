package computing.michell.monitor.ui

/* A live turn stays at its desktop index. A pending prompt is not drawn after that turn. */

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
  fun pendingPromptIsInsertedBeforeTheLiveTurn() {
    val rows = conversationRows(listOf(turn(1)), turn(2).copy(id = "live", live = true, prompt = "now"), true, true, true)
    val at = pendingInsertIndex(rows, "live")
    assertEquals(rows.indexOfFirst { it.turnId == "live" }, at)
    assert(at < rows.size)
  }
}
