package computing.michell.monitor.ui

/* Prompt acknowledgement across completed-turn synchronisation (c) 2026 Michell Computing. */

import computing.michell.monitor.ui.model.MonitorUi
import computing.michell.monitor.ui.model.PendingPromptMark
import computing.michell.monitor.ui.model.WireBlock
import computing.michell.monitor.ui.model.WireTurn
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PromptAcknowledgementTest {
  private fun turn(id: String, text: String) = WireTurn(
    0, id, "build", "", text, "", live = false,
    blocks = listOf(WireBlock("user", "$id-user", "", "", "", text, false, true, 0, emptyList()))
  )

  @Test
  fun completedSnapshotAcknowledgesPendingPromptWithoutLiveTurn() {
    val state = MonitorUi(pendingPrompt = "fix this", turns = listOf(turn("new", "fix this")))
    assertTrue(promptShown(state, state.pendingPrompt))
  }

  @Test
  fun olderIdenticalPromptCannotAcknowledgeResubmission() {
    val old = turn("old", "fix this")
    val baseline = promptBaselineOf(null, listOf(old))
    val pending = MonitorUi(pendingPrompt = "fix this", promptBaseline = baseline, turns = listOf(old))
    assertFalse(promptShown(pending, pending.pendingPrompt))
    assertTrue(promptShown(pending.copy(turns = listOf(old, turn("new", "fix this"))), pending.pendingPrompt))
  }

  @Test
  fun previewOrAssistantTextDoesNotAcknowledgeSubmission() {
    val preview = turn("new", "fix this").copy(blocks = emptyList())
    assertFalse(promptShown(MonitorUi(turns = listOf(preview)), "fix this"))
    val answer = turn("new", "fix this").let { row -> row.copy(blocks = row.blocks.map { it.copy(kind = "answer") }) }
    assertFalse(promptShown(MonitorUi(turns = listOf(answer)), "fix this"))
  }

  @Test
  fun desktopContextNoteDoesNotKeepThePromptWaiting() {
    val noted = "fix this\n\n*(IDE context attached for the model: selected target + relevant editor.)*"
    assertTrue(promptShown(MonitorUi(turns = listOf(turn("new", noted))), "fix this"))
  }

  @Test
  fun theDesktopContextNoteIsNotShownInAUserCard() {
    val noted = "fix this\n\n*(IDE context attached for the model: selected target + relevant editor.)*"
    val shown = shownBlocks(turn("new", noted), showThinking = true, showTools = true)
    assertEquals("fix this", shown.single().body)
    assertEquals("fix this", withoutContextNote("fix this\n\n(IDE context attached for the model: selected target + relevant editor.)"))
    assertEquals("plain prompt", withoutContextNote("plain prompt"))
  }

  @Test
  fun aPromptOnItsOwnLineAfterANoteIsTheSamePrompt() {
    assertTrue(samePromptText("?FishAudioDrama3", "Working\n?FishAudioDrama3"))
    assertFalse(samePromptText("?FishAudioDrama3", "Working on FishAudioDrama3"))
  }

  @Test
  fun anEmptyUserBlockStillAcknowledgesTheTurnPrompt() {
    val noted = "?FishAudioDrama3\n\n*(IDE context attached for the model: selected target + relevant editor.)*"
    val sent = PendingPromptMark("cmd", "?FishAudioDrama3", editable = false, dismissable = true)
    val live = WireTurn(
      1, "turn", "build", "", noted, "", prompt = noted, live = true,
      blocks = listOf(WireBlock("user", "user", "", "", "", "", false, true, 0, emptyList()))
    )
    assertTrue(pendingPromptMarks(listOf(sent), emptySet(), emptyList(), live, emptySet()).isEmpty())
  }

  @Test
  fun anUnsentDuplicateIsNotClearedByHistory() {
    val pending = PendingPromptMark("cmd", "fix this", editable = true, dismissable = true)
    val left = pendingPromptMarks(listOf(pending), emptySet(), listOf(turn("old", "fix this")), null, emptySet())
    assertEquals(listOf("fix this"), left.map { it.text })
  }

  @Test
  fun aLegacySentRowIsStaleAndALiveTurnIsNot() {
    assertTrue(sentPromptStale("""{"text":"?FishAudioDrama3"}""", "sent", "other", false))
    assertFalse(sentPromptStale("""{"text":"x","turn_id":"live"}""", "sent", "live", true))
    assertTrue(sentPromptStale("""{"text":"x","turn_id":"old"}""", "sent", "live", true))
    assertFalse(sentPromptStale("""{"text":"x","turn_id":"live"}""", "sent", null, false))
  }
}
