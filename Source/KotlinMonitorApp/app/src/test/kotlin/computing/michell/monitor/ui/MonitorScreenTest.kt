package computing.michell.monitor.ui

/* Screen state from a fake engine: Room rows, one pulse, and a link state.
   (c) 2026 Michell Computing. */

import computing.michell.monitor.data.ConversationRow
import computing.michell.monitor.data.ImageRow
import computing.michell.monitor.data.ItemRow
import computing.michell.monitor.data.MonitorDao
import computing.michell.monitor.data.PlanCacheRow
import computing.michell.monitor.data.TurnRow
import computing.michell.monitor.data.host
import computing.michell.monitor.data.openTestDatabase
import computing.michell.monitor.net.LinkState
import computing.michell.monitor.net.LiveTail
import computing.michell.monitor.net.LiveTailSnapshot
import computing.michell.monitor.net.LiveTurnOutcome
import computing.michell.monitor.net.parseMonitorTime
import computing.michell.monitor.ui.model.LinkPhase
import computing.michell.monitor.ui.model.MonitorLink
import computing.michell.monitor.ui.model.MonitorUi
import computing.michell.monitor.ui.model.WireTurn
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MonitorScreenTest {
  @Test
  fun openingAssistantRestoresTheSameConversation() {
    val engine = FakeEngine()
    try {
      val hidden = closedPulse().replace("\"available\":true", "\"available\":false")
      val waiting = engine.projectJson(hidden, LiveTailSnapshot.Empty)
      assertTrue(waiting.assistantUnavailable)
      assertFalse(waiting.disconnected)
      val opened = engine.projectJson(closedPulse(), LiveTailSnapshot.Empty, waiting)
      assertFalse(opened.assistantUnavailable)
      assertTrue(opened.view.available)
    } finally {
      engine.close()
    }
  }

  @Test
  fun aLiveTurnGrowsItsThinkingText() {
    val engine = FakeEngine()
    try {
      engine.turn("t-live", LiveTurnOutcome, "Explain the index")
      engine.item("think", "thinking", "running", "Thinking…", "", "Hello")
      engine.pulse(busy = true, activity = "Thinking…", liveId = "t-live", itemKind = "thinking")
      val first = engine.project()
      assertEquals("Hello", thought(first))
      engine.item("think", "thinking", "running", "Thinking…", "", "Hello world")
      val second = engine.project()
      val grown = thought(second)
      assertTrue(grown.startsWith("Hello"))
      assertTrue(grown.length > thought(first).length)
      assertEquals("Hello world", grown)
    } finally {
      engine.close()
    }
  }

  @Test
  fun aToolCardRunsAndThenFinishes() {
    val engine = FakeEngine()
    try {
      engine.turn("t-tool", LiveTurnOutcome, "Read the file")
      engine.item("tool-1", "tool", "running", "Read file", "read_file", "")
      engine.pulse(busy = true, activity = "Running build", liveId = "t-tool", itemKind = "tool")
      val running = tool(engine.project())
      assertTrue(running.running)
      assertTrue(toolCardCaption(running).endsWith("…"))
      engine.item("tool-1", "tool", "done", "Read file", "read_file", "contents")
      val finished = tool(engine.project())
      assertFalse(finished.running)
      assertTrue(finished.ok)
      assertEquals("contents", finished.body)
      assertFalse(toolCardCaption(finished).endsWith("…"))
    } finally {
      engine.close()
    }
  }

  @Test
  fun anImageTileIsOnTheTurnTheScreenDraws() {
    val engine = FakeEngine()
    try {
      engine.turn("t-pic", "ok", "Show the map")
      engine.item("pic-item", "image", "done", "shot.png", "", "")
      engine.image("pic-1", "pic-item", "shot.png", "/cache/pic-1.png")
      engine.pulse(busy = false, activity = "Ready", liveId = null, itemKind = "")
      val ui = engine.project()
      val rows = conversationRows(ui.turns, ui.live, ui.view.sending, true, true)
      val image = rows.firstNotNullOf { row -> row.block?.images?.firstOrNull() }
      assertEquals("pic-1", image.id)
      assertEquals("shot.png", image.name)
      assertFalse(image.missing)
      assertEquals(LoadingImageLabel, imageTileLabel(false, ui.imageReasons[image.id], image.missing, true))
    } finally {
      engine.close()
    }
  }

  @Test
  fun theActivityTimerTicksWithoutANewPulse() {
    val engine = FakeEngine()
    try {
      val seen = parseMonitorTime(ServerTime)
      engine.pulse(busy = true, activity = "Thinking…", liveId = null, itemKind = "thinking", seenAt = seen)
      val ui = engine.project()
      val phase = linkPhaseOf(ui.linkKind)
      assertEquals("Thinking… 3:26", screenActivity(ui, phase, seen, false))
      assertEquals("Thinking… 3:31", screenActivity(ui, phase, seen + 5_000L, false))
      val skewed = engine.project(seenAt = seen + 60_000L)
      assertEquals("Thinking… 3:26", screenActivity(skewed, phase, seen + 60_000L, false))
      assertTrue(ui.statusBusy)
      assertTrue(engine.project(nowMs = seen + 60_000L).statusBusy)
    } finally {
      engine.close()
    }
  }

  @Test
  fun planActivityOmitsTheTotalAndKeepsTheActivityTimer() {
    val engine = FakeEngine()
    try {
      val seen = parseMonitorTime(ServerTime)
      engine.pulse(busy = true, activity = "Thinking…", liveId = null, itemKind = "thinking", seenAt = seen)
      val ui = engine.project().copy(planRunning = true)
      val phase = linkPhaseOf(ui.linkKind)
      val fromPhase = ui.copy(view = ui.view.copy(phase = "Thinking… (1:23:45)"))
      val fromStatus = ui.copy(view = ui.view.copy(phase = "", statusText = "Thinking… (1:23:45)"))
      assertEquals("Thinking… 3:26", screenActivity(fromPhase, phase, seen, false))
      assertEquals("Thinking… 3:26", screenActivity(fromStatus, phase, seen, false))
    } finally {
      engine.close()
    }
  }

  @Test
  fun planTabClockUsesTheHostTotalAndClearsWhenThePlanEnds() {
    val engine = FakeEngine()
    try {
      val seen = parseMonitorTime(ServerTime)
      engine.pulse(busy = true, activity = "Thinking…", liveId = null, itemKind = "thinking",
        seenAt = seen, planRunning = true, statusText = "Thinking… 3:26 (59:58)")
      val running = engine.project()
      val phase = linkPhaseOf(running.linkKind)
      assertEquals("Running... 59:58", planTabActivity(running, seen))
      assertEquals("Running... 1:00:03", planTabActivity(running, seen + 5_000L))
      assertEquals("Thinking… 3:31", screenActivity(running, phase, seen + 5_000L, false))

      engine.pulse(busy = false, activity = "Ready (1:00:04)", liveId = null, itemKind = "",
        seenAt = seen + 6_000L, planRunning = true)
      assertEquals("Running... 1:00:04", planTabActivity(engine.project(), seen + 6_000L))

      engine.pulse(busy = false, activity = "Ready", liveId = null, itemKind = "", seenAt = seen + 7_000L)
      val finished = engine.project()
      assertEquals("", planTabActivity(finished, seen + 7_000L))
      assertEquals("Ready", screenActivity(finished, phase, seen + 7_000L, false))
    } finally {
      engine.close()
    }
  }

  @Test
  fun theCreditBarKeepsTheBuildCaption() {
    assertEquals("Credits used: 25%", usageBarText("Credits used: 25%"))
    assertEquals("…25%", usageChipFallback("Credits used: 25%"))
    assertEquals("5h 88% left", usageBarText("5h 88% left"))
    assertEquals("5h 88% left", usageChipFallback("5h 88% left"))
    assertEquals("", usageBarText("  "))
  }

  @Test
  fun theHostClockIsNotPaintedBesideThePhoneClock() {
    val engine = FakeEngine()
    try {
      val seen = parseMonitorTime(ServerTime)
      engine.pulse(busy = true, activity = "Thinking…", liveId = null, itemKind = "thinking", seenAt = seen)
      val ui = engine.project()
      val phase = linkPhaseOf(ui.linkKind)
      val doubled = ui.copy(view = ui.view.copy(phase = "Thinking… 1:05 (12:01)"))
      assertEquals("Thinking… 3:26", screenActivity(doubled, phase, seen, false))
    } finally {
      engine.close()
    }
  }

  @Test
  fun aGapTailPaintsTheRoomBodyWithoutWaitingForANewTurnCount() {
    val engine = FakeEngine()
    try {
      engine.turn("t-live", LiveTurnOutcome, "Explain")
      val json = tailPulse("", 11, 0, true, "")
      val tail = LiveTail().apply(json)
      val first = engine.projectJson(json, tail)
      assertEquals("", first.live?.blocks?.single()?.body.orEmpty())
      engine.item("think", "thinking", "running", "Thinking…", "", "Hello world")
      val second = engine.projectJson(json, tail, first)
      assertEquals("Hello world", second.live?.blocks?.single()?.body.orEmpty())
    } finally {
      engine.close()
    }
  }

  @Test
  fun aChangedConversationEtagLoadsTurnsThatArrivedAfterTheFirstPulse() {
    val engine = FakeEngine()
    try {
      engine.turn("t-old", "", "Earlier")
      val firstJson = tailPulse("Hi", 2, 0, false, "").replace("\"etag\":\"etag\"", "\"etag\":\"e1\"")
      val first = projectMonitor(
        engine.dao(), firstJson, LinkState.Connected(1L), 1L, true,
        MonitorUi(showThinking = true, showTools = true), assistantEndpoint = Endpoint,
        tail = LiveTail().apply(firstJson)
      )
      assertTrue(first.turns.any { it.prompt == "Earlier" })
      engine.turn("t-new", "", "Later")
      engine.dao().replaceItem(ItemRow("answer-new", "t-new", 0, "answer", "done", "Reply", "", "Fresh answer", 1L, "epoch", 13L))
      val secondJson = firstJson.replace("\"etag\":\"e1\"", "\"etag\":\"e2\"")
      val second = projectMonitor(
        engine.dao(), secondJson, LinkState.Connected(1L), 1L, true, first,
        assistantEndpoint = Endpoint, tail = LiveTail().apply(secondJson)
      )
      assertTrue(second.turns.any { it.prompt == "Later" })
      assertTrue(second.turns.any { turn -> turn.blocks.any { it.body == "Fresh answer" } })
    } finally {
      engine.close()
    }
  }

  @Test
  fun aStaleProjectionStillPaintsARicherTranscript() {
    val older = MonitorUi(turns = listOf(WireTurn(1, "t-old", "build", "", "Earlier", "", prompt = "Earlier")))
    val richer = older.copy(turns = older.turns + WireTurn(2, "t-new", "build", "", "Later", "", prompt = "Later"))
    assertTrue(shouldApplyProjection(false, richer, older))
    assertFalse(shouldApplyProjection(false, older, richer))
    assertTrue(shouldApplyProjection(true, older, richer))
  }

  @Test
  fun eachChipStateComesFromTheLinkAndBusy() {
    val engine = FakeEngine()
    try {
      engine.pulse(busy = false, activity = "Ready", liveId = null, itemKind = "")
      assertEquals(ChipLive, chip(engine, LinkState.Connected(1L)))
      engine.pulse(busy = true, activity = "Thinking…", liveId = null, itemKind = "thinking")
      assertEquals(ChipBusy, chip(engine, LinkState.Connected(1L)))
      assertEquals(ChipBusy, chip(engine, LinkState.Connected(1L), nowMs = 60_000L))
      engine.pulse(busy = false, activity = "Ready", liveId = null, itemKind = "")
      assertEquals(ChipLive, chip(engine, LinkState.Connected(2L)))
      engine.pulse(busy = true, activity = "Thinking…", liveId = null, itemKind = "thinking")
      assertEquals(ChipReconnecting, chip(engine, LinkState.Retrying(3L)))
      assertEquals(ChipOffline, chip(engine, LinkState.Stopped))
      assertEquals(ChipDisconnected, chip(engine, LinkState.Unpaired))
      assertEquals(ChipUnpaired, chip(engine, LinkState.Unpaired, paired = false))
      assertEquals(ChipPinChanged, chip(engine, LinkState.PinMismatch))
      assertEquals(ChipUnpaired, chip(engine, LinkState.Stopped, paired = false))
    } finally {
      engine.close()
    }
  }

  @Test
  fun theOpenTailPaintsBeforeRoom() {
    val engine = FakeEngine()
    try {
      engine.turn("t-live", LiveTurnOutcome, "Explain")
      engine.item("think", "thinking", "running", "Thinking…", "", "")
      val tail = LiveTail()
      val firstJson = tailPulse("Hello", 5, 0, false, "3.2")
      val first = engine.projectJson(firstJson, tail.apply(firstJson))
      assertEquals("Hello", thought(first))
      assertEquals("3.2", first.planItem)
      val secondJson = tailPulse(" world", 11, 5, false, "3.3")
      val second = engine.projectJson(secondJson, tail.apply(secondJson), first)
      assertEquals("Hello world", thought(second))
      assertEquals("3.3", second.planItem)
      assertEquals(first.turns, second.turns)
      assertFalse(second.openBehind)
      val gapJson = tailPulse("", 40, 0, true, "3.3")
      val waiting = engine.projectJson(gapJson, tail.apply(gapJson), second)
      assertEquals("Hello world", thought(waiting))
      assertTrue(waiting.openBehind || waiting.gapFetchOpen)
      assertEquals(ChipCatchingUp, monitorChip(waiting.linkKind, waiting.statusBusy, waiting.openBehind || waiting.gapFetchOpen).label)
    } finally {
      engine.close()
    }
  }

  @Test
  fun aClosedTurnKeepsTheTailUntilRoomIsAtLeastAsLong() {
    val engine = FakeEngine()
    try {
      engine.turn("t-live", "ok", "Explain")
      engine.item("think", "thinking", "done", "Thinking…", "", "Hi")
      val tail = LiveTail()
      tail.apply(tailPulse("Hello", 5, 0, false, "3.2"))
      val frozen = tail.apply(closedPulse())
      val kept = projectMonitor(
        engine.dao(), closedPulse(), LinkState.Connected(1L), 1L, true,
        MonitorUi(showThinking = true), tail = frozen
      )
      assertTrue(shownBodies(kept).contains("Hello"))
      val dao = engine.dao()
      dao.replaceTurn(checkNotNull(dao.turn("t-live")).copy(etag = "final"))
      engine.item("think", "thinking", "done", "Thinking…", "", "Hello there")
      val refreshed = projectMonitor(
        dao, closedPulse(), LinkState.Connected(1L), 2L, true, kept, tail = frozen
      )
      assertTrue(shownBodies(refreshed).contains("Hello there"))
      val repeated = projectMonitor(
        dao, closedPulse(), LinkState.Connected(1L), 3L, true, refreshed, tail = frozen
      )
      assertTrue(shownBodies(repeated).contains("Hello there"))
      val swapped = projectMonitor(
        engine.dao(), closedPulse(), LinkState.Connected(1L), 1L, true,
        MonitorUi(showThinking = true), tail = frozen
      )
      assertTrue(shownBodies(swapped).contains("Hello there"))
      assertFalse(shownBodies(swapped).contains("Hello") && !shownBodies(swapped).contains("Hello there"))
    } finally {
      engine.close()
    }
  }

  @Test
  fun stopPendingFollowsTheTapUntilThePulseOrAFailedPost() {
    assertFalse(nextStopPending(false, false, true, false))
    assertTrue(nextStopPending(true, false, true, false))
    assertTrue(nextStopPending(true, true, true, false))
    assertFalse(nextStopPending(true, false, false, false))
    assertFalse(nextStopPending(true, true, true, true))
    assertTrue(nextStopPending(false, true, true, false))
  }

  @Test
  fun liveItemsDrawCardsAndControlsBeforeCatalogueFetches() {
    val database = openTestDatabase()
    try {
      val tail = LiveTail()
      val json = controlPulse(item = "6.1", mode = "build", canStop = true, canSteer = true, summary = "Read the plan")
      val ui = projectMonitor(
        database.monitor(), json, LinkState.Connected(1L), 1L, true,
        MonitorUi(showThinking = true, showTools = true), tail = tail.apply(json)
      )
      val rows = conversationRows(ui.turns, ui.live, ui.view.sending, true, true)
      assertEquals(listOf("steer", "tool"), rows.map { it.block?.kind })
      assertEquals("Steer", rows[0].block?.title)
      assertEquals("running", if (rows[0].block?.running == true) "running" else "done")
      assertEquals("", rows[0].block?.body)
      assertEquals("read_file", rows[1].block?.toolName)
      assertEquals("", rows[1].block?.body)
      assertEquals("build", ui.view.mode)
      assertTrue(ui.view.canStop)
      assertTrue(ui.view.canSteer)
      assertEquals("6.1", ui.planItem)
      assertEquals("", ui.planBody)
      assertTrue(ui.approvalOpen)
      assertEquals("Read the plan", ui.approval?.summary)
      assertTrue(ui.approval?.decisionsAccepted == true)
      val detail = """{"id":"tool-1","tool_name":"read_file","summary":"Read Documents/Plan.md before editing","mode_caption":"Ask","decisions_accepted":true}"""
      val refreshed = projectMonitor(
        database.monitor(), json, LinkState.Connected(1L), 1L, true, ui, approvalDetail = detail, tail = tail.apply(json)
      )
      assertTrue(refreshed.approvalOpen)
      assertEquals("Read Documents/Plan.md before editing", refreshed.approval?.summary)
      assertEquals("Ask", refreshed.approval?.modeCaption)
      val cleared = projectMonitor(
        database.monitor(), controlPulse(item = "", mode = "inspect", canStop = false, canSteer = false, summary = ""),
        LinkState.Connected(2L), 2L, true, refreshed, tail = LiveTailSnapshot.Empty
      )
      assertEquals("inspect", cleared.view.mode)
      assertFalse(cleared.view.canStop)
      assertFalse(cleared.view.canSteer)
      assertEquals("", cleared.planItem)
    } finally {
      database.close()
    }
  }
}

