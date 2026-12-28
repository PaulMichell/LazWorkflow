package computing.michell.monitor.net

/* In-memory live tail. A pulse applies here before Room, so the open block
   can paint the next characters without a database invalidation.
   (c) 2026 Michell Computing.

   Each block keeps its UTF-8 size and the check of its last 64 bytes. An
   append adds the suffix's size; a replace measures the new body once. No
   per-pulse path encodes a whole body. */

import java.nio.charset.StandardCharsets

/** Bytes covered by the held check, as the host expects for `held_check`. */
internal const val HeldCheckBytes = 64

/** Encodes live text as UTF-8. A test replaces it to count the bytes a pulse encodes. */
@Volatile internal var liveTextEncoder: (String) -> ByteArray = { text -> text.toByteArray(StandardCharsets.UTF_8) }

data class LiveTailBlock(
  val id: String,
  val kind: String,
  val state: String,
  val title: String,
  val toolName: String,
  val revision: Long,
  val bytes: Long,
  val body: String,
  val gap: Boolean,
  /** UTF-8 size of [body]. */
  val heldBytes: Int,
  /** Check of the last 64 bytes of [body]. Empty while [body] is shorter. */
  val heldCheck: String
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

/** A block body with its size and check. */
private class HeldText(val body: String, val bytes: Int, val check: String) {
  companion object {
    val Empty = HeldText("", 0, "")
  }
}

/** Applies `live.items` text. A suffix appends. A gap replaces, or leaves the
    held body when the pulse sent no text. A mismatched start is not stitched. */
class LiveTail {
  private val gate = Any()
  private var epoch = ""
  private var conversationId = ""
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
    conversationId = ""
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

  /** Running item, including a known id whose body is still empty. Read from the counts the last apply kept. */
  fun heldCursor(): HeldCursor = synchronized(gate) {
    val running = blocks[runningId] ?: return@synchronized HeldCursor.Empty
    if (running.id.isEmpty()) return@synchronized HeldCursor.Empty
    HeldCursor(running.id, running.heldBytes, running.heldCheck)
  }

  /** A gap GET. A shorter body must not replace text the pulse already applied.
      [publish] runs inside the tail lock, so snapshots from two threads are published in the order they were made. */
  fun acceptFetch(
    id: String, body: String, revision: Long, totalBytes: Long, publish: (LiveTailSnapshot) -> Unit = {}
  ): LiveTailSnapshot = synchronized(gate) { acceptFetchUnlocked(id, body, revision, totalBytes).also(publish) }

  private fun acceptFetchUnlocked(id: String, body: String, revision: Long, totalBytes: Long): LiveTailSnapshot {
    val previous = blocks[id] ?: return snapshot()
    if (body.isEmpty()) return snapshot()
    val size = utf8Size(body)
    if (size < previous.heldBytes) return snapshot()
    val announced = maxOf(previous.bytes, totalBytes, size.toLong())
    blocks[id] = previous.copy(
      body = body,
      bytes = announced,
      revision = maxOf(previous.revision, revision),
      gap = size < announced,
      heldBytes = size,
      heldCheck = tailCheck(body, size)
    )
    return snapshot()
  }

  /** Parses [json] and applies it. The session passes the view the pulse thread already parsed instead. */
  fun apply(json: String, publish: (LiveTailSnapshot) -> Unit = {}): LiveTailSnapshot {
    val pulse = parsePulse(json) ?: return synchronized(gate) { snapshot() }
    return apply(pulse, publish)
  }

  /** [publish] runs inside the tail lock, as for [acceptFetch]. */
  fun apply(pulse: PulseView, publish: (LiveTailSnapshot) -> Unit = {}): LiveTailSnapshot =
    synchronized(gate) { applyUnlocked(pulse).also(publish) }

  private fun applyUnlocked(pulse: PulseView): LiveTailSnapshot {
    val nextEpoch = pulse.epoch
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
    // The desktop opened another chat. The text held here belongs to the one it left.
    if (pulse.conversationId.isNotEmpty()) {
      if (conversationId.isNotEmpty() && conversationId != pulse.conversationId) {
        blocks.clear()
        fetching.clear()
        turnId = ""
        runningId = ""
        closedTurnId = ""
        closedBlocks = emptyList()
      }
      conversationId = pulse.conversationId
    }
    val closedId = pulse.closedTurn
    if (!pulse.hasLive) {
      frozen = turnId.isNotEmpty() && !freshEpoch
      if (frozen) {
        closedTurnId = turnId
        closedBlocks = blocks.values.toList()
      }
      return snapshot(freshEpoch)
    }
    val nextTurn = pulse.liveTurnId.orEmpty()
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
    turnIndex = pulse.liveTurnIndex
    runningId = pulse.liveItemId.orEmpty()
    val seen = HashSet<String>()
    for (item in pulse.items) {
      seen += item.id
      val previous = blocks[item.id]
      val text = item.text
      val suffixOfOldEpoch = freshEpoch && !item.gap && item.start > 0
      val held = when {
        text == null -> previous?.let { HeldText(it.body, it.heldBytes, it.heldCheck) } ?: HeldText.Empty
        suffixOfOldEpoch -> HeldText.Empty
        else -> applyText(previous, text, item.gap, item.start)
      }
      val waiting = suffixOfOldEpoch || (text != null && item.gap && text.isEmpty() && held.bytes < item.bytes)
      blocks[item.id] = LiveTailBlock(
        item.id,
        item.kind,
        item.state,
        item.title,
        item.toolName,
        item.revision,
        item.bytes,
        held.body,
        waiting,
        held.bytes,
        held.check
      )
    }
    blocks.keys.retainAll(seen)
    return snapshot(freshEpoch)
  }

  private fun snapshot(freshEpoch: Boolean = false): LiveTailSnapshot {
    val running = blocks[runningId]
    // A gap with no fetch queued or running is not Catching up: nothing is coming for it.
    val gapOpen = freshEpoch || blocks.values.any { block -> block.gap && block.id in fetching }
    val matches = !freshEpoch && (runningId.isEmpty() || (running != null && !running.gap && running.heldBytes >= running.bytes))
    return LiveTailSnapshot(
      turnId, turnIndex, runningId, blocks.values.toList(), gapOpen, matches,
      epoch, frozen, closedTurnId, closedBlocks
    )
  }

  /** An append encodes only the suffix and the last 64 characters. A replace measures the new body once. */
  private fun applyText(previous: LiveTailBlock?, text: String, gap: Boolean, start: Int): HeldText {
    val kept = previous?.let { HeldText(it.body, it.heldBytes, it.heldCheck) } ?: HeldText.Empty
    if (gap) return if (text.isEmpty()) kept else measured(text)
    val heldBytes = kept.bytes
    if (start < 0 || start > heldBytes) return kept
    if (start < heldBytes) return measured(utf8Prefix(kept.body, start) + text)
    if (text.isEmpty()) return kept
    val suffix = liveTextEncoder(text)
    val body = kept.body + text
    val bytes = heldBytes + suffix.size
    val check = if (suffix.size >= HeldCheckBytes) monitorHash(suffix, suffix.size - HeldCheckBytes, HeldCheckBytes)
      else tailCheck(body, bytes)
    return HeldText(body, bytes, check)
  }

  private fun measured(body: String): HeldText {
    val bytes = utf8Size(body)
    return HeldText(body, bytes, tailCheck(body, bytes))
  }
}

/** Check of the last 64 bytes of [body], whose UTF-8 size is [bytes]. Encodes at most the last 65 characters:
    64 characters hold at least 64 bytes, and one more keeps a surrogate pair whole. */
internal fun tailCheck(body: String, bytes: Int): String {
  if (bytes < HeldCheckBytes) return ""
  var from = (body.length - HeldCheckBytes).coerceAtLeast(0)
  if (from > 0 && Character.isLowSurrogate(body[from])) from -= 1
  val encoded = liveTextEncoder(if (from == 0) body else body.substring(from))
  if (encoded.size < HeldCheckBytes) return ""
  return monitorHash(encoded, encoded.size - HeldCheckBytes, HeldCheckBytes)
}

internal fun utf8Size(text: String): Int = liveTextEncoder(text).size

internal fun utf8Prefix(text: String, bytes: Int): String {
  if (bytes <= 0) return ""
  val encoded = liveTextEncoder(text)
  if (bytes >= encoded.size) return text
  var count = bytes
  while (count > 0 && (encoded[count].toInt() and 0xC0) == 0x80) count -= 1
  return String(encoded, 0, count, StandardCharsets.UTF_8)
}
