package computing.michell.monitor.ui

/* Screen state from Room, the latest pulse and the link.
   (c) 2026 Michell Computing.

   The kept screens read MonitorUi. Thinking, tool cards and image tiles are
   the blocks those screens already draw. The activity clock is corrected once
   from server_time and then ticks on the phone. Busy is status.busy from the
   pulse that was applied. A later clock reading does not clear it. */

import computing.michell.monitor.data.ImageRow
import computing.michell.monitor.data.ItemRow
import computing.michell.monitor.data.MonitorDao
import computing.michell.monitor.data.OutboxFailed
import computing.michell.monitor.data.OutboxPending
import computing.michell.monitor.data.OutboxRow
import computing.michell.monitor.data.OutboxSending
import computing.michell.monitor.data.OutboxSent
import computing.michell.monitor.data.PlanCacheRow
import computing.michell.monitor.data.TurnRow
import computing.michell.monitor.net.JsonValue
import computing.michell.monitor.net.LinkState
import computing.michell.monitor.net.LiveTurnOutcome
import computing.michell.monitor.net.TaskCachePath
import computing.michell.monitor.net.array
import computing.michell.monitor.net.bool
import computing.michell.monitor.net.field
import computing.michell.monitor.net.int
import computing.michell.monitor.net.parseJson
import computing.michell.monitor.net.parseMonitorTime
import computing.michell.monitor.net.LiveTailBlock
import computing.michell.monitor.net.PulseView
import computing.michell.monitor.net.LiveTailSnapshot
import computing.michell.monitor.net.utf8Size
import computing.michell.monitor.net.parsePulse
import computing.michell.monitor.net.promptConversation
import computing.michell.monitor.net.text
import computing.michell.monitor.ui.model.ApprovalNotice
import computing.michell.monitor.ui.model.ConversationChoice
import computing.michell.monitor.ui.model.LinkPhase
import computing.michell.monitor.ui.model.MonitorLink
import computing.michell.monitor.ui.model.ConversationRecord
import computing.michell.monitor.ui.model.MonitorUi
import computing.michell.monitor.ui.model.OfflineBanner
import computing.michell.monitor.ui.model.PendingPromptMark
import computing.michell.monitor.ui.model.PromptDelivery
import computing.michell.monitor.ui.model.StoredPlan
import computing.michell.monitor.ui.model.PhaseWaiting
import computing.michell.monitor.ui.model.PlanChoice
import computing.michell.monitor.ui.model.PlanRow
import computing.michell.monitor.ui.model.ReconnectingBanner
import computing.michell.monitor.ui.model.WireBlock
import computing.michell.monitor.ui.model.WireImage
import computing.michell.monitor.ui.model.WireTurn
import computing.michell.monitor.ui.model.WireView
import computing.michell.monitor.ui.model.emptyView
import computing.michell.monitor.ui.model.formatActivityClock
import computing.michell.monitor.ui.model.ideLinkLive
import computing.michell.monitor.ui.model.idleActivity
import computing.michell.monitor.ui.model.formatPlanRunElapsed
import computing.michell.monitor.ui.model.planRunElapsedMs
import computing.michell.monitor.ui.model.activityWord

/** True while the pulse says the host is in a run. The screen ticks this locally. */
fun screenClockRunning(ui: MonitorUi): Boolean {
  return ui.statusBusy || ui.view.sending || ui.view.planRunning || ui.planRunning
}

/**
 * Activity caption from the pulse. [nowMs] is the phone clock. It is not a new
 * pulse, and it does not change [MonitorUi.statusBusy].
 */
fun screenActivity(ui: MonitorUi, phase: LinkPhase, nowMs: Long, pending: Boolean): String {
  val linkLive = ideLinkLive(ui.disconnected, phase)
  if (!linkLive) return ""
  if (!screenClockRunning(ui)) {
    if (pending) return PhaseWaiting
    return idleActivity(ui.view.statusText)
  }
  val activity = activityWord(ui.view.phase).ifEmpty { activityWord(ui.view.statusText) }
  if (activity.isEmpty()) return ""
  return activity + activityClock(ui.activityStartedMs, nowMs)
}

internal fun planTabActivity(ui: MonitorUi, nowMs: Long): String {
  if (!ui.planRunning && !ui.view.planRunning) return ""
  if (ui.planRunElapsedMs < 0L) return "Running..."
  val elapsed = ui.planRunElapsedMs + (nowMs - ui.planRunSampleMs).coerceAtLeast(0L)
  return "Running... ${formatPlanRunElapsed(elapsed)}"
}

fun monitorLinkOf(state: LinkState, paired: Boolean, savedPairing: Boolean = false): MonitorLink {
  return when (state) {
    is LinkState.Connected -> MonitorLink.Connected
    is LinkState.Retrying -> MonitorLink.Retrying
    LinkState.Unpaired -> if (paired || savedPairing) MonitorLink.Disconnected else MonitorLink.Unpaired
    LinkState.PinMismatch -> MonitorLink.PinChanged
    LinkState.Stopped -> when {
      paired -> MonitorLink.Stopped
      savedPairing -> MonitorLink.Disconnected
      else -> MonitorLink.Unpaired
    }
  }
}

fun linkPhaseOf(kind: MonitorLink): LinkPhase {
  return if (kind == MonitorLink.Connected) LinkPhase.Live else LinkPhase.Disconnected
}

fun linkBannerOf(kind: MonitorLink): String {
  return when (kind) {
    MonitorLink.Retrying -> ReconnectingBanner
    MonitorLink.Stopped -> OfflineBanner
    else -> ""
  }
}

fun linkFailureOf(kind: MonitorLink): String {
  return when (kind) {
    MonitorLink.PinChanged -> "Pin changed"
    MonitorLink.Unpaired -> "Unpaired"
    else -> ""
  }
}