private const val ServerTime = "2026-11-24T10:15:02.120Z"
private const val ActivitySince = "2026-11-24T10:11:36.004Z"
private const val Endpoint = "10.0.0.8:56122"

private fun closedPulse(): String {
  return """{"epoch":"epoch","rev":10,"status":{"available":true,"busy":false,"sending":false,"plan_running":false,"mode":"build","phase":"tool","status_text":"Ready","activity":"Ready","can_send":true},"conversation":{"id":"c1","title":"Chat","etag":"etag","turn_count":1},"live":null,"closed_turn":"t-live","plan":{"path":"Documents/Plan.md","etag":"p","running":false,"item":"3.2"},"lists":{"conversations":"c","plans":"p","tasks":"t"},"approval":null}"""
}

private fun shownBodies(ui: MonitorUi): List<String> {
  return conversationRows(ui.turns, ui.live, false, true, true).mapNotNull { it.block?.body }.filter { it.isNotEmpty() }
}

private fun tailPulse(text: String, bytes: Int, start: Int, gap: Boolean, item: String): String {
  return """{"epoch":"epoch","rev":9,"status":{"available":true,"busy":false,"sending":false,"plan_running":false,"mode":"build","phase":"tool","status_text":"Ready","activity":"Thinking…","can_send":true,"can_steer":false,"can_stop":false},"conversation":{"id":"c1","title":"Chat","etag":"etag","turn_count":1},"live":{"turn_id":"t-live","turn_index":1,"rev":2,"item":{"id":"think","kind":"thinking","state":"running","rev":2,"bytes":$bytes},"items":[{"id":"think","kind":"thinking","state":"running","title":"Thinking…","revision":2,"bytes":$bytes,"start":$start,"text":"$text","gap":$gap,"more":false}]},"plan":{"path":"Documents/Plan.md","etag":"p","running":false,"item":"$item"},"lists":{"conversations":"c","plans":"p","tasks":"t"},"approval":null}"""
}

