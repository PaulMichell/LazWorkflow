package computing.michell.monitor.ui

/* Connection chip and lazy row keys (c) 2026 Michell Computing. */

import computing.michell.monitor.ui.model.ConnectingBanner
import computing.michell.monitor.ui.model.IdleOfflineBanner
import computing.michell.monitor.ui.model.OfflineBanner
import computing.michell.monitor.ui.model.statusConnectionLabel
import computing.michell.monitor.ui.model.statusNotice
import computing.michell.monitor.ui.model.LinkPhase
import computing.michell.monitor.ui.model.NoSessionMessage
import computing.michell.monitor.ui.model.ReconnectingBanner
import computing.michell.monitor.ui.model.WaitingForWifiBanner
import computing.michell.monitor.ui.model.WireBlock
import computing.michell.monitor.ui.model.WireTurn
import java.time.ZoneOffset
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ConnectionChipTest {
  @Test
  fun liveWaitsUntilTheAppliedTailMatches() {
    assertEquals(ChipCatchingUp, monitorChip(computing.michell.monitor.ui.model.MonitorLink.Connected, false, openBehind = true).label)
    assertEquals(ChipBusy, monitorChip(computing.michell.monitor.ui.model.MonitorLink.Connected, true, openBehind = true).label)
    assertEquals(ChipOffline, monitorChip(computing.michell.monitor.ui.model.MonitorLink.Stopped, false, openBehind = true).label)
    assertEquals(ChipLive, monitorChip(computing.michell.monitor.ui.model.MonitorLink.Connected, false, openBehind = false).label)
  }

  @Test
  fun aSavedPairingWithoutAnActiveSessionShowsDisconnected() {
    val inactive = computing.michell.monitor.net.LinkState.Unpaired
    assertEquals(ChipDisconnected, monitorChip(monitorLinkOf(inactive, false, savedPairing = true), false).label)
    assertEquals(ChipUnpaired, monitorChip(monitorLinkOf(inactive, false), false).label)
  }

  @Test
  fun liveAndBusyComeFromTheStateChannel() {
    val idle = connectionChip(LinkPhase.Live, false, false)
    assertEquals(ChipLive, idle.label)
    val patchBusy = connectionChip(LinkPhase.Live, false, false, lastSyncMs = 4L)
    assertEquals(ChipLive, patchBusy.label)
    val stateBusy = connectionChip(LinkPhase.Live, false, true, lastSyncMs = 4L)
    assertEquals(ChipBusy, stateBusy.label)
  }

  @Test
  fun aStaleOpenBlockShowsCatchingUpInsteadOfBusy() {
    val stale = connectionChip(LinkPhase.Live, true, true, openBehind = true)
    assertEquals(ChipCatchingUp, stale.label)
    val matched = connectionChip(LinkPhase.Live, true, true, openBehind = false)
    assertEquals(ChipBusy, matched.label)
    val caughtIdle = connectionChip(LinkPhase.Live, true, false, openBehind = false)
    assertEquals(ChipLive, caughtIdle.label)
    val stillBehind = connectionChip(LinkPhase.Live, true, false, openBehind = true)
    assertEquals(ChipCatchingUp, stillBehind.label)
  }

  @Test
  fun aFinishedTurnClearsBusyWhileAnOlderBodyFetchIsRunning() {
    // A body fetch is not an input. Status busy=false is Live once the open block matches.
    val finished = connectionChip(LinkPhase.Live, true, false, openBehind = false)
    assertEquals(ChipLive, finished.label)
    val stillRunning = connectionChip(LinkPhase.Live, true, true, openBehind = false)
    assertEquals(ChipBusy, stillRunning.label)
  }

  @Test
  fun aLiveCatchUpDoesNotPrintTheLogCursor() {
    val chip = connectionChip(LinkPhase.Live, false, false, lastSyncMs = 413L)
    assertEquals(ChipLive, chip.label)
    assertEquals(ChipSyncing, syncingLabel(413, 0))
  }

  @Test
  fun syncingShowsProgressAndOfflineShowsTheLastSync() {
    assertEquals("Syncing 40%", syncingLabel(4, 10))
    assertTrue(linkSyncing(LinkPhase.Connecting, false, true, false))
    assertFalse(linkSyncing(LinkPhase.Connecting, false, false, false))
    val offline = connectionChip(
      LinkPhase.Disconnected, false, false, 1_700_000_000_000L, ZoneOffset.UTC
    )
    assertTrue(offline.label.startsWith("Offline · "))
    assertFalse(offline.label == ChipOffline)
  }

  @Test
  fun anInUseRetryIsNotOffline() {
    val retry = connectionChip(
      LinkPhase.Disconnected, true, false, 1_700_000_000_000L,
      ZoneOffset.UTC, ReconnectingBanner
    )
    assertFalse(retry.label.startsWith(ChipOffline))
    assertEquals(ChipReconnecting, retry.label)
    val connecting = connectionChip(
      LinkPhase.Connecting, true, false, banner = ReconnectingBanner
    )
    assertEquals(ChipConnecting, connecting.label)
    val paused = connectionChip(
      LinkPhase.Paused, true, false, 1L, banner = ReconnectingBanner
    )
    assertTrue(paused.label.startsWith(ChipOffline))
    val idle = connectionChip(
      LinkPhase.Disconnected, true, false, 1L, banner = IdleOfflineBanner
    )
    assertTrue(idle.label.startsWith(ChipOffline))
    val wifi = connectionChip(
      LinkPhase.Disconnected, true, false, 1L, banner = WaitingForWifiBanner
    )
    assertTrue(wifi.label.startsWith(ChipOffline))
    val unpaired = connectionChip(
      LinkPhase.Disconnected, false, false, banner = ReconnectingBanner
    )
    assertEquals(ChipOffline, unpaired.label)
    val busy = connectionChip(
      LinkPhase.Live, true, true, banner = ReconnectingBanner
    )
    assertEquals(ChipBusy, busy.label)
  }

  @Test
  fun aNoticeDoesNotReplaceTheConnectionChip() {
    assertEquals("", statusNotice(ConnectingBanner))
    assertEquals("", statusNotice(OfflineBanner))
    assertEquals("", statusNotice(PairedElsewhereLabel))
    assertEquals("The desktop did not accept this phone.", statusNotice("auth"))
    assertEquals(NoSessionMessage, statusNotice(NoSessionMessage))
    assertEquals(ChipLive, statusConnectionLabel(ChipLive, NoSessionMessage))
    assertEquals(ChipLive, statusConnectionLabel(ChipLive, "auth"))
    assertEquals(ChipOffline, statusConnectionLabel(ChipOffline, ""))
  }

  @Test
  fun replacedIsPairedElsewhere() {
    val chip = connectionChip(LinkPhase.Paused, false, true, 1L, banner = PairedElsewhereLabel)
    assertTrue(chip.label.startsWith(ChipOffline))
    assertEquals("", statusNotice(PairedElsewhereLabel))
  }

  @Test
  fun rowKeysUseTurnAndBlockIdentity() {
    val turn = WireTurn(
      2, "turn-2", "build", "", "prompt", "",
      blocks = listOf(
        WireBlock("answer", "block-a", "Running", "", "", "first", true, false, 0, emptyList()),
        WireBlock("thinking", "block-b", "Done", "", "", "second", false, true, 0, emptyList())
      )
    )
    val rows = conversationRows(listOf(turn), null, false, true, true)
    assertEquals(conversationRowKey("turn-2", "block-a", 0), rows[0].key)
    assertEquals(conversationRowKey("turn-2", "block-b", 1), rows[1].key)
    assertEquals(foldBlockKey(1, "turn-2", "block-b", 1), foldBlockKey(1, "turn-2", "block-b", 1))
    assertFalse(rows[0].key.contains("Running"))
    assertFalse(rows[1].key.contains("second"))
  }

  @Test
  fun duplicateTurnIdentityDoesNotReuseALazyKey() {
    val first = WireTurn(1, "same", "build", "", "One", "", blocks = listOf(
      WireBlock("answer", "block", "", "", "", "one", false, true, 0, emptyList())
    ))
    val second = WireTurn(1, "same", "build", "", "Two", "", blocks = listOf(
      WireBlock("answer", "block", "", "", "", "two", false, true, 0, emptyList())
    ))
    val rows = conversationRows(listOf(first, second), null, false, true, true)
    assertEquals(2, rows.size)
    assertFalse(rows[0].key == rows[1].key)
  }

  @Test
  fun outlineDoesNotAddATurnAlreadyOnScreen() {
    val shown = WireTurn(3, "turn-3", "build", "", "Shown", "")
    val outline = listOf(
      WireTurn(3, "turn-3", "build", "", "Shown again", ""),
      WireTurn(4, "turn-4", "build", "", "Next", ""),
      WireTurn(4, "turn-4b", "build", "", "Same index", "")
    )
    val added = addedOutlineTurns(listOf(shown), outline)
    assertEquals(1, added.size)
    assertEquals("turn-4", added[0].id)
  }

  @Test
  fun theDesktopOutlineDropsACachedThoughtTheDesktopDoesNotHave() {
    val thought = WireBlock("thinking", "think", "Thinking…", "", "", "still going", true, true, 0, emptyList())
    val stale = WireTurn(2, "stale", "build", "", "Old thought", "", live = true, blocks = listOf(thought))
    val kept = WireTurn(1, "turn-1", "build", "", "Kept", "", blocks = listOf(
      WireBlock("thinking", "t", "Thinking…", "", "", "done", true, true, 0, emptyList()),
      WireBlock("answer", "a", "", "", "", "the answer", false, true, 0, emptyList())
    ))
    val outline = listOf(WireTurn(1, "turn-1", "build", "", "Kept", ""))
    val shown = turnsFromDesktopOutline(listOf(kept), stale, outline)
    assertEquals(1, shown.size)
    assertEquals("turn-1", shown[0].id)
    assertFalse(shown[0].blocks.first().running)
    assertEquals("the answer", displayBlocks(shown[0]).last().body)
  }
}
