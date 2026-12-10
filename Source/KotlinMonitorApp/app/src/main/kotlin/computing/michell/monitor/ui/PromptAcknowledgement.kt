package computing.michell.monitor.ui

/* Acknowledge a prompt from desktop content after this submission (c) 2026 Michell Computing. */

import computing.michell.monitor.ui.model.MonitorUi
import computing.michell.monitor.ui.model.PendingPromptMark
import computing.michell.monitor.ui.model.WireBlock
import computing.michell.monitor.ui.model.WireTurn

/** Include history so an older identical prompt cannot acknowledge a new submission. */
fun promptBaselineOf(turn: WireTurn?, turns: List<WireTurn> = emptyList()): Set<String> {
  return (turns + listOfNotNull(turn)).flatMap { row ->
    val blocks = displayBlocks(row).mapNotNull { block ->
      if (block.kind == "user" || block.kind == "steer") promptBlockKey(row.id, block) else null
    }
    val prompt = row.prompt.trim()
    if (prompt.isEmpty()) blocks else blocks + promptFieldKey(row.id, prompt)
  }.toSet()
}

fun promptFieldKey(turnId: String, prompt: String): String {
  return turnId + "\u0000prompt\u0000" + prompt.trim()
}

fun promptBlockKey(turnId: String, block: WireBlock): String {
  val identity = if (block.blockId.isNotEmpty()) block.blockId else turnId
  return identity + "\u0000" + block.kind + "\u0000" + block.body.trim()
}

/**
 * The desktop may append an IDE-context note, or put the prompt on its own line
 * after another note. Either is the same prompt, not a later message.
 */
fun samePromptText(sent: String, shown: String): Boolean {
  val wanted = sent.trim()
  val body = shown.trim()
  if (wanted.isEmpty() || body.isEmpty()) return false
  if (promptTextAt(wanted, body)) return true
  return body.lineSequence().any { line -> promptTextAt(wanted, line.trim()) }
}

private fun promptTextAt(wanted: String, body: String): Boolean {
  if (body == wanted) return true
  return body.startsWith(wanted) && body.getOrNull(wanted.length)?.isWhitespace() == true
}

/** A user or steer block that arrived after this submission, even if the desktop added a context note. */
fun hostHasLaterUserBlock(state: MonitorUi): Boolean {
  val live = state.live ?: return false
  return displayBlocks(live).any { block ->
    (block.kind == "user" || block.kind == "steer") &&
      block.body.trim().isNotEmpty() &&
      promptBlockKey(live.id, block) !in state.promptBaseline
  }
}

/** How many prompts are still waiting to appear. Zero is not a banner. */
fun waitingPromptBanner(count: Int): String {
  return when (count) {
    0 -> ""
    1 -> "1 prompt waiting"
    else -> "$count prompts waiting"
  }
}

/**
 * The prompt field stays up with the link down. Send queues; it does not wait
 * for a socket. Callers must not gate the field on the chip.
 */
fun promptFieldEnabled(@Suppress("UNUSED_PARAMETER") disconnected: Boolean): Boolean = true

/**
 * Baseline captured when this queue started. Freeze the screen from before the
 * queue, not the turns that may already contain this submission.
 */
fun queueBaseline(
  queued: Boolean,
  continuing: Boolean,
  previous: Set<String>,
  priorLive: WireTurn?,
  priorTurns: List<WireTurn>
): Set<String> {
  if (!queued) return emptySet()
  if (continuing) return previous
  return promptBaselineOf(priorLive, priorTurns)
}

/**
 * Queued prompts whose turn has not appeared. A stored command id wins. A posted
 * prompt also clears when a later user, steer, or turn prompt matches. An unsent
 * prompt is not cleared by an older copy of the same text.
 */
fun pendingPromptMarks(
  queued: List<PendingPromptMark>,
  seenCommandIds: Set<String>,
  turns: List<WireTurn>,
  live: WireTurn?,
  baseline: Set<String>
): List<PendingPromptMark> {
  val left = queued.filter { mark -> mark.id.isEmpty() || mark.id !in seenCommandIds }.toMutableList()
  val state = MonitorUi(turns = turns, live = live, promptBaseline = baseline)
  for (body in laterUserBodies(state)) {
    val index = left.indexOfFirst { mark -> !mark.editable && samePromptText(mark.text, body) }
    if (index >= 0) left.removeAt(index)
  }
  return left
}

/**
 * A sent prompt with no recorded turn is an old stuck row. One that was already
 * shown as sent is finished once the desktop is not still on that turn.
 */
fun sentPromptStale(argsJson: String, state: String, liveTurnId: String?, alreadyShownSent: Boolean): Boolean {
  if (state != "sent") return false
  val accepted = acceptedTurnId(argsJson)
  if (accepted.isEmpty()) return true
  if (!alreadyShownSent) return false
  return accepted != liveTurnId.orEmpty()
}

fun acceptedTurnId(argsJson: String): String {
  val marker = "\"turn_id\":\""
  val at = argsJson.indexOf(marker)
  if (at < 0) return ""
  val from = at + marker.length
  val end = argsJson.indexOf('"', from)
  if (end < 0) return ""
  return argsJson.substring(from, end)
}

private fun laterUserBodies(state: MonitorUi): List<String> {
  return (state.turns + listOfNotNull(state.live)).flatMap { turn ->
    val fromBlocks = displayBlocks(turn).mapNotNull { block ->
      val text = block.body.trim()
      if ((block.kind == "user" || block.kind == "steer") && text.isNotEmpty() &&
        promptBlockKey(turn.id, block) !in state.promptBaseline) text else null
    }
    val prompt = turn.prompt.trim()
    if (prompt.isEmpty() || promptFieldKey(turn.id, prompt) in state.promptBaseline) return@flatMap fromBlocks
    if (fromBlocks.any { body -> samePromptText(prompt, body) || samePromptText(body, prompt) }) fromBlocks
    else fromBlocks + prompt
  }
}

/** A snapshot may already have moved the acknowledged prompt into a completed turn. */
fun promptShown(state: MonitorUi, text: String): Boolean {
  val wanted = text.trim()
  if (wanted.isEmpty()) return true
  return (state.turns + listOfNotNull(state.live)).any { turn ->
    val blocks = displayBlocks(turn)
    val blockMatch = blocks.any { block ->
      (block.kind == "user" || block.kind == "steer") &&
        samePromptText(wanted, block.body) &&
        promptBlockKey(turn.id, block) !in state.promptBaseline
    }
    if (blockMatch) return@any true
    val prompt = turn.prompt.trim()
    prompt.isNotEmpty() && samePromptText(wanted, prompt) && promptFieldKey(turn.id, prompt) !in state.promptBaseline
  }
}