/** Pulse fields paint at once. Rows belong only to that path, and a close shows nothing. */
data class PlanTabDisplay(
  val path: String,
  val title: String,
  val running: Boolean,
  val item: String,
  val rows: List<computing.michell.monitor.ui.model.PlanRow>,
  val selected: Int,
  val body: String
)

fun planTabDisplay(
  path: String,
  title: String,
  running: Boolean,
  item: String,
  rows: List<computing.michell.monitor.ui.model.PlanRow>,
  previousSelected: Int,
  body: String
): PlanTabDisplay {
  if (path.isEmpty()) return PlanTabDisplay("", "", false, "", emptyList(), -1, "")
  val matched = rows.indexOfFirst { row -> row.title == item || row.index.toString() == item }
  val selected = if (matched >= 0) matched else previousSelected
  return PlanTabDisplay(path, title, running, item, rows, selected, body)
}

/**
 * Build the screen from the cache and one pulse. [seenAtMs] is the phone time
 * when that pulse arrived. [nowMs] is not read: a later clock does not clear busy.
 */
fun projectMonitor(
  dao: MonitorDao,
  pulseJson: String,
  link: LinkState,
  seenAtMs: Long,
  paired: Boolean,
  previous: MonitorUi = MonitorUi(),
  nowMs: Long = seenAtMs,
  reviewedId: String = "",
  approvalDetail: String = "",
  assistantEndpoint: String = "",
  capabilities: Set<String> = emptySet(),
  savedPairing: Boolean = false,
  tail: LiveTailSnapshot? = null
): MonitorUi = projectMonitor(
  dao, if (pulseJson.isEmpty()) null else parsePulse(pulseJson), link, seenAtMs, paired, previous, nowMs, reviewedId,
  approvalDetail, assistantEndpoint, capabilities, savedPairing, tail
)

