package computing.michell.monitor.ui

/* Plan list. Status tags match the assistant plan list.
   The title and document name scroll with the rows.
   Headings stay plain. Run becomes Stop while a run is going.
   Open previews the plan document. A long press previews that section. (c) 2026 Michell Computing. */

import computing.michell.monitor.ui.model.MonitorUi
import computing.michell.monitor.ui.model.PlanIncompleteLabel
import computing.michell.monitor.ui.model.PlanInlineBytes
import computing.michell.monitor.ui.model.PlanRow
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.activity.compose.BackHandler
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.util.Locale

/* Slightly rounded, not a capsule. Same 4px corner as BuildTodoListDrawItem. */
private val PlanTagShape = RoundedCornerShape(4.dp)

/** Pastel fill, darker ink, darker border. Colours match the assistant plan tags. */
data class PlanMarker(
  val caption: String,
  val fill: Int,
  val ink: Int,
  val border: Int
)

/**
 * Tag for an actionable row. Headings and unknown statuses have none.
 * Wire values are the assistant status strings: not started, in progress, incomplete, complete, blocked.
 */
fun planLoaded(path: String): Boolean = path.isNotEmpty()

fun planRunCaption(running: Boolean): String = if (running) "Stop" else "Run"

/** Stop stays available during a run. Run waits until the current reply has finished. */
fun planRunEnabled(loaded: Boolean, online: Boolean, running: Boolean, sending: Boolean): Boolean {
  if (!online || !loaded) return false
  if (running) return true
  return !sending
}

/** New and Preview wait until the run ends. Stop stays on the Run button. */
fun planNewEnabled(online: Boolean, running: Boolean): Boolean = online && !running

fun planOpenEnabled(loaded: Boolean, running: Boolean): Boolean = loaded && !running

/** The desktop refuses to close a plan during a run or a reply. */
fun planCloseEnabled(loaded: Boolean, online: Boolean, running: Boolean, sending: Boolean): Boolean =
  loaded && online && !running && !sending

fun keptPlanBody(
  previousPath: String,
  previousBody: String,
  nextPath: String,
  nextBody: String,
  nextComplete: Boolean = false
): String {
  val next = shownPlanBody(nextBody.toByteArray(Charsets.UTF_8).size.toLong(), nextBody)
  val previous = shownPlanBody(previousBody.toByteArray(Charsets.UTF_8).size.toLong(), previousBody)
  if (nextComplete) return next
  if (next.isNotEmpty()) return next
  if (nextPath.isNotEmpty() && nextPath == previousPath) return previous
  return ""
}

fun shownPlanBody(total: Long, body: String): String {
  if (total > PlanInlineBytes) return ""
  if (body.toByteArray(Charsets.UTF_8).size > PlanInlineBytes) return ""
  return body
}

fun planFetchVisible(total: Long, received: Long, incomplete: Boolean): Boolean {
  if (total <= PlanInlineBytes) return false
  return incomplete || received < total
}

/** Same caption the desktop uses for a double-clicked row. */
fun planSectionCaption(row: PlanRow): String {
  val parent = row.parentTitle.trim()
  return if (parent.isEmpty()) row.title else "$parent — ${row.title}"
}

/**
 * Markdown for one plan row, matching the desktop double-click.
 * A section includes its items. An item stays that item only.
 */
fun planSectionExcerpt(body: String, row: PlanRow): String {
  if (body.isBlank() || row.title.isBlank()) return ""
  val lines = body.replace("\r\n", "\n").replace('\r', '\n').split('\n')
  val sections = planSections(lines)
  val match = sections.getOrNull(row.index)?.takeIf { it.title == row.title }
    ?: sections.firstOrNull { it.title == row.title && it.level == row.level && it.parent == row.parentTitle.trim() }
    ?: return ""
  val end = planSectionEnd(lines, match.start, if (match.actionable) 3 else match.level)
  if (end < match.start) return ""
  return lines.subList(match.start, end + 1).joinToString("\n").trimEnd()
}

internal const val PlanFetchingNotice = "Fetching the plan text from the desktop…"
internal const val PlanSectionAbsentNotice = "This section is not in the current plan text. It may have been renamed or removed."
internal const val PlanOfflineNotice = "This section is not in the plan text stored on this phone. It is fetched when the desktop is connected."

/** Shown in place of a section that [planSectionExcerpt] could not find in [body]. */
fun planSectionNotice(online: Boolean, body: String): String = when {
  !online -> PlanOfflineNotice
  body.isEmpty() -> PlanFetchingNotice
  else -> PlanSectionAbsentNotice
}

private data class PlanHeadingSlice(
  val start: Int,
  val level: Int,
  val title: String,
  val parent: String,
  val actionable: Boolean
)