private fun controlPulse(item: String, mode: String, canStop: Boolean, canSteer: Boolean, summary: String): String {
  val approval = if (summary.isEmpty()) "null" else
    """{"id":"tool-1","tool_name":"read_file","summary":"$summary","mode":"Ask","decisions":true}"""
  val items = """[{"id":"steer-1","kind":"steer","state":"running","title":"Steer","tool_name":"","revision":1,"bytes":0},{"id":"tool-1","kind":"tool","state":"running","title":"read_file","tool_name":"read_file","revision":1,"bytes":0},{"id":"think-1","kind":"thinking","state":"running","title":"Thinking…","tool_name":"","revision":1,"bytes":0}]"""
  return """{"epoch":"epoch","rev":4,"status":{"available":true,"busy":true,"sending":true,"mode":"$mode","can_send":false,"can_steer":$canSteer,"can_stop":$canStop,"remote_approval":false},"conversation":{"id":"c1","title":"Chat","etag":"etag","turn_count":1},"live":{"turn_id":"t-live","turn_index":1,"rev":3,"item":{"id":"think-1","kind":"thinking","state":"running","rev":1,"bytes":0},"items":$items},"plan":{"path":"Documents/Plan.md","etag":"p","running":true,"item":"$item"},"lists":{"conversations":"c","plans":"p","tasks":"t"},"approval":$approval}"""
}