/** As above, for a pulse the pulse thread has already parsed. The JSON text is not read again. */
internal fun projectMonitor(
  dao: MonitorDao,
  pulseView: PulseView?,
  link: LinkState,
  seenAtMs: Long,
  paired: Boolean,
  previous: MonitorUi = MonitorUi(),
  @Suppress("UNUSED_PARAMETER") nowMs: Long = seenAtMs,
  reviewedId: String = "",
  approvalDetail: String = "",
  assistantEndpoint: String = "",
  capabilities: Set<String> = emptySet(),
  savedPairing: Boolean = false,
  tail: LiveTailSnapshot? = null
): MonitorUi {
  val kind = monitorLinkOf(link, paired, savedPairing)
  val root = pulseView?.root
  val status = pulseStatus(root)
  val pulse = pulseView
  val closedId = closedAnswerId(tail, pulse?.liveTurnId)
  val listKey = if (assistantEndpoint.isEmpty()) "" else dao.conversationListKey(assistantEndpoint)
  if (pulse != null && root != null && tail != null && !historyChanged(pulse, previous) &&
    // The list is stored after the pulse that named it, so the pulse alone does not show that the menu is current.
    listKey == previous.conversationListKey &&
    // The plan list can stay unchanged. Reuse rows only once Room has supplied the advertised revision.
    pulse.planPath == previous.planPath && pulse.planEtag == previous.planRevision &&
    !storedTurnsGrew(dao, assistantEndpoint, pulse.conversationId, previous) &&
    // The final body can arrive without changing the turn or item count.
    (closedId == null || previous.closedTurnVersion == (closedId to dao.turn(closedId)?.etag.orEmpty())) &&
    // The document is stored after its rows, so it can land when the revision already matches.
    dao.countChangedPlanText(assistantEndpoint, pulse.planPath, previous.planBody) == 0) {
    return projectOpenItem(previous, pulse, status, root, tail, kind, seenAtMs, pulse, approvalDetail, dao, assistantEndpoint)
  }
  val conversations = if (assistantEndpoint.isEmpty()) dao.conversations() else dao.conversationsForAssistant(assistantEndpoint)
  val conversationId = shownConversationId(conversations, pulse?.conversationId, kind, reviewedId)
  val currentId = pulse?.conversationId ?: conversations.firstOrNull { it.current }?.id.orEmpty()
  val conversation = conversations.firstOrNull { it.id == conversationId }
  val turns = when {
    conversationId.isEmpty() -> emptyList()
    assistantEndpoint.isNotEmpty() -> dao.turnsForAssistant(assistantEndpoint, conversationId)
    else -> dao.turns(conversationId)
  }
  val liveId = pulse?.liveTurnId?.takeIf { pulse.conversationId == conversationId }
  val host = conversation?.host ?: assistantEndpoint
  val images = if (conversationId.isEmpty() || host.isEmpty()) emptyList()
    else dao.imagesForConversation(host, conversationId)
  val fallbackPlans = if (host.isEmpty()) dao.plans().filter { it.path != TaskCachePath } else emptyList()
  val planChoices = if (host.isEmpty()) fallbackPlans.map { PlanChoice(it.path, it.title.ifEmpty { it.path }) }
    else dao.planChoicesForAssistant(host, TaskCachePath).map { PlanChoice(it.path, it.title.ifEmpty { it.path }) }
  val pulsePath = if (pulse != null) pulse.planPath else offlinePlanPath(
    previous.planPath,
    if (host.isEmpty()) fallbackPlans else dao.plansForAssistant(host).filter { it.path != TaskCachePath },
    if (host.isEmpty()) null else dao.host(host)?.planPath
  )
  val plan = when {
    pulsePath.isEmpty() -> null
    host.isEmpty() -> fallbackPlans.firstOrNull { it.path == pulsePath }
    else -> dao.plan(host, pulsePath)
  }
  val planItem = if (pulsePath.isEmpty()) "" else root?.field("plan")?.text("item").orEmpty()
  val shown = planTabDisplay(
    pulsePath,
    plan?.title.orEmpty(),
    if (pulsePath.isEmpty()) false else status.planRunning || root?.field("plan")?.bool("running") == true,
    planItem,
    planRowsOf(plan?.rowsJson.orEmpty()),
    if (pulsePath.isNotEmpty() && pulsePath == previous.planPath) previous.selectedPlan else -1,
    if (pulsePath.isEmpty()) "" else plan?.documentText.orEmpty()
  )
  val storedTurns = keepClosedAnswer(
    turns.filter { it.id != liveId }.map { row -> wireTurn(row, loadTurnItems(dao, row.id), images, false) },
    tail, pulse?.liveTurnId, turns.associate { it.id to it.etag }
  )
  val live = overlayTail(liveTurn(turns.firstOrNull { it.id == liveId }, liveId, pulse?.liveTurnIndex ?: 0, status.mode, dao, images), tail, pulse, status.mode, dao)
  val outbox = if (assistantEndpoint.isEmpty()) dao.outbox() else dao.outboxForAssistant(assistantEndpoint)
  val displayedTurns = (storedTurns + listOfNotNull(live)).associateBy { it.id }
  val turnsByCommand = turns.filter { it.clientCommandId.isNotEmpty() }.associateBy { it.clientCommandId }
  val latestTurnTime = turns.maxOfOrNull { it.createdAt } ?: 0L
  val currentOutbox = outbox.filter { row ->
    (row.type == "send" || row.type == "run_task") && (row.host == host || host.isEmpty()) &&
      (promptConversation(row).ifEmpty { currentId } == conversationId ||
        row.commandId in turnsByCommand || acceptedTurnId(row.argsJson) in displayedTurns)
  }
  val latestPromptId = currentOutbox.lastOrNull { it.type == "send" }?.commandId
  val liveCommand = liveCommandId(root)
  val marks = currentOutbox.mapNotNull { row ->
    val acceptedId = acceptedTurnId(row.argsJson)
    val mark = outboxPrompt(row, acceptedId.isNotEmpty() && acceptedId == liveId,
      row.type == "send" && row.commandId == latestPromptId && row.createdAt >= latestTurnTime)
      ?: return@mapNotNull null
    if (liveCommand.isNotEmpty() && mark.id == liveCommand) return@mapNotNull null
    mark.copy(showStatus = row == currentOutbox.lastOrNull() && row.createdAt >= latestTurnTime)
  }
  val waiting = marks.firstOrNull { it.delivery != PromptDelivery.Failed }
  val notice = mergedApproval(approvalNoticeOf(pulse, approvalDetail), previous.approval)
  val hostEpoch = pulse?.epoch ?: previous.hostEpoch
  val hostGeneration = if (hostEpoch.isNotEmpty() && hostEpoch != previous.hostEpoch) previous.hostGeneration + 1 else previous.hostGeneration
  // The host appends the cumulative time after the per-task activity.
  val planRunning = status.planRunning || shown.running
  val planElapsed = if (planRunning) {
    planRunElapsedMs(status.statusText).takeIf { it >= 0L } ?: planRunElapsedMs(status.activity)
  } else -1L
  val keepPlanSample = planRunning && hostEpoch == previous.hostEpoch && pulsePath == previous.planPath &&
    (previous.planRunning || previous.view.planRunning)
  val offline = paired && (kind == MonitorLink.Stopped || kind == MonitorLink.Retrying)
  val projected = previous.copy(
    view = wireView(status, plan, shown.path),
    turns = storedTurns,
    closedTurnVersion = closedId?.let { id -> id to turns.firstOrNull { it.id == id }?.etag.orEmpty() },
    live = live,
    history = emptyMap(),
    planPath = shown.path,
    planTitle = shown.title,
    planRunning = shown.running,
    planItem = shown.item,
    planRows = shown.rows,
    selectedPlan = shown.selected,
    planChoices = planChoices,
    conversationChoices = conversations.map { row ->
      ConversationChoice(row.id, conversationMenuTitle(row.title), row.id == currentId,
        conversationMenuDate(row.title, row.updatedAt))
    },
    conversationListKey = listKey,
    conversationCurrent = currentId,
    approval = notice,
    approvalOpen = notice != null,
    banner = if (kind == MonitorLink.Connected) status.errorText else "",
    disconnected = kind != MonitorLink.Connected,
    reachedLive = kind == MonitorLink.Connected,
    pendingPrompt = waiting?.text.orEmpty(),
    pendingKind = if (waiting == null) "" else "user",
    pendingCommandId = waiting?.id.orEmpty(),
    pendingPrompts = marks,
    pendingEpoch = if (marks.map { it.id } == previous.pendingPrompts.map { it.id }) previous.pendingEpoch else previous.pendingEpoch + 1,
    promptBaseline = emptySet(),
    activityStartedMs = activityStartMs(status.activitySince, status.serverTime, seenAtMs),
    planRunElapsedMs = if (planElapsed >= 0L) planElapsed else if (keepPlanSample) previous.planRunElapsedMs else -1L,
    planRunSampleMs = if (planElapsed >= 0L) seenAtMs else if (keepPlanSample) previous.planRunSampleMs else -1L,
    assistantUnavailable = root?.field("status")?.bool("available", true) == false,
    statusBusy = status.present && status.busy,
    sendWhileOffline = offline,
    reconnectable = kind == MonitorLink.Connected || kind == MonitorLink.Retrying,
    linkBanner = linkBannerOf(kind),
    planBody = shown.body,
    planRevision = if (shown.path.isEmpty()) "" else plan?.etag.orEmpty(),
    conversationId = conversationId,
    conversationTitle = conversation?.title ?: pulse?.conversationTitle.orEmpty(),
    hostEpoch = hostEpoch,
    hostCursor = pulse?.rev ?: previous.hostCursor,
    hostGeneration = hostGeneration,
    generation = previous.generation + 1,
    linkKind = kind,
    capabilities = if (capabilities.isEmpty()) previous.capabilities else capabilities,
    pulseTurnCount = pulse?.turnCount ?: previous.pulseTurnCount,
    conversationEtag = pulse?.conversationEtag ?: previous.conversationEtag,
    listEtagConversations = pulse?.listConversations ?: previous.listEtagConversations,
    listEtagPlans = pulse?.listPlans ?: previous.listEtagPlans,
    listEtagTasks = pulse?.listTasks ?: previous.listEtagTasks,
    openBehind = tailBehind(tail, pulse),
    gapFetchOpen = tail?.gapOpen == true && pulse?.liveTurnId != null,
    tailMatchesRunning = tail?.matchesRunning != false
  )
  val storedPlan = StoredPlan(projected.planPath, projected.planTitle, projected.planRows, projected.selectedPlan, projected.planBody)
  return withCachedPlan(projected, storedPlan)
}