private fun planSections(lines: List<String>): List<PlanHeadingSlice> {
  val sections = mutableListOf<PlanHeadingSlice>()
  var parent = ""
  for (index in lines.indices) {
    val heading = planAtxHeading(lines[index]) ?: continue
    val level = heading.first
    val title = heading.second
    if (level !in 1..3) continue
    if (level == 2) {
      parent = title
      sections += PlanHeadingSlice(index, 2, title, "", false)
    } else if (level == 3 && planStatusFollows(lines, index)) {
      sections += PlanHeadingSlice(index, 3, title, parent, true)
    } else if (level == 1) {
      parent = ""
    }
  }
  return sections
}

private fun planAtxHeading(line: String): Pair<Int, String>? {
  val text = line.trim()
  if (text.isEmpty() || text[0] != '#') return null
  var marks = 0
  while (marks < text.length && text[marks] == '#') marks++
  if (marks !in 1..6 || marks >= text.length || text[marks] != ' ') return null
  val title = text.substring(marks + 1).trim()
  if (title.isEmpty()) return null
  return marks to title
}

private fun planStatusFollows(lines: List<String>, heading: Int): Boolean {
  var index = heading + 1
  while (index < lines.size) {
    val level = planAtxHeading(lines[index])?.first ?: 0
    if (level in 1..3) return false
    if (lines[index].isBlank()) {
      index++
      continue
    }
    return lines[index].trim().startsWith("Status:", ignoreCase = true)
  }
  return false
}

private fun planSectionEnd(lines: List<String>, start: Int, stopAtLevel: Int): Int {
  for (index in start + 1 until lines.size) {
    val level = planAtxHeading(lines[index])?.first ?: continue
    if (level in 1..stopAtLevel) return index - 1
  }
  return lines.lastIndex
}

fun planMarker(status: String, actionable: Boolean): PlanMarker? {
  if (!actionable) return null
  return when (status.trim().lowercase(Locale.ROOT)) {
    "not started" -> PlanMarker("Not Started", 0xFFFFF3CD.toInt(), 0xFF795500.toInt(), 0xFFD4A017.toInt())
    "in progress" -> PlanMarker("In Progress", 0xFFE8F5E9.toInt(), 0xFF1B5E20.toInt(), 0xFF43A047.toInt())
    "incomplete" -> PlanMarker("Incomplete", 0xFFFFF9B3.toInt(), 0xFF795500.toInt(), 0xFFB8A500.toInt())
    "complete" -> PlanMarker("Complete", 0xFFE3F2FD.toInt(), 0xFF0D47A1.toInt(), 0xFF42A5F5.toInt())
    "blocked" -> PlanMarker("Blocked", 0xFFFFEBEE.toInt(), 0xFFB71C1C.toInt(), 0xFFE53935.toInt())
    else -> null
  }
}

