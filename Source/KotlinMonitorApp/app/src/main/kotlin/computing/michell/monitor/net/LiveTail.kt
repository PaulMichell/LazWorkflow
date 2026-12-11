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
  val matchesRunning: Boolean = true
) {
  companion object {
    val Empty = LiveTailSnapshot()
  }
}

/** Applies `live.items` text. A suffix appends. A gap replaces, or leaves the
    held body when the pulse sent no text. A mismatched start is not stitched. */
class LiveTail {
  private var turnId = ""
  private var turnIndex = 0
  private var runningId = ""
  private val blocks = LinkedHashMap<String, LiveTailBlock>()

  fun clear() {
    turnId = ""
    turnIndex = 0
    runningId = ""
    blocks.clear()
  }

  fun apply(json: String): LiveTailSnapshot {
    val root = parseJson(json) ?: return snapshot()
    val live = root.field("live") as? JsonValue.Obj
    if (live == null) return snapshot()
    val nextTurn = live.text("turn_id")
    if (nextTurn != turnId) {
      blocks.clear()
      turnId = nextTurn
    }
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
      val body = if (!hasText) previous?.body.orEmpty() else applyText(previous?.body.orEmpty(), text, gap, start)
      val waiting = hasText && gap && text.isEmpty() && utf8Size(body) < announced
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
    return snapshot()
  }

  fun snapshot(): LiveTailSnapshot {
    val running = blocks[runningId]
    val gapOpen = blocks.values.any { block -> block.gap }
    val matches = runningId.isEmpty() || (running != null && !running.gap && utf8Size(running.body) >= running.bytes)
    return LiveTailSnapshot(turnId, turnIndex, runningId, blocks.values.toList(), gapOpen, matches)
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