private fun historyChanged(pulse: computing.michell.monitor.net.PulseView, previous: MonitorUi): Boolean {
  if (previous.pulseTurnCount < 0) return true
  return pulse.conversationId != previous.conversationId ||
    pulse.turnCount != previous.pulseTurnCount ||
    pulse.conversationEtag != previous.conversationEtag ||
    pulse.listConversations != previous.listEtagConversations ||
    pulse.listPlans != previous.listEtagPlans ||
    pulse.listTasks != previous.listEtagTasks
}

/** The first pulse can arrive before Room has the turns. A later write must still paint them. */
private fun storedTurnsGrew(
  dao: MonitorDao,
  endpoint: String,
  conversationId: String,
  previous: MonitorUi
): Boolean {
  if (endpoint.isEmpty() || conversationId.isEmpty()) return false
  if (previous.conversationId.isNotEmpty() && conversationId != previous.conversationId) return false
  val closed = previous.turns.filter { turn -> !turn.live }
  val stored = dao.countStoredTurns(endpoint, conversationId, LiveTurnOutcome)
  if (stored > closed.size) return true
  return dao.countStoredItems(endpoint, conversationId, LiveTurnOutcome) > closed.sumOf { turn -> turn.blocks.size }
}

private fun closedAnswerId(tail: LiveTailSnapshot?, liveTurnId: String?): String? = when {
  tail == null -> null
  tail.closedTurnId.isNotEmpty() && tail.closedTurnId != liveTurnId -> tail.closedTurnId
  tail.frozen && tail.turnId.isNotEmpty() && tail.turnId != liveTurnId -> tail.turnId
  else -> null
}

/** A slow history load must still paint when a newer pulse arrived. A stale empty snapshot must not. */
internal fun shouldApplyProjection(latestPulse: Boolean, projected: MonitorUi, current: MonitorUi): Boolean {
  if (latestPulse) return true
  if (projected.turns.size > current.turns.size) return true
  val projectedText = projected.turns.sumOf { turn -> turn.blocks.sumOf { block -> block.body.length } }
  val currentText = current.turns.sumOf { turn -> turn.blocks.sumOf { block -> block.body.length } }
  if (projectedText > currentText) return true
  val projectedLive = projected.live?.blocks?.sumOf { it.body.length } ?: 0
  val currentLive = current.live?.blocks?.sumOf { it.body.length } ?: 0
  return projectedLive > currentLive
}

private fun tailBehind(tail: LiveTailSnapshot?, pulse: computing.michell.monitor.net.PulseView?): Boolean {
  if (tail == null || pulse?.liveTurnId.isNullOrEmpty()) return false
  return tail.gapOpen || !tail.matchesRunning
}

/** The live turn's command id. Empty when the pulse has not named one. A projection only reads it. */
private fun liveCommandId(root: JsonValue?): String {
  return root?.field("live")?.text("client_command_id").orEmpty()
}

private fun outboxCommandIds(dao: MonitorDao, assistantEndpoint: String): Set<String> {
  val rows = if (assistantEndpoint.isEmpty()) dao.outbox() else dao.outboxForAssistant(assistantEndpoint)
  return rows.map { it.commandId }.toSet()
}