@Composable
fun PlanScreen(
  ui: MonitorUi,
  onSelect: (Int) -> Unit,
  onRun: () -> Unit,
  onStop: () -> Unit,
  onNew: () -> Unit,
  onPreview: () -> Unit,
  onPreviewSection: (PlanRow) -> Unit,
  onClose: () -> Unit,
  onCancelFetch: () -> Unit = {},
  onContinueFetch: () -> Unit = {}
) {
  val loaded = planLoaded(ui.planPath)
  val running = ui.planRunning || ui.view.planRunning
  val online = !ui.disconnected
  Column(modifier = Modifier.fillMaxSize().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
    LazyColumn(modifier = Modifier.weight(1f)) {
      if (!loaded && ui.planTitle.isEmpty() && ui.planRows.isEmpty()) {
        item {
          Text("No plan is loaded.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
      }
      if (ui.planTitle.isNotEmpty() || ui.planPath.isNotEmpty()) {
        item {
          PlanHeading(ui.planTitle, ui.planPath)
        }
      }
      if (ui.planItem.isNotEmpty() && ui.planRows.none { it.title == ui.planItem || it.index.toString() == ui.planItem }) {
        item { Text(ui.planItem) }
      }
      items(ui.planRows) { row ->
        PlanRowLine(row.title, row.status, row.actionable, row.level, row.index == ui.selectedPlan, {
          onSelect(row.index)
        }) {
          onSelect(row.index)
          onPreviewSection(row)
        }
      }
    }
    Row(modifier = Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
      Button(
        onClick = { if (running) onStop() else onRun() },
        enabled = commandWired(
          ui.capabilities, if (running) "stop_plan" else "run_plan",
          !ui.stopPending && planRunEnabled(loaded, online, running, ui.view.sending || ui.view.busy)
        )
      ) { Text(if (running && ui.stopPending) "Stopping…" else planRunCaption(running)) }
      // New does not need a loaded plan. It is how the first plan is created.
      if ("new_plan" in ui.capabilities)
        Button(onClick = onNew, enabled = planNewEnabled(online, running)) { Text("New") }
      Button(onClick = onPreview, enabled = planOpenEnabled(loaded, running)) { Text("Preview") }
      Button(
        onClick = onClose,
        enabled = commandWired(
          ui.capabilities, "close_plan",
          planCloseEnabled(loaded, online, running, ui.view.sending || ui.view.busy)
        )
      ) { Text("Close") }
    }
    if (planFetchVisible(ui.planTotal, ui.planReceived, ui.planIncomplete)) {
      PlanFetchCard(ui.planReceived, ui.planTotal, ui.planIncomplete, onCancelFetch, onContinueFetch)
    }
  }
}

/** Fills the slot under the title header and above the status line. Full screen width. */
@Composable
fun PlanPreviewPanel(
  title: String,
  path: String,
  body: String,
  rows: List<PlanRow>,
  onDismiss: () -> Unit,
  modifier: Modifier = Modifier
) {
  BackHandler(onBack = onDismiss)
  val heading = title.ifEmpty { "Plan" }
  Surface(
    modifier = modifier
      .fillMaxSize()
      .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {},
    color = MaterialTheme.colorScheme.surface
  ) {
    Column(Modifier.fillMaxSize()) {
      HorizontalDivider()
      Column(
        modifier = Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
      ) {
        Text(heading, style = MaterialTheme.typography.titleMedium)
        if (path.isNotEmpty()) {
          Text(
            path,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            style = MaterialTheme.typography.bodySmall,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis
          )
        }
        if (body.isNotEmpty()) {
          MarkdownText(body, modifier = Modifier.fillMaxWidth(), live = true)
        } else {
          Text(
            "The plan text has not arrived yet.",
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.fillMaxWidth()
          )
          rows.forEach { row ->
            Text(
              "  ".repeat(row.level.coerceAtLeast(0)) + row.title,
              modifier = Modifier.fillMaxWidth(),
              maxLines = 2,
              overflow = TextOverflow.Ellipsis
            )
          }
        }
      }
      HorizontalDivider()
      Row(
        modifier = Modifier.fillMaxWidth().padding(12.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp)
      ) {
        Button(onClick = onDismiss) { Text("Close") }
      }
    }
  }
}

@Composable
private fun PlanFetchCard(received: Long, total: Long, incomplete: Boolean, onCancel: () -> Unit, onContinue: () -> Unit) {
  Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
    Text(if (incomplete) PlanIncompleteLabel else "$received / $total")
    if (incomplete) Button(onClick = onContinue) { Text("Continue") }
    else Button(onClick = onCancel) { Text("Cancel") }
  }
}

@Composable
private fun PlanHeading(title: String, path: String) {
  Column(
    modifier = Modifier.fillMaxWidth().padding(bottom = 8.dp),
    verticalArrangement = Arrangement.spacedBy(4.dp)
  ) {
    if (title.isNotEmpty()) Text(title, style = MaterialTheme.typography.titleLarge)
    if (path.isNotEmpty()) Text(path, style = MaterialTheme.typography.bodySmall)
  }
}

@Composable
@OptIn(ExperimentalFoundationApi::class)
private fun PlanRowLine(
  title: String,
  status: String,
  actionable: Boolean,
  level: Int,
  selected: Boolean,
  onSelect: () -> Unit,
  onLongPress: () -> Unit
) {
  val marker = planMarker(status, actionable)
  Row(
    modifier = Modifier
      .fillMaxWidth()
      .combinedClickable(onClick = onSelect, onLongClick = onLongPress)
      .padding(start = (level * 12).dp, end = 6.dp, top = 6.dp, bottom = 6.dp),
    verticalAlignment = Alignment.CenterVertically,
    horizontalArrangement = Arrangement.spacedBy(6.dp)
  ) {
    Text(
      title,
      modifier = Modifier.weight(1f),
      color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
      fontWeight = if (actionable) FontWeight.Normal else FontWeight.Bold,
      maxLines = 1,
      overflow = TextOverflow.Ellipsis
    )
    if (marker != null) PlanStatusTag(marker)
  }
}

@Composable
private fun PlanStatusTag(marker: PlanMarker) {
  Text(
    marker.caption,
    modifier = Modifier
      .background(Color(marker.fill), PlanTagShape)
      .border(1.dp, Color(marker.border), PlanTagShape)
      .padding(horizontal = 6.dp, vertical = 2.dp),
    color = Color(marker.ink),
    fontSize = 11.sp,
    lineHeight = 13.sp,
    fontWeight = FontWeight.Normal,
    maxLines = 1,
    softWrap = false
  )
}