private fun thought(ui: MonitorUi): String {
  val rows = conversationRows(ui.turns, ui.live, ui.view.sending, true, true)
  val block = rows.first { it.block?.kind == "thinking" }.block!!
  return thinkingDisplayBody(block.body)
}

private fun tool(ui: MonitorUi) = conversationRows(ui.turns, ui.live, true, true, true).first { it.block?.kind == "tool" }.block!!

private fun chip(engine: FakeEngine, link: LinkState, nowMs: Long = 0L, paired: Boolean = true): String {
  engine.link = link
  engine.paired = paired
  val ui = engine.project(nowMs = nowMs)
  return monitorChip(ui.linkKind, ui.statusBusy, ui.openBehind || ui.gapFetchOpen).label
}

private class FakeEngine {
  private val database = openTestDatabase()
  private val dao: MonitorDao = database.monitor()
  var link: LinkState = LinkState.Connected(1L)
  var paired = true
  private var pulse = ""
  private var seenAt = 1L

  init {
    dao.replaceHost(host(Endpoint))
    dao.replaceConversation(ConversationRow("c1", Endpoint, "Chat", "etag", 1, true, 1L))
  }

  fun turn(id: String, outcome: String, prompt: String) {
    dao.replaceTurn(TurnRow(id, "c1", 1, "t-$id", prompt, "build", 0L, outcome, 0, "", "", Endpoint))
  }