/** Status, the open turn, approval and the plan item name. Stored turns stay as they were. */
private fun projectOpenItem(
  previous: MonitorUi,
  pulse: computing.michell.monitor.net.PulseView,
  status: PulseStatus,
  root: JsonValue,
  tail: LiveTailSnapshot,
  kind: MonitorLink,
  seenAtMs: Long,
  pulseView: PulseView?,
  approvalDetail: String,
  dao: MonitorDao,
  assistantEndpoint: String
): MonitorUi {
  val plan = root.field("plan")
  val planItem = if (plan == null) previous.planItem else plan.text("item")
  val planRunning = status.planRunning || plan?.bool("running") == true
  val approval = mergedApproval(approvalNoticeOf(pulseView, approvalDetail), previous.approval)
  val live = if (pulse.liveTurnId.isNullOrEmpty()) null else overlayTail(previous.live, tail, pulse, status.mode, dao)
  val liveCommand = liveCommandId(root)
  val queued = outboxCommandIds(dao, assistantEndpoint)
  val marks = previous.pendingPrompts.filter { mark ->
    mark.id.isNotEmpty() && mark.id in queued && (liveCommand.isEmpty() || mark.id != liveCommand)
  }
  val waiting = marks.firstOrNull { it.delivery != PromptDelivery.Failed }
  val planElapsed = if (planRunning) {
    planRunElapsedMs(status.statusText).takeIf { it >= 0L } ?: planRunElapsedMs(status.activity)
  } else -1L
  val keepPlanSample = planRunning && pulse.epoch == previous.hostEpoch && pulse.planPath == previous.planPath &&
    (previous.planRunning || previous.view.planRunning)
  return previous.copy(
    view = wireView(status, null, pulse.planPath.ifEmpty { previous.planPath }).copy(planTitle = previous.view.planTitle),
    live = live,
    planRunning = planRunning,
    planItem = planItem,
    planPath = pulse.planPath.ifEmpty { previous.planPath },
    approval = approval,
    approvalOpen = approval != null,
    pendingPrompt = waiting?.text.orEmpty(),
    pendingKind = if (waiting == null) "" else "user",
    pendingCommandId = waiting?.id.orEmpty(),
    pendingPrompts = marks,
    pendingEpoch = if (marks.map { it.id } == previous.pendingPrompts.map { it.id }) previous.pendingEpoch else previous.pendingEpoch + 1,
    banner = if (kind == MonitorLink.Connected) status.errorText else previous.banner,
    disconnected = kind != MonitorLink.Connected,
    linkKind = kind,
    linkBanner = linkBannerOf(kind),
    sendWhileOffline = kind == MonitorLink.Stopped || kind == MonitorLink.Retrying,
    reconnectable = kind == MonitorLink.Connected || kind == MonitorLink.Retrying,
    assistantUnavailable = root?.field("status")?.bool("available", true) == false,
    statusBusy = status.present && status.busy,
    activityStartedMs = activityStartMs(status.activitySince, status.serverTime, seenAtMs),
    planRunElapsedMs = if (planElapsed >= 0L) planElapsed else if (keepPlanSample) previous.planRunElapsedMs else -1L,
    planRunSampleMs = if (planElapsed >= 0L) seenAtMs else if (keepPlanSample) previous.planRunSampleMs else -1L,
    hostCursor = pulse.rev,
    conversationId = pulse.conversationId.ifEmpty { previous.conversationId },
    conversationTitle = pulse.conversationTitle.ifEmpty { previous.conversationTitle },
    generation = previous.generation + 1,
    openBehind = tailBehind(tail, pulse),
    gapFetchOpen = tail.gapOpen,
    tailMatchesRunning = tail.matchesRunning,
    pulseTurnCount = pulse.turnCount,
    conversationEtag = pulse.conversationEtag,
    listEtagConversations = pulse.listConversations,
    listEtagPlans = pulse.listPlans,
    listEtagTasks = pulse.listTasks,
    reachedLive = kind == MonitorLink.Connected
  )
}

/** Keep the closed answer on screen until Room has an etag and at least as much text. */
private fun keepClosedAnswer(
  turns: List<WireTurn>,
  tail: LiveTailSnapshot?,
  liveTurnId: String?,
  etags: Map<String, String>
): List<WireTurn> {
  if (tail == null) return turns
  val closedId = closedAnswerId(tail, liveTurnId) ?: return turns
  val blocks = if (tail.closedTurnId == closedId && tail.closedBlocks.isNotEmpty()) tail.closedBlocks else tail.blocks
  if (blocks.isEmpty() || blocks.all { it.body.isEmpty() }) return turns
  val held = blocks.sumOf { it.heldBytes }
  val index = turns.indexOfFirst { it.id == closedId }
  val existing = if (index >= 0) turns[index] else null
  // Room is measured only once the stored line has an etag, and a body equal to the held one is not encoded.
  val roomBytes = if (etags[closedId].orEmpty().isEmpty()) 0 else blocks.sumOf { block ->
    roomBlockBytes(existing?.blocks?.firstOrNull { it.blockId == block.id }?.body.orEmpty(), block)
  }
  if (etags[closedId].orEmpty().isNotEmpty() && roomBytes >= held) return turns
  val note = existing?.errorText.orEmpty()
  val paintedBlocks = blocks.map { block ->
    val old = existing?.blocks?.firstOrNull { it.blockId == block.id }
    WireBlock(
      kind = block.kind.ifEmpty { old?.kind ?: "note" },
      blockId = block.id,
      title = block.title.ifEmpty { old?.title.orEmpty() },
      toolName = block.toolName.ifEmpty { old?.toolName.orEmpty() },
      toolId = old?.toolId.orEmpty(),
      body = block.body.ifEmpty { old?.body.orEmpty() },
      running = false,
      ok = !block.state.equals("failed", ignoreCase = true),
      durationMs = old?.durationMs ?: 0,
      images = old?.images ?: emptyList(),
      revision = block.revision.toInt()
    )
  } + if (note.isEmpty()) emptyList() else listOf(WireBlock("note", "", "", "", "", note, false, true, 0, emptyList()))
  val painted = WireTurn(
    turnIndex = existing?.turnIndex ?: tail.turnIndex,
    id = closedId,
    mode = existing?.mode.orEmpty(),
    createdAt = existing?.createdAt.orEmpty(),
    promptPreview = existing?.promptPreview.orEmpty(),
    errorText = note,
    prompt = existing?.prompt.orEmpty(),
    live = false,
    blocks = paintedBlocks
  )
  if (index >= 0) return turns.toMutableList().also { it[index] = painted }
  return turns + painted
}

/** UTF-8 size of a stored body. Equal to the held body, it is the held count, so it is not encoded. */
private fun roomBlockBytes(roomBody: String, block: LiveTailBlock): Int =
  if (roomBody == block.body) block.heldBytes else utf8Size(roomBody)

private fun tailNeedsRoom(block: LiveTailBlock): Boolean {
  if (block.gap) return true
  if (block.body.isEmpty()) return block.bytes > 0L
  return block.heldBytes.toLong() < block.bytes
}

/** A gap fetch lands in Room. The fast path must not keep painting the empty tail over it. */
private fun longerText(tailBody: String, roomBody: String, previousBody: String): String {
  val held = if (tailBody.isNotEmpty()) tailBody else previousBody
  // Character length is enough. Measuring UTF-8 would copy a body that may already be huge.
  return if (roomBody.length > held.length) roomBody else held
}

