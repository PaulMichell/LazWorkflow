package computing.michell.monitor.net

/* In-memory live tail. A pulse applies here before Room, so the open block
   can paint the next characters without a database invalidation.
   (c) 2026 Michell Computing. */

import java.nio.charset.StandardCharsets

data class LiveTailBlock(
  val id: String,
  val kind: String,
  val state: String,
  val title: String,
  val toolName: String,
  val revision: Long,
  val bytes: Long,
  val body: String,
  val gap: Boolean
)

data class LiveTailSnapshot(
  val turnId: String = "",
  val turnIndex: Int = 0,
  val runningId: String = "",
  val blocks: List<LiveTailBlock> = emptyList(),
  val gapOpen: Boolean = false,
  val matchesRunning: Boolean = true,
  val epoch: String = "",
  val frozen: Boolean = false,
  val closedTurnId: String = "",
  val closedBlocks: List<LiveTailBlock> = emptyList()
) {
  companion object {
    val Empty = LiveTailSnapshot()
  }
}

/** The bytes the phone will claim on the next pulse. Empty until an item is known. */
data class HeldCursor(val id: String = "", val bytes: Int = 0, val check: String = "") {
  companion object {
    val Empty = HeldCursor()
  }
}

/** Applies `live.items` text. A suffix appends. A gap replaces, or leaves the
    held body when the pulse sent no text. A mismatched start is not stitched. */
class LiveTail {
  private val gate = Any()
  private var epoch = ""
  private var turnId = ""
  private var turnIndex = 0
  private var runningId = ""
  private var frozen = false
  private var closedTurnId = ""
  private var closedBlocks = emptyList<LiveTailBlock>()
  private val blocks = LinkedHashMap<String, LiveTailBlock>()
  /** Blocks with an item GET queued or running. Only these keep [LiveTailSnapshot.gapOpen] set. */
  private val fetching = HashSet<String>()

  fun clear() = synchronized(gate) { clearUnlocked() }

  private fun clearUnlocked() {
    epoch = ""
    turnId = ""
    turnIndex = 0
    runningId = ""
    frozen = false
    closedTurnId = ""
    closedBlocks = emptyList()
    blocks.clear()
    fetching.clear()
  }

  /** The engine queued (open) or ended a fetch for a block. [publish] runs inside the tail lock, as for
      [acceptFetch], and only when [LiveTailSnapshot.gapOpen] can have changed. */
  fun noteFetch(id: String, open: Boolean, publish: (LiveTailSnapshot) -> Unit = {}): LiveTailSnapshot =
    synchronized(gate) {
      val changed = if (open) fetching.add(id) else fetching.remove(id)
      val result = snapshot()
      if (changed && blocks[id]?.gap == true) publish(result)
      result
    }

  /** Running item, including a known id whose body is still empty. */
  fun heldCursor(): HeldCursor = synchronized(gate) {
    val running = blocks[runningId] ?: return@synchronized HeldCursor.Empty
    if (running.id.isEmpty()) return@synchronized HeldCursor.Empty
    val encoded = running.body.toByteArray(StandardCharsets.UTF_8)
    val check = if (encoded.size >= 64) monitorHash(encoded, encoded.size - 64, 64) else ""
    HeldCursor(running.id, encoded.size, check)
  }

  /** A gap GET. A shorter body must not replace text the pulse already applied.
      [publish] runs inside the tail lock, so snapshots from two threads are published in the order they were made. */
  fun acceptFetch(
    id: String, body: String, revision: Long, totalBytes: Long, publish: (LiveTailSnapshot) -> Unit = {}
  ): LiveTailSnapshot = synchronized(gate) { acceptFetchUnlocked(id, body, revision, totalBytes).also(publish) }

  private fun acceptFetchUnlocked(id: String, body: String, revision: Long, totalBytes: Long): LiveTailSnapshot {
    val previous = blocks[id] ?: return snapshot()
    if (body.isEmpty() || utf8Size(body) < utf8Size(previous.body)) return snapshot()
    val size = utf8Size(body).toLong()
    val announced = maxOf(previous.bytes, totalBytes, size)
    blocks[id] = previous.copy(
      body = body,
      bytes = announced,
      revision = maxOf(previous.revision, revision),
      gap = size < announced
    )
    return snapshot()
  }