  fun item(id: String, kind: String, state: String, title: String, toolName: String, body: String) {
    dao.replaceItem(ItemRow(id, "t-live".takeIf { kind == "thinking" } ?: turnIdFor(kind), 0, kind, state, title, toolName, body, 1L, "epoch", body.length.toLong()))
  }

  fun image(id: String, itemId: String, name: String, path: String) {
    dao.replaceImage(ImageRow(id, "t-pic", itemId, name, 12L, path, 1L))
  }

  fun pulse(
    busy: Boolean,
    activity: String,
    liveId: String?,
    itemKind: String,
    seenAt: Long = 1L,
    planRunning: Boolean = false,
    statusText: String = "Ready"
  ) {
    this.seenAt = seenAt
    val live = if (liveId == null) "null" else """{"turn_id":"$liveId","turn_index":1,"rev":2,"item":{"id":"item","kind":"$itemKind","state":"running","rev":2,"bytes":4}}"""
    pulse = """{"epoch":"epoch","rev":9,"server_time":"$ServerTime","status":{"available":true,"busy":$busy,"sending":$busy,"plan_running":$planRunning,"mode":"build","phase":"tool","status_text":"$statusText","activity":"$activity","activity_since":"$ActivitySince","turn_started_at":"$ActivitySince","can_send":${!busy},"can_steer":$busy,"can_stop":$busy,"can_change_mode":false,"stop_pending":false,"remote_approval":false,"error_text":"","usage_caption":"","usage_hint":""},"conversation":{"id":"c1","title":"Chat","etag":"etag","turn_count":1},"live":$live,"plan":{"path":"Documents/Plan.md","etag":"p","running":false,"item":""},"lists":{"conversations":"","plans":"","tasks":""},"approval":null}"""
    dao.replacePlan(PlanCacheRow(Endpoint, "Documents/Plan.md", "Plan", "p", "[]", ""))
  }

  fun project(seenAt: Long = this.seenAt, nowMs: Long = seenAt): MonitorUi {
    return projectMonitor(dao, pulse, link, seenAt, paired, MonitorUi(showThinking = true, showTools = true), nowMs)
  }

  fun projectJson(json: String, tail: LiveTailSnapshot, previous: MonitorUi = MonitorUi(showThinking = true, showTools = true)): MonitorUi {
    return projectMonitor(dao, json, link, 1L, paired, previous, tail = tail)
  }

  fun close() {
    database.close()
  }

  fun dao(): MonitorDao = dao

  private fun turnIdFor(kind: String): String {
    return if (kind == "image") "t-pic" else "t-tool"
  }
}