private fun overlayTail(
  room: WireTurn?,
  tail: LiveTailSnapshot?,
  pulse: computing.michell.monitor.net.PulseView?,
  mode: String,
  dao: MonitorDao? = null
): WireTurn? {
  if (tail == null || pulse?.liveTurnId.isNullOrEmpty() || tail.turnId != pulse.liveTurnId) return room
  val blocks = tail.blocks.map { block ->
    val old = room?.blocks?.firstOrNull { it.blockId == block.id }
    val stored = if (dao != null && tailNeedsRoom(block)) loadItemBody(dao, block.id) else ""
    val body = longerText(block.body, stored, old?.body.orEmpty())
    WireBlock(
      kind = block.kind.ifEmpty { old?.kind ?: "note" },
      blockId = block.id,
      title = block.title.ifEmpty { old?.title.orEmpty() },
      toolName = block.toolName.ifEmpty { old?.toolName.orEmpty() },
      toolId = old?.toolId.orEmpty(),
      body = body,
      running = block.state.equals("running", ignoreCase = true),
      ok = !block.state.equals("failed", ignoreCase = true) && !block.state.equals("error", ignoreCase = true),
      durationMs = old?.durationMs ?: 0,
      images = old?.images ?: emptyList(),
      revision = block.revision.toInt()
    )
  }
  return WireTurn(
    turnIndex = pulse.liveTurnIndex,
    id = pulse.liveTurnId.orEmpty(),
    mode = mode.ifEmpty { room?.mode.orEmpty() },
    createdAt = room?.createdAt.orEmpty(),
    promptPreview = room?.promptPreview.orEmpty(),
    errorText = room?.errorText.orEmpty(),
    prompt = room?.prompt.orEmpty(),
    live = true,
    blocks = if (blocks.isEmpty()) room?.blocks.orEmpty() else blocks
  )
}

/**
 * Opens a stored conversation without a socket. Room is the only source.
 * The chip says Offline. Send stays available only when a paired link can queue.
 */
fun openCachedConversation(dao: MonitorDao, row: ConversationRecord, previous: MonitorUi = MonitorUi()): MonitorUi {
  val seeded = projectMonitor(dao, "", LinkState.Stopped, row.updatedAt, false, previous, reviewedId = row.id, assistantEndpoint = row.host)
  val document = offlineDocument(seeded).copy(planBody = seeded.planBody)
  val browsed = applyOfflineCache(previous, document, false)
  return withCachedPlan(
    browsed.copy(
      conversationId = row.id,
      projectRoot = row.projectRoot,
      conversationTitle = row.title.ifEmpty { seeded.conversationTitle },
      hostEpoch = row.streamId.ifEmpty { seeded.hostEpoch },
      hostCursor = if (row.seq > 0L) row.seq else seeded.hostCursor,
      lastSyncMs = row.updatedAt,
      planBody = seeded.planBody,
      disconnected = true,
      reachedLive = false,
      reviewingOffline = false,
      sendWhileOffline = seeded.sendWhileOffline,
      banner = seeded.banner,
      pendingPrompt = seeded.pendingPrompt,
      pendingKind = seeded.pendingKind,
      pendingCommandId = seeded.pendingCommandId,
      pendingPrompts = seeded.pendingPrompts,
      pendingEpoch = seeded.pendingEpoch,
      promptBaseline = seeded.promptBaseline,
      linkKind = MonitorLink.Stopped,
      linkBanner = OfflineBanner,
      view = seeded.view
    ),
    StoredPlan(seeded.planPath, seeded.planTitle, seeded.planRows, seeded.selectedPlan, seeded.planBody)
  )
}

private fun activityClock(startedMs: Long, nowMs: Long): String {
  if (startedMs <= 0L || nowMs < startedMs) return ""
  return " ${formatActivityClock(nowMs - startedMs)}"
}

private data class PulseStatus(
  val present: Boolean = false,
  val available: Boolean = false,
  val busy: Boolean = false,
  val sending: Boolean = false,
  val planRunning: Boolean = false,
  val mode: String = "",
  val phase: String = "",
  val statusText: String = "",
  val activity: String = "",
  val activitySince: String = "",
  val canSend: Boolean = false,
  val canSteer: Boolean = false,
  val canStop: Boolean = false,
  val canChangeMode: Boolean = false,
  val remoteApproval: Boolean = false,
  val errorText: String = "",
  val usageCaption: String = "",
  val usageHint: String = "",
  val serverTime: String = ""
)

private fun pulseStatus(root: JsonValue?): PulseStatus {
  val status = root?.field("status") as? JsonValue.Obj ?: return PulseStatus()
  return PulseStatus(
    present = true,
    available = status.bool("available"),
    busy = status.bool("busy"),
    sending = status.bool("sending"),
    planRunning = status.bool("plan_running"),
    mode = status.text("mode"),
    phase = status.text("phase"),
    statusText = status.text("status_text"),
    activity = status.text("activity"),
    activitySince = status.text("activity_since"),
    canSend = status.bool("can_send"),
    canSteer = status.bool("can_steer"),
    canStop = status.bool("can_stop"),
    canChangeMode = status.bool("can_change_mode"),
    remoteApproval = status.bool("remote_approval"),
    errorText = status.text("error_text"),
    usageCaption = status.text("usage_caption"),
    usageHint = status.text("usage_hint"),
    serverTime = root.text("server_time")
  )
}

private fun activityStartMs(activitySince: String, serverTime: String, seenAtMs: Long): Long {
  val since = parseMonitorTime(activitySince)
  if (since <= 0L) return 0L
  val server = parseMonitorTime(serverTime)
  if (server <= 0L || seenAtMs <= 0L) return since
  return since + (seenAtMs - server)
}