  /** [publish] runs inside the tail lock, as for [acceptFetch]. */
  fun apply(json: String, publish: (LiveTailSnapshot) -> Unit = {}): LiveTailSnapshot =
    synchronized(gate) { applyUnlocked(json).also(publish) }

  private fun applyUnlocked(json: String): LiveTailSnapshot {
    val root = parseJson(json) ?: return snapshot()
    val nextEpoch = root.text("epoch")
    val freshEpoch = nextEpoch.isNotEmpty() && epoch.isNotEmpty() && nextEpoch != epoch
    if (freshEpoch) {
      blocks.clear()
      fetching.clear()
      turnId = ""
      runningId = ""
      frozen = false
      closedTurnId = ""
      closedBlocks = emptyList()
    }
    if (nextEpoch.isNotEmpty()) epoch = nextEpoch
    val closedId = root.text("closed_turn")
    val live = root.field("live") as? JsonValue.Obj
    if (live == null) {
      frozen = turnId.isNotEmpty() && !freshEpoch
      if (frozen) {
        closedTurnId = turnId
        closedBlocks = blocks.values.toList()
      }
      return snapshot(freshEpoch)
    }
    val nextTurn = live.text("turn_id")
    if (nextTurn != turnId) {
      if (!freshEpoch && turnId.isNotEmpty() && (closedId.isEmpty() || closedId == turnId)) {
        closedTurnId = turnId
        closedBlocks = blocks.values.toList()
      }
      blocks.clear()
      // The engine reads the new turn only after this apply, so no fetch for it is lost here.
      fetching.clear()
      turnId = nextTurn
    }
    frozen = false
    turnIndex = live.int("turn_index")
    runningId = (live.field("item") as? JsonValue.Obj)?.text("id").orEmpty()
    val seen = HashSet<String>()
    for (value in live.array("items")) {
      val item = value as? JsonValue.Obj ?: continue
      val id = item.text("id")
      if (id.isEmpty()) continue
      seen += id
      val previous = blocks[id]
      val hasText = item.field("text") != null
      val text = item.text("text")
      val gap = item.bool("gap")
      val start = item.int("start")
      val announced = item.long("bytes")
      val suffixOfOldEpoch = freshEpoch && !gap && start > 0
      val body = when {
        !hasText -> previous?.body.orEmpty()
        suffixOfOldEpoch -> ""
        else -> applyText(previous?.body.orEmpty(), text, gap, start)
      }
      val waiting = suffixOfOldEpoch || (hasText && gap && text.isEmpty() && utf8Size(body) < announced)
      blocks[id] = LiveTailBlock(
        id,
        item.text("kind"),
        item.text("state"),
        item.text("title"),
        item.text("tool_name"),
        item.long("revision"),
        announced,
        body,
        waiting
      )
    }
    blocks.keys.retainAll(seen)
    return snapshot(freshEpoch)
  }

  private fun snapshot(freshEpoch: Boolean = false): LiveTailSnapshot {
    val running = blocks[runningId]
    // A gap with no fetch queued or running is not Catching up: nothing is coming for it.
    val gapOpen = freshEpoch || blocks.values.any { block -> block.gap && block.id in fetching }
    val matches = !freshEpoch && (runningId.isEmpty() || (running != null && !running.gap && utf8Size(running.body) >= running.bytes))
    return LiveTailSnapshot(
      turnId, turnIndex, runningId, blocks.values.toList(), gapOpen, matches,
      epoch, frozen, closedTurnId, closedBlocks
    )
  }

  private fun applyText(held: String, text: String, gap: Boolean, start: Int): String {
    if (gap) {
      if (text.isEmpty()) return held
      return text
    }
    val heldBytes = utf8Size(held)
    if (start < 0 || start > heldBytes) return held
    if (start == heldBytes) return held + text
    return utf8Prefix(held, start) + text
  }
}

internal fun utf8Size(text: String): Int = text.toByteArray(StandardCharsets.UTF_8).size

internal fun utf8Prefix(text: String, bytes: Int): String {
  if (bytes <= 0) return ""
  val encoded = text.toByteArray(StandardCharsets.UTF_8)
  if (bytes >= encoded.size) return text
  var count = bytes
  while (count > 0 && (encoded[count].toInt() and 0xC0) == 0x80) count -= 1
  return String(encoded, 0, count, StandardCharsets.UTF_8)
}
