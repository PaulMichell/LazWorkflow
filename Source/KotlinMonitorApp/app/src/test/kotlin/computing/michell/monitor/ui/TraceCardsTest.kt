package computing.michell.monitor.ui

/* Assistant card captions (c) 2026 Michell Computing. */

import computing.michell.monitor.ui.model.WireBlock
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TraceCardsTest {
  @Test
  fun thinkingTitleAndFooterMatchTheAssistant() {
    assertEquals("Thinking", thinkingCardTitle("", false, 0))
    assertEquals("Thinking… 0:04", thinkingCardTitle("", true, 4000))
    assertEquals("Thinking… 1:02", thinkingCardTitle("Thinking… 1:02", true, 90000))
    assertEquals("Thinking", thinkingCardTitle("Thinking… 0:04", false, 4000))
    assertEquals("Thought for 0:12", thoughtFooter(false, 12000))
    assertEquals("", thoughtFooter(true, 12000))
    assertEquals("", thoughtFooter(false, 0))
  }

  @Test
  fun toolCaptionUsesTheAssistantHeaderNotAStatusWord() {
    val caption = toolCardCaption("read_file  ConversationScreen.kt", "read_file", false, true, 1500)
    assertEquals("read_file  ConversationScreen.kt  1.5s", caption)
    assertEquals("grep  Plan.md …", toolCardCaption("grep  Plan.md", "grep", true, true, 0))
    assertEquals("read_file — failed", toolCardCaption("", "read_file", false, false, 0))
    assertFalse(caption.contains(" ok"))
  }

  @Test
  fun aNamedToolIsStillAToolAndThinkingStartsOpenWhenShown() {
    val lost = WireBlock("", "id", "", "read_file", "call-1", "body", false, true, 0, emptyList())
    assertEquals("tool", displayKind(lost))
    assertFalse(cardStartsOpen("thinking"))
    assertTrue(cardStartsOpen("thinking", true))
    assertFalse(cardStartsOpen("tool", true))
    assertFalse(cardStartsOpen("subagent", true))
    assertTrue(blockShown(lost, true, true))
    assertFalse(blockShown(lost, true, false))
  }

  @Test
  fun noteHeaderMatchesTheDesktop() {
    assertEquals("Note", noteCardTitle(""))
    assertEquals("Note", noteCardTitle("   "))
    assertEquals("Note", noteCardTitle("Note"))
    assertEquals("screenshot.png", noteCardTitle("screenshot.png"))
  }

  @Test
  fun aRunningThoughtWaitsForItsBody() {
    val running = WireBlock("thinking", "think-1", "Thinking…", "", "", "", true, true, 0, emptyList())
    assertFalse(blockShown(running, true, false))
    assertFalse(blockShown(running.copy(body = " "), true, false))
    val first = running.copy(body = "First")
    assertTrue(blockShown(first, true, false))
    assertTrue(blockShown(first.copy(body = "First step"), true, false))
    assertFalse(blockShown(first, false, true))
    assertFalse(blockShown(running, false, true))
    val idle = WireBlock("thinking", "think-1", "", "", "", "   ", false, true, 0, emptyList())
    assertFalse(blockShown(idle, true, true))
    assertFalse(blockShown(idle.copy(title = "Thinking"), true, true))
    assertFalse(blockShown(idle.copy(title = "Thinking… 0:04"), true, true))
    assertTrue(blockShown(idle.copy(title = "Thinking", deferred = true), true, true))
    assertTrue(blockShown(idle.copy(body = "Actual thought"), true, true))
  }

  @Test
  fun anEmptySteerStillShowsItsTitle() {
    val steer = WireBlock("steer", "s1", "Steer", "", "", "", true, true, 0, emptyList())
    assertTrue(blockShown(steer, true, true))
    assertTrue(blockShown(steer.copy(running = false), true, true))
    assertFalse(blockShown(WireBlock("user", "u1", "User", "", "", "", false, true, 0, emptyList()), true, true))
  }
}