private fun wireView(status: PulseStatus, plan: PlanCacheRow?, planPath: String): WireView {
  val activity = status.activity.trim()
  return emptyView().copy(
    available = status.available,
    busy = status.busy,
    sending = status.sending,
    modeLocked = status.available && !status.canChangeMode,
    planRunning = status.planRunning,
    phase = activity.ifEmpty { status.phase },
    statusText = status.statusText.ifEmpty { "Ready" },
    canSend = status.canSend,
    canSteer = status.canSteer,
    canStop = status.canStop,
    canChangeMode = status.canChangeMode,
    remoteApproval = status.remoteApproval,
    errorText = status.errorText,
    mode = status.mode,
    planPath = plan?.path ?: planPath,
    planTitle = plan?.title.orEmpty(),
    usageCaption = status.usageCaption,
    usageHint = status.usageHint
  )
}

private fun liveTurn(
  row: TurnRow?,
  liveId: String?,
  index: Int,
  mode: String,
  dao: MonitorDao,
  images: List<ImageRow>
): WireTurn? {
  if (liveId.isNullOrEmpty()) return null
  if (row == null) return WireTurn(index, liveId, mode, "", "", "", live = true)
  return wireTurn(row, loadTurnItems(dao, row.id), images, true)
}

/** A stored answer can be larger than Android's cursor window. The outline still paints. */
internal fun loadTurnItems(dao: MonitorDao, turnId: String): List<ItemRow> {
  return try {
    dao.items(turnId)
  } catch (_: Exception) {
    try {
      dao.itemOutlines(turnId)
    } catch (_: Exception) {
      emptyList()
    }
  }
}

internal fun loadItemBody(dao: MonitorDao, id: String): String {
  return try {
    dao.item(id)?.body.orEmpty()
  } catch (_: Exception) {
    try {
      dao.itemBodyPrefix(id, DisplayBodyChars).orEmpty()
    } catch (_: Exception) {
      ""
    }
  }
}

private const val DisplayBodyChars = 100_000

private fun wireTurn(row: TurnRow, items: List<ItemRow>, images: List<ImageRow>, live: Boolean): WireTurn {
  return WireTurn(
    turnIndex = row.index,
    id = row.id,
    mode = row.mode,
    createdAt = if (row.createdAt > 0L) java.time.Instant.ofEpochMilli(row.createdAt).toString() else "",
    promptPreview = previewOf(row.prompt),
    errorText = row.errorText,
    prompt = row.prompt,
    durationMs = row.duration,
    live = live || row.outcome == LiveTurnOutcome,
    blocks = blocksFor(row, items, images)
  )
}

private fun blocksFor(row: TurnRow, items: List<ItemRow>, images: List<ImageRow>): List<WireBlock> {
  val blocks = ArrayList<WireBlock>()
  if (row.prompt.isNotEmpty() && items.none { it.kind.equals("user", ignoreCase = true) }) {
    blocks += WireBlock("user", "", "", "", "", row.prompt, false, true, 0, emptyList())
  }
  val used = HashSet<String>()
  for (item in items) {
    val attached = images.filter { it.itemId == item.id }
    attached.forEach { used += it.id }
    blocks += blockFor(item, attached)
  }
  val orphans = images.filter { it.turnId == row.id && it.id !in used && (it.itemId.isEmpty() || items.none { item -> item.id == it.itemId }) }
  for (image in orphans) {
    if (image.id in used) continue
    used += image.id
    blocks += WireBlock("note", image.id, image.name, "", "", "", false, true, 0, listOf(wireImage(image)))
  }
  if (row.errorText.isNotEmpty()) {
    blocks += WireBlock("note", "", "", "", "", row.errorText, false, false, 0, emptyList())
  }
  return blocks
}

private fun blockFor(item: ItemRow, images: List<ImageRow>): WireBlock {
  val running = item.state.equals("running", ignoreCase = true)
  val failed = item.state.equals("failed", ignoreCase = true) || item.state.equals("error", ignoreCase = true)
  val attached = images.map { wireImage(it) }
  if (item.kind.equals("image", ignoreCase = true)) {
    val tiles = if (attached.isNotEmpty()) attached else {
      val path = item.body
      listOf(WireImage(item.id, item.title.ifEmpty { item.id }, "", 0, 0, path, path.isEmpty()))
    }
    return WireBlock("note", item.id, item.title, "", "", "", false, !failed, 0, tiles)
  }
  return WireBlock(
    kind = item.kind,
    blockId = item.id,
    title = item.title,
    toolName = item.toolName,
    toolId = "",
    body = item.body,
    running = running,
    ok = !failed,
    durationMs = item.durationMs,
    images = attached
  )
}

private fun wireImage(row: ImageRow): WireImage {
  return WireImage(
    id = row.id,
    name = row.name.ifEmpty { row.id },
    mime = "",
    width = 0,
    height = 0,
    displayPath = row.localPath,
    missing = false
  )
}

private fun previewOf(prompt: String): String {
  val line = prompt.lineSequence().firstOrNull()?.trim().orEmpty()
  if (line.length <= 80) return line
  return line.substring(0, 80)
}

/** The first line with text, as the desktop History list shows it. The pulse marks the open chat; the menu's tick does that here. */
internal fun conversationMenuTitle(title: String): String {
  val line = title.removePrefix("Current — ").lineSequence().map { it.trim() }.firstOrNull { it.isNotEmpty() }
  return line ?: "Untitled"
}

/** Creation time in the form the desktop History list uses. An empty chat has none there. */
internal fun conversationMenuDate(title: String, createdMs: Long, zone: java.time.ZoneId = java.time.ZoneId.systemDefault()): String {
  if (createdMs <= 0L || title == EmptyConversationTitle) return ""
  return java.time.Instant.ofEpochMilli(createdMs).atZone(zone).format(MenuDateFormat)
}

private const val EmptyConversationTitle = "Current (empty)"
private val MenuDateFormat = java.time.format.DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm", java.util.Locale.UK)

/**
 * The plan to show with no pulse. [hostPath] is the plan the desktop last had
 * open, so a plan closed there stays closed here. When it is null the desktop
 * has not said: the plan already on screen stays, otherwise the newest cached
 * plan with rows, since only a current plan has its rows read, and plan names
 * carry their date. A listed plan whose rows were never read is the last resort.
 */
internal fun offlinePlanPath(shownPath: String, plans: List<PlanCacheRow>, hostPath: String? = null): String {
  if (hostPath != null) return if (plans.any { it.path == hostPath }) hostPath else ""
  if (shownPath.isNotEmpty() && plans.any { it.path == shownPath }) return shownPath
  val withRows = plans.filter { planRowsOf(it.rowsJson).isNotEmpty() }.maxByOrNull { it.path }
  return withRows?.path ?: plans.firstOrNull()?.path.orEmpty()
}

private fun planRowsOf(json: String): List<PlanRow> {
  if (json.isEmpty()) return emptyList()
  val root = parseJson(json) ?: return emptyList()
  val values = when (root) {
    is JsonValue.Arr -> root.values
    else -> root.array("rows")
  }
  return values.mapIndexed { index, row ->
    PlanRow(
      index = row.int("index", index),
      level = row.int("level"),
      title = row.text("title"),
      parentTitle = row.text("parent_title"),
      status = row.text("status"),
      actionable = row.bool("actionable")
    )
  }
}

/** A control is offered only when its command type is in the hello capabilities. An empty set has not been read yet. */
fun commandWired(capabilities: Set<String>, command: String, ready: Boolean): Boolean {
  if (capabilities.isNotEmpty() && command !in capabilities) return false
  return ready
}

/** The first matching answer is delivered. A mismatched id does not change the active request. */
fun approvalDelivery(activeId: String, deliveredId: String, toolId: String, decision: String): String? {
  if (toolId.isEmpty() || activeId.isEmpty() || toolId != activeId) return null
  if (deliveredId == toolId) return null
  if (decision != "allow" && decision != "deny") return null
  return decision
}

/** The pulse opens the sheet. GET /v4/approval refreshes the long summary; it does not gate the sheet. */
fun approvalNotice(pulseJson: String, detailJson: String): ApprovalNotice? =
  approvalNoticeOf(if (pulseJson.isEmpty()) null else parsePulse(pulseJson), detailJson)

/** As above, for a pulse already parsed. */
internal fun approvalNoticeOf(pulseView: PulseView?, detailJson: String): ApprovalNotice? {
  val root = pulseView?.root
  val approval = root?.field("approval") as? JsonValue.Obj ?: return null
  val id = approval.text("id")
  if (id.isEmpty()) return null
  val detail = parseJson(detailJson)
  val detailId = detail?.text("id").orEmpty().ifEmpty { detail?.text("tool_id").orEmpty() }
  val same = detailId == id
  val remote = root.field("status")?.bool("remote_approval") == true
  val detailSummary = if (same) detail?.text("summary").orEmpty() else ""
  val detailMode = if (same) detail?.text("mode_caption").orEmpty() else ""
  val detailDecisions = if (same) detail?.field("decisions_accepted") else null
  val decisions = when (detailDecisions) {
    JsonValue.Yes -> true
    JsonValue.No -> false
    else -> when (approval.field("decisions")) {
      JsonValue.Yes -> true
      JsonValue.No -> false
      else -> remote
    }
  }
  return ApprovalNotice(
    active = true,
    toolId = id,
    toolName = approval.text("tool_name").ifEmpty { if (same) detail?.text("tool_name").orEmpty() else "" },
    summary = detailSummary.ifEmpty { approval.text("summary") },
    modeCaption = detailMode.ifEmpty { approval.text("mode").ifEmpty { approval.text("mode_caption") } },
    decisionsAccepted = decisions
  )
}

/** Same request keeps a longer fetched summary. A new id, or a longer notice, replaces it. */
fun mergedApproval(notice: ApprovalNotice?, previous: ApprovalNotice?): ApprovalNotice? {
  if (notice == null) return null
  val kept = previous?.takeIf { it.toolId == notice.toolId && it.summary.length > notice.summary.length }
  if (kept == null) return notice
  return notice.copy(summary = kept.summary, modeCaption = notice.modeCaption.ifEmpty { kept.modeCaption })
}

private fun shownConversationId(
  conversations: List<computing.michell.monitor.data.ConversationRow>,
  pulseId: String?,
  kind: MonitorLink,
  reviewedId: String
): String {
  val reviewed = reviewedId.takeIf { id -> id.isNotEmpty() && conversations.any { it.id == id } }
  if (reviewed != null && kind != MonitorLink.Connected) return reviewed
  if (kind == MonitorLink.Connected && pulseId != null) return pulseId
  val live = pulseId?.takeIf { it.isNotEmpty() }
  if (live != null) return live
  return conversations.firstOrNull { it.current }?.id ?: conversations.firstOrNull()?.id ?: reviewed.orEmpty()
}

private fun outboxPrompt(row: OutboxRow, running: Boolean, latest: Boolean): PendingPromptMark? {
  val delivery = when (row.state) {
    OutboxPending -> PromptDelivery.Queued
    OutboxSending -> if (row.lastError.isEmpty()) PromptDelivery.Sending else PromptDelivery.AwaitingConfirmation
    OutboxSent -> if (running) PromptDelivery.Running else PromptDelivery.Received
    OutboxFailed -> PromptDelivery.Failed
    else -> return null
  }
  val parsed = parseJson(row.argsJson)
  val text = parsed?.text("text").orEmpty().ifEmpty { parsed?.text("note").orEmpty() }
  if (text.isEmpty()) return null
  val editable = row.state == OutboxPending && row.lastError != "unsaved_edits"
  return PendingPromptMark(row.commandId, text, editable, editable || row.state == OutboxFailed,
    delivery, row.lastError.takeIf { row.state == OutboxFailed }.orEmpty(),
    latest && row.state == OutboxFailed)
}