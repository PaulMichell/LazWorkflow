package computing.michell.monitor.ui

/* Conversation transcript. The extent is virtual; recent bodies fill first.
   Styles follow the desktop bubbles. Finger scrolling has no thumb. Send
   jumps to the head and shows the prompt before the desktop has it.
   (c) 2026 Michell Computing. */

import android.Manifest
import android.app.Activity
import android.graphics.Bitmap
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedIconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.key
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import computing.michell.monitor.R
import computing.michell.monitor.ui.model.LinkPhase
import computing.michell.monitor.ui.model.MonitorUi
import computing.michell.monitor.ui.model.NotDeliveredRetry
import computing.michell.monitor.ui.model.PendingPromptMark
import computing.michell.monitor.ui.model.PromptDelivery
import computing.michell.monitor.ui.model.OfflineReviewBanner
import computing.michell.monitor.ui.model.WireBlock
import computing.michell.monitor.ui.model.WireImage
import computing.michell.monitor.ui.model.WireTurn
import computing.michell.monitor.ui.model.actionCaption
import computing.michell.monitor.ui.model.heldPromptActivity
import computing.michell.monitor.ui.model.ideLinkLive
import computing.michell.monitor.ui.model.newConversationEnabled
import computing.michell.monitor.ui.model.runtimeCaption
import computing.michell.monitor.ui.model.sendActionEnabled
import computing.michell.monitor.ui.model.statusConnectionLabel
import computing.michell.monitor.dictation.DictationListeningMessage
import computing.michell.monitor.dictation.DictationPhase
import computing.michell.monitor.dictation.DictationState
import computing.michell.monitor.dictation.DictationUnavailableMessage

import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch

private val UserFill = Color(0xFFE5F8EF)
private val UserEdge = Color(0xFFC5E4D5)
private val PendingFill = Color(0xFFFFF2D4)
private val PendingEdge = Color(0xFFE1B863)
private val FailedFill = Color(0xFFFDE8E7)
private val FailedEdge = Color(0xFFDEA4A0)
private val AnswerFill = Color(0xFFF7F7F7)
private val AnswerEdge = Color(0xFFE4E4E4)
private val ToolFill = Color(0xFFF4F4F4)
private val FailedTitle = Color(0xFF800000)
private val QuietText = Color(0xFF666666)
private val Bubble = RoundedCornerShape(12.dp)
private val ChipShape = RoundedCornerShape(16.dp)

val ModeChoices = listOf(
  "chat" to "Chat",
  "inspect" to "Inspect",
  "document" to "Document",
  "plan" to "Plan",
  "build" to "Build"
)

fun modeCaption(mode: String): String {
  val known = ModeChoices.firstOrNull { it.first == mode }?.second
  if (known != null) return known
  return mode.replaceFirstChar { if (it.isLowerCase()) it.uppercase() else it.toString() }
}

@Composable
fun ConversationScreen(
  ui: MonitorUi,
  phase: LinkPhase,
  bitmaps: Map<String, Bitmap>,
  onPrompt: (String, Int, Int) -> Unit,
  onSend: () -> Unit,
  onStop: () -> Unit,
  onNew: () -> Unit,
  onReading: (ReadingDemand) -> Unit,
  onViewWidth: (Int) -> Unit,
  dictation: DictationState,
  onDictateOn: (Int, Int, Boolean) -> Unit,
  onDictateOff: () -> Unit,
  permissionRequest: Boolean,
  onPermissionResult: (Boolean) -> Unit,
  onPermissionConsumed: () -> Unit,
  onRetry: () -> Unit = {},
  stored: BoardContent? = null,
  onEditPending: (String) -> Unit = {},
  onDeletePending: (String) -> Unit = {},
  connectionCaption: String = ""
) {
  val shown = shownConversation(ui, stored ?: BoardContent())
  val activity = LocalContext.current as? Activity
  val permissionLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
    onPermissionResult(granted)
  }
  LaunchedEffect(permissionRequest) {
    if (!permissionRequest) return@LaunchedEffect
    permissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
    onPermissionConsumed()
  }
  val promptValue = promptFieldValue(ui.draft, dictation.selectionStart, dictation.selectionEnd)
  val failedPrompt = ui.pendingPrompts.lastOrNull { it.retryable }
  val retry = retryablePrompt(ui) != null
  Column(modifier = Modifier.fillMaxSize().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
    if (ui.assistantUnavailable && !ui.disconnected) {
      Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
        Text("No Conversation Available on $connectionCaption")
      }
    } else ConversationPane(
      shown, phase, bitmaps, onReading, onViewWidth, onEditPending, onDeletePending,
      Modifier.weight(1f).fillMaxWidth()
    )
    key(ui.pendingEpoch) {
      PromptField(promptValue, ui.disconnected, onPrompt)
    }
    if (ui.banner.isNotEmpty()) Text(ui.banner)
    if (ui.reviewingOffline) {
      Text(OfflineReviewBanner)
    }
    val syncing = linkSyncing(phase, ui.disconnected, ui.catchingUp, ui.pairedElsewhere)
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
      DictateToggle(dictation, promptValue.selection.start, promptValue.selection.end, { start, end ->
        val showRationale = activity?.shouldShowRequestPermissionRationale(Manifest.permission.RECORD_AUDIO) == true
        onDictateOn(start, end, showRationale)
      }, onDictateOff)
      Button(
        onClick = {
          // The field is controlled, but a tap must still submit the text on screen.
          if (promptValue.text != ui.draft) onPrompt(promptValue.text, promptValue.selection.start, promptValue.selection.end)
          if (retry) onRetry() else onSend()
        },
        enabled = commandWired(ui.capabilities, "send", !dictation.sendMustWait &&
          (retry || sendActionEnabled(ui.view, ui.disconnected, phase, ui.planRunning, syncing || ui.sendWhileOffline)))
      ) { Text(if (retry) "Retry" else if (failedPrompt != null) "Send" else actionCaption(ui.view)) }
      // Offline, Stop is offered only for a prompt that has not left the phone; it takes that prompt back.
      Button(
        onClick = onStop,
        enabled = commandWired(ui.capabilities, "stop", !ui.stopPending && ui.view.canStop && (!ui.disconnected || ui.sendWhileOffline))
      ) { Text(if (ui.stopPending) "Stopping…" else "Stop") }
      if ("new_conversation" in ui.capabilities)
        Button(onClick = onNew, enabled = newConversationEnabled(ui.view, ui.disconnected, phase, ui.planRunning, syncing)) { Text("New") }
    }
  }
}

fun promptFieldValue(draft: String, selectionStart: Int, selectionEnd: Int): TextFieldValue {
  val length = draft.length
  return TextFieldValue(draft, TextRange(selectionStart.coerceIn(0, length), selectionEnd.coerceIn(0, length)))
}

fun promptActivityRight(activity: String, listening: Boolean, statusMessage: String): String {
  if (listening) return DictationListeningMessage
  if (statusMessage.isEmpty()) return activity
  if (statusMessage == DictationUnavailableMessage && activity != "Ready") return activity
  return statusMessage
}

@Composable
private fun ConversationPane(
  ui: MonitorUi,
  phase: LinkPhase,
  bitmaps: Map<String, Bitmap>,
  onReading: (ReadingDemand) -> Unit,
  onViewWidth: (Int) -> Unit,
  onEditPending: (String) -> Unit,
  onDeletePending: (String) -> Unit,
  modifier: Modifier
) {
  val showLive = ui.view.sending || ui.view.busy || ui.view.planRunning || ui.planRunning || ui.live != null
  val rows = remember(ui.turns, ui.live, showLive, ui.showThinking, ui.showTools) {
    conversationRows(ui.turns, ui.live, showLive, ui.showThinking, ui.showTools)
  }
  val listState = rememberLazyListState()
  // Saveable, so a screen rebuilt on the way back from the background keeps the reader's place instead of jumping.
  var followHead by rememberSaveable { mutableStateOf(true) }
  val programmatic = remember { mutableStateOf(false) }
  val reportReading = rememberUpdatedState(onReading)
  DisposableEffect(Unit) {
    onDispose { reportReading.value(readingDemand(true, emptySet(), 0, 0)) }
  }
  var anchorKey by rememberSaveable { mutableStateOf("") }
  var anchorOffset by rememberSaveable { mutableStateOf(0) }
  // The furthest row read while away from the head, and its length then. What follows it is the chip's count.
  var seenKey by rememberSaveable { mutableStateOf("") }
  var seenLength by rememberSaveable { mutableStateOf(0) }
  val pendingMarks = visiblePendingMarks(ui)
  val headIndex = rows.size + pendingMarks.size - 1
  LaunchedEffect(ui.pendingEpoch) {
    if (ui.pendingEpoch <= 0) return@LaunchedEffect
    // The user's own prompt brings the reader to the head at once, wherever they had scrolled.
    followHead = true
    if (headIndex < 0) return@LaunchedEffect
    programmatic.value = true
    try {
      listState.scrollToTail(headIndex)
    } finally {
      programmatic.value = false
    }
  }
  LaunchedEffect(listState) {
    snapshotFlow { listState.isScrollInProgress to listState.canScrollForward }
      .collect { (scrolling, more) ->
        followHead = followAfterMotion(followHead, scrolling, !more, programmatic.value)
      }
  }
  val tail = liveTailToken(rows, ui.pendingPrompt)
  LaunchedEffect(ui.desktopPoint) {
    if (ui.desktopPoint <= 0 || headIndex < 0) return@LaunchedEffect
    followHead = true
    programmatic.value = true
    try {
      listState.scrollToTail(headIndex)
    } finally {
      programmatic.value = false
    }
  }
  LaunchedEffect(tail, followHead) {
    if (!followHead || headIndex < 0) return@LaunchedEffect
    programmatic.value = true
    try {
      // Pin the end of the growing block using its measured height.
      listState.scrollToTail(headIndex)
    } finally {
      programmatic.value = false
    }
  }
  LaunchedEffect(rows, followHead) {
    if (followHead || anchorKey.isEmpty()) return@LaunchedEffect
    val place = retainedAnchor(rows, anchorKey, anchorOffset) ?: return@LaunchedEffect
    if (listState.firstVisibleItemIndex == place.first && listState.firstVisibleItemScrollOffset == place.second) return@LaunchedEffect
    programmatic.value = true
    try {
      listState.scrollToItem(place.first, place.second)
    } finally {
      programmatic.value = false
    }
  }
  LaunchedEffect(followHead, rows.isEmpty()) {
    if (followHead) {
      seenKey = ""
      seenLength = 0
      return@LaunchedEffect
    }
    // Leaving the head, the reader had seen everything to the last row. A restored marker is kept.
    if (seenKey.isNotEmpty()) return@LaunchedEffect
    val last = rows.lastOrNull() ?: return@LaunchedEffect
    seenKey = last.key
    seenLength = last.block?.body.orEmpty().length
  }
  LaunchedEffect(listState, rows, followHead) {
    snapshotFlow {
      val info = listState.layoutInfo
      val first = info.visibleItemsInfo.firstOrNull()
      info.visibleItemsInfo.map { item -> item.index } to (first?.index to (first?.offset ?: 0))
    }.collect { (indices, anchor) ->
      val firstIndex = anchor.first
      val firstRow = if (firstIndex == null) null else rows.getOrNull(firstIndex)
      if (!followHead && firstRow != null) {
        anchorKey = firstRow.key
        anchorOffset = anchor.second
        val lastVisible = indices.filter { index -> index < rows.size }.maxOrNull() ?: -1
        val seen = seenAfterScroll(rows, seenKey, seenLength, lastVisible)
        seenKey = seen.first
        seenLength = seen.second
      }
      val visibleRows = indices.mapNotNull(rows::getOrNull)
      val visible = visibleRows.map { it.turnIndex }.filter { it >= 0 }.toSet()
      val visibleImages = visibleRows.flatMap { row -> row.block?.images.orEmpty().map { it.id } }
        .filter { it.isNotEmpty() }.distinct()
      val place = retainedAnchor(rows, anchorKey, anchorOffset)
      reportReading.value(readingDemand(
        followHead, visible, place?.first ?: firstIndex ?: 0, place?.second ?: anchor.second
      ).copy(visibleImageIds = visibleImages))
    }
  }
  val below = remember(rows, followHead, seenKey, seenLength) {
    if (followHead) NewBelow(0, false) else newBelow(rows, seenKey, seenLength)
  }
  Box(modifier.fillMaxHeight()) {
    LazyColumn(
      state = listState,
      modifier = Modifier.fillMaxSize().onSizeChanged { size ->
        if (size.width > 0) onViewWidth(size.width)
      },
      verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
      items(rows, key = { row -> row.key }) { row ->
        if (row.block != null) {
          RoleBlock(
            row.block,
            bitmaps,
            ui.imageReasons,
            ui.hostGeneration,
            foldBlockKey(ui.conversationGeneration, row.turnId, row.block.blockId, 0),
            !ui.disconnected,
            ui.showThinking
          )
        }
      }
      pendingMarks.forEachIndexed { index, mark ->
        item(key = "pending:" + mark.id.ifEmpty { index.toString() }) {
          Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            val pending = WireBlock(
              "user", "pending", "", "", "", mark.text, false, true, 0, emptyList()
            )
            val (fill, edge) = when (mark.delivery) {
              PromptDelivery.Received, PromptDelivery.Running -> UserFill to UserEdge
              PromptDelivery.Failed -> FailedFill to FailedEdge
              else -> PendingFill to PendingEdge
            }
            val caption = if (index == pendingMarks.lastIndex) promptDeliveryCaption(mark) else ""
            BubbleBlock(pending, ui.hostGeneration, fill, edge, Alignment.End, 0.85f, bitmaps, ui.imageReasons, false, caption)
            if (mark.id.isNotEmpty() && (mark.editable || mark.dismissable)) {
              Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (mark.editable) TextButton(onClick = { onEditPending(mark.id) }) { Text("Edit") }
                TextButton(onClick = { onDeletePending(mark.id) }) { Text("Delete") }
              }
            }
          }
        }
      }
    }
    // Away from the head the reader keeps their place. New text is announced, not scrolled to.
    if (below.shown) {
      NewTextChip(newBelowLabel(below), Modifier.align(Alignment.BottomCenter).padding(bottom = 8.dp)) {
        // The tail effect scrolls to the head, and the seen marker clears.
        followHead = true
      }
    }
  }
}

@Composable
private fun NewTextChip(label: String, modifier: Modifier, onClick: () -> Unit) {
  Surface(
    modifier = modifier.clip(ChipShape).clickable(onClickLabel = "Go to the newest text", onClick = onClick),
    shape = ChipShape,
    color = MaterialTheme.colorScheme.primaryContainer,
    contentColor = MaterialTheme.colorScheme.onPrimaryContainer,
    shadowElevation = 3.dp
  ) {
    Text(
      "$label ↓",
      style = MaterialTheme.typography.labelLarge,
      maxLines = 1,
      modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp)
    )
  }
}

/** A huge scroll offset makes LazyColumn measure the intervening transcript on the UI thread. */
private suspend fun LazyListState.scrollToTail(index: Int) {
  scrollToItem(index)
  val layout = layoutInfo
  val last = layout.visibleItemsInfo.lastOrNull { it.index == index } ?: return
  val overflow = (last.offset + last.size - layout.viewportEndOffset).coerceAtLeast(0)
  if (overflow > 0) scrollBy(overflow.toFloat())
}

private fun slotKey(slot: VirtualSlot): String = "${slot.turnIndex}:${slot.live}"

private fun prefixHeight(slots: List<VirtualSlot>, measured: Map<String, Int>, key: String): Int {
  var top = 0
  for (slot in slots) {
    val id = slotKey(slot)
    if (id == key) return top
    top += measured[id] ?: 0
  }
  return top
}

private fun bodyFor(ui: MonitorUi, slot: VirtualSlot): WireTurn? {
  val stored = ui.history[slot.turnIndex]
  val live = if (slot.live) ui.live else null
  if (live != null && shownBlocks(live, ui.showThinking, ui.showTools).isNotEmpty()) return live
  if (stored != null) return stored
  return live
}

@Composable
private fun SlotBody(
  slot: VirtualSlot,
  turn: WireTurn?,
  hostGeneration: Int,
  conversationGeneration: Int,
  showThinking: Boolean,
  showTools: Boolean,
  bitmaps: Map<String, Bitmap>,
  reasons: Map<String, String>,
  fetchImages: Boolean
) {
  val assembled = displayBlocks(turn)
  val shown = assembled.withIndex().filter { (_, block) -> blockShown(block, showThinking, showTools) }
  if (shown.isEmpty()) {
    Text(slot.label, color = QuietText, maxLines = 2, overflow = TextOverflow.Ellipsis)
    return
  }
  val turnId = turn?.id.orEmpty()
  Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
    shown.forEach { (index, block) ->
      val foldKey = foldBlockKey(conversationGeneration, turnId, block.blockId, index)
      key(foldKey) {
        RoleBlock(block, bitmaps, reasons, hostGeneration, foldKey, fetchImages, showThinking)
      }
    }
  }
}

/** Expansion identity. Title and body are not part of it. An empty block id uses the assembled index. */
fun foldBlockKey(conversationGeneration: Int, turnId: String, blockId: String, blockIndex: Int): String {
  val identity = if (blockId.isNotEmpty()) "id\u0000$blockId" else "index\u0000$blockIndex"
  return "$conversationGeneration\u0000$turnId\u0000$identity"
}

const val CreditUsageUnknown = "Plan usage has not been reported for this connection yet."

/** Same body as the desktop Credits click. An empty pair is the not-reported sentence. */
/** Grok Build's credit bar. Do not rewrite it to "N% used". */
fun usageBarText(caption: String): String = caption.trim()

/** A chip that cannot fit "Credits used: 25%" keeps the percent. Other captions stay as they are. */
fun usageChipFallback(caption: String): String {
  val text = caption.trim()
  val marker = "Credits used:"
  if (!text.startsWith(marker)) return text
  val percent = text.substringAfterLast(' ').trim()
  return if (percent.endsWith("%")) "…$percent" else text
}

fun creditUsageBody(caption: String, hint: String): String {
  var body = caption
  if (hint.isNotEmpty()) {
    if (body.isNotEmpty()) body += "\n\n"
    body += hint
  }
  if (body.trim().isEmpty()) return CreditUsageUnknown
  return body
}

@Composable
fun CreditUsagePopup(model: String, body: String, onDismiss: () -> Unit) {
  Dialog(onDismissRequest = onDismiss) {
    Surface(modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(16.dp)) {
      Column(
        modifier = Modifier.padding(20.dp).heightIn(max = 420.dp).verticalScroll(rememberScrollState()),
        verticalArrangement = Arrangement.spacedBy(12.dp),
        horizontalAlignment = Alignment.CenterHorizontally
      ) {
        Text("Credits", style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
        if (model.isNotEmpty()) {
          Text(
            model,
            color = QuietText,
            textAlign = TextAlign.Center,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            style = MaterialTheme.typography.bodyMedium
          )
        }
        Text(body, modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.Center)
        TextButton(onClick = onDismiss) { Text("OK") }
      }
    }
  }
}

@Composable
fun ActivityStatus(
  ui: MonitorUi,
  phase: LinkPhase,
  listening: Boolean,
  statusMessage: String,
  planTab: Boolean,
  modifier: Modifier = Modifier
) {
  var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
  var usageOpen by remember { mutableStateOf(false) }
  val pending = ui.pendingPrompt.isNotEmpty() && !promptShown(ui, ui.pendingPrompt)
  val linkLive = ideLinkLive(ui.disconnected, phase)
  // The pulse start is fixed. The one-second tick moves the clock without a new pulse.
  val ticking = screenClockRunning(ui) && linkLive
  LaunchedEffect(ticking) {
    if (!ticking) return@LaunchedEffect
    while (true) {
      now = System.currentTimeMillis()
      delay(1000)
    }
  }
  val model = runtimeCaption(ui.view.model)
  val activity = screenActivity(ui, phase, now, pending)
  val planActivity = if (planTab && linkLive) planTabActivity(ui, now) else ""
  val right = when {
    planActivity.isNotEmpty() -> planActivity
    linkLive -> promptActivityRight(activity, listening, statusMessage)
    else -> heldPromptActivity(pending, phase)
  }
  val statusStyle = MaterialTheme.typography.bodySmall
  val chip = monitorChip(ui.linkKind, ui.statusBusy, ui.openBehind || ui.gapFetchOpen)
  val connectionText = statusConnectionLabel(chip.label, ui.banner)
  val usageFigure = usageBarText(ui.view.usageCaption)
  val centreText = usageFigure.ifEmpty { model }
  var chipText by remember(centreText) { mutableStateOf(centreText) }
  // The link is plain on the left. The allowance figure replaces the model while a read exists.
  // A touch still opens the longer credit report. Progress stays right.
  Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
    Text(
      connectionText,
      modifier = Modifier.weight(1f),
      color = QuietText,
      maxLines = 1,
      overflow = TextOverflow.Ellipsis,
      style = statusStyle
    )
    Box(
      Modifier
        .weight(1f)
        .clickable(
          enabled = centreText.isNotEmpty(),
          onClickLabel = "Show credit usage"
        ) { usageOpen = true },
      contentAlignment = Alignment.Center
    ) {
      if (centreText.isNotEmpty()) {
        Text(
          chipText,
          color = QuietText,
          maxLines = 1,
          overflow = TextOverflow.Ellipsis,
          textAlign = TextAlign.Center,
          style = statusStyle,
          onTextLayout = { result ->
            if (result.hasVisualOverflow && chipText == centreText) {
              val shorter = usageChipFallback(centreText)
              if (shorter != chipText) chipText = shorter
            }
          },
          modifier = Modifier
            .clip(RoundedCornerShape(12.dp))
            .background(MaterialTheme.colorScheme.surfaceVariant)
            .padding(horizontal = 8.dp, vertical = 2.dp)
        )
      }
    }
    Text(
      right,
      color = QuietText,
      maxLines = 1,
      overflow = TextOverflow.Ellipsis,
      textAlign = TextAlign.End,
      style = statusStyle,
      // Equal weights on all three keep the centre box centred on the bar, plan run or not.
      modifier = Modifier.weight(1f)
    )
  }
  if (usageOpen && centreText.isNotEmpty()) {
    CreditUsagePopup(model, creditUsageBody(ui.view.usageCaption, ui.view.usageHint)) {
      usageOpen = false
    }
  }
}

@Composable
private fun PromptField(value: TextFieldValue, disconnected: Boolean, onPrompt: (String, Int, Int) -> Unit) {
  OutlinedTextField(
    value = value,
    onValueChange = { next -> onPrompt(next.text, next.selection.start, next.selection.end) },
    modifier = Modifier.fillMaxWidth(),
    enabled = promptFieldEnabled(disconnected),
    label = { Text("Prompt") }
  )
}

fun retryablePrompt(ui: MonitorUi): PendingPromptMark? =
  if (ui.draft.isBlank()) ui.pendingPrompts.lastOrNull { it.retryable } else null

internal fun promptDeliveryCaption(mark: PendingPromptMark): String {
  if (!mark.showStatus || mark.delivery == PromptDelivery.Running) return ""
  return if (mark.error.isEmpty()) mark.delivery.caption else "${mark.delivery.caption} · ${mark.error}"
}

/** The queue when the screen has one, otherwise the single pending prompt the older pages set. */
fun visiblePendingMarks(ui: MonitorUi): List<PendingPromptMark> {
  if (ui.pendingPrompts.isNotEmpty()) return ui.pendingPrompts
  if (ui.pendingPrompt.isNotEmpty() && !promptShown(ui, ui.pendingPrompt)) {
    return listOf(PendingPromptMark(ui.pendingCommandId, ui.pendingPrompt, false))
  }
  return emptyList()
}

@Composable
private fun DictateToggle(
  dictation: DictationState,
  selectionStart: Int,
  selectionEnd: Int,
  onStart: (Int, Int) -> Unit,
  onStop: () -> Unit
) {
  val listening = dictation.listening
  val available = dictation.available && dictation.statusMessage != DictationUnavailableMessage
  val description = when {
    listening -> "Stop dictation"
    !available -> DictationUnavailableMessage
    else -> "Dictate prompt"
  }
  val tint = when {
    !available -> MaterialTheme.colorScheme.onSurface.copy(alpha = 0.38f)
    listening -> MaterialTheme.colorScheme.onPrimary
    else -> MaterialTheme.colorScheme.primary
  }
  if (listening) {
    FilledIconButton(
      onClick = onStop,
      colors = IconButtonDefaults.filledIconButtonColors(
        containerColor = MaterialTheme.colorScheme.primary,
        contentColor = MaterialTheme.colorScheme.onPrimary
      )
    ) {
      Icon(painterResource(R.drawable.ic_dictate), contentDescription = description, tint = tint)
    }
  } else {
    OutlinedIconButton(
      onClick = {
        if (dictation.phase == DictationPhase.Idle) onStart(selectionStart, selectionEnd)
      },
      enabled = available,
      colors = IconButtonDefaults.outlinedIconButtonColors(contentColor = MaterialTheme.colorScheme.primary)
    ) {
      Icon(painterResource(R.drawable.ic_dictate), contentDescription = description, tint = tint)
    }
  }
}

@Composable
private fun RoleBlock(
  block: WireBlock,
  bitmaps: Map<String, Bitmap>,
  reasons: Map<String, String>,
  hostGeneration: Int,
  foldKey: String,
  fetchImages: Boolean,
  showThinking: Boolean
) {
  Column {
    if (block.deferred) Text(NotCurrentLabel, color = QuietText)
    when (displayKind(block)) {
    "user", "steer" -> BubbleBlock(block, hostGeneration, UserFill, UserEdge, Alignment.End, 0.85f, bitmaps, reasons, fetchImages)
    "answer" -> BubbleBlock(block, hostGeneration, AnswerFill, AnswerEdge, Alignment.Start, 0.95f, bitmaps, reasons, fetchImages)
    "thinking" -> ThinkingCard(foldKey, block, showThinking)
    "tool", "subagent" -> ToolCard(foldKey, block, bitmaps, reasons, hostGeneration, fetchImages)
    "note" -> NoteBlock(block, hostGeneration, bitmaps, reasons, fetchImages)
    "worked" -> CaptionBlock(block, hostGeneration, bitmaps, reasons, QuietText, true, fetchImages)
    else -> {
      val caption = block.body.ifEmpty { block.title }
      if (rendersMarkdown(displayKind(block))) MarkdownText(caption) else Text(caption)
    }
    }
  }
}

@Composable
private fun NoteBlock(
  block: WireBlock,
  hostGeneration: Int,
  bitmaps: Map<String, Bitmap>,
  reasons: Map<String, String>,
  fetchImages: Boolean
) {
  Column(Modifier.padding(horizontal = 4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
    Text(
      noteCardTitle(block.title),
      color = if (block.ok) Color.Unspecified else FailedTitle,
      fontWeight = FontWeight.Bold
    )
    if (block.body.isNotEmpty()) MarkdownText(block.body)
    block.images.forEach { image -> ImageTile(image, hostGeneration, bitmaps, reasons, fetchImages) }
  }
}

@Composable
private fun CaptionBlock(
  block: WireBlock,
  hostGeneration: Int,
  bitmaps: Map<String, Bitmap>,
  reasons: Map<String, String>,
  color: Color,
  italic: Boolean,
  fetchImages: Boolean
) {
  Column(Modifier.padding(horizontal = 4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
    val caption = block.body.ifEmpty { block.title }
    if (caption.isNotEmpty()) MarkdownText(caption, color = color, italic = italic)
    block.images.forEach { image -> ImageTile(image, hostGeneration, bitmaps, reasons, fetchImages) }
  }
}

@Composable
private fun BubbleBlock(
  block: WireBlock,
  hostGeneration: Int,
  fill: Color,
  edge: Color,
  align: Alignment.Horizontal,
  widthFraction: Float,
  bitmaps: Map<String, Bitmap>,
  reasons: Map<String, String>,
  fetchImages: Boolean,
  status: String = ""
) {
  Column(modifier = Modifier.fillMaxWidth(), horizontalAlignment = align) {
    Column(
      modifier = Modifier
        .fillMaxWidth(widthFraction)
        .clip(Bubble)
        .background(fill)
        .border(1.dp, edge, Bubble)
        .padding(12.dp),
      verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
      val title = when (displayKind(block)) {
        "user", "steer" -> block.title.ifBlank { "User" }
        else -> block.title
      }
      if (title.isNotEmpty()) Text(title, fontWeight = FontWeight.Bold)
      if (block.body.isNotEmpty()) MarkdownText(block.body, live = block.running)
      block.images.forEach { image -> ImageTile(image, hostGeneration, bitmaps, reasons, fetchImages) }
      if (status.isNotEmpty()) Text(status, color = QuietText, style = MaterialTheme.typography.bodySmall)
    }
  }
}

@Composable
private fun ThinkingCard(foldKey: String, block: WireBlock, showThinking: Boolean) {
  var open by remember(foldKey) { mutableStateOf(cardStartsOpen("thinking", showThinking)) }
  val body = thinkingDisplayBody(block.body)
  Column(Modifier.fillMaxWidth().clickable { open = !open }.padding(horizontal = 4.dp)) {
    Text(
      (if (open) "▾ " else "▸ ") + thinkingCardTitle(block.title, block.running, block.durationMs),
      style = thinkingHeaderStyle()
    )
    if (open && body.isNotEmpty()) MarkdownText(body, live = block.running)
    val footer = thoughtFooter(block.running, block.durationMs)
    if (open && footer.isNotEmpty()) {
      Text(
        footer,
        color = QuietText,
        fontStyle = FontStyle.Italic,
        style = tightTranscriptStyle(),
        modifier = Modifier.padding(top = 2.dp)
      )
    }
  }
}

@Composable
private fun ToolCard(
  foldKey: String,
  block: WireBlock,
  bitmaps: Map<String, Bitmap>,
  reasons: Map<String, String>,
  hostGeneration: Int,
  fetchImages: Boolean
) {
  var open by remember(foldKey) { mutableStateOf(false) }
  Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
    Text(
      (if (open) "▾ " else "▸ ") + toolCardCaption(block),
      color = if (block.ok) Color.Unspecified else FailedTitle,
      fontWeight = FontWeight.Bold,
      modifier = Modifier
        .fillMaxWidth()
        .clip(RoundedCornerShape(4.dp))
        .background(ToolFill)
        .clickable { open = !open }
        .padding(horizontal = 8.dp, vertical = 6.dp)
    )
    block.images.forEach { image -> ImageTile(image, hostGeneration, bitmaps, reasons, fetchImages) }
    if (open && block.body.isNotEmpty()) {
      val bodyModifier = Modifier.padding(horizontal = 8.dp)
      if (displayKind(block) == "subagent") MarkdownText(block.body, modifier = bodyModifier)
      else Text(block.body, modifier = bodyModifier)
    }
  }
}

@Composable
private fun ImageTile(
  image: WireImage,
  hostGeneration: Int,
  bitmaps: Map<String, Bitmap>,
  reasons: Map<String, String>,
  fetchImages: Boolean
) {
  val bitmap = findCachedBitmap(bitmaps, hostGeneration, image.id)
  val label = imageTileLabel(bitmap != null, reasons[image.id], image.missing, fetchImages)
  if (bitmap != null) Image(bitmap.asImageBitmap(), contentDescription = image.name)
  else if (label.isNotEmpty()) Text(label)
}

fun findCachedBitmap(bitmaps: Map<String, Bitmap>, hostGeneration: Int, imageId: String): Bitmap? {
  val prefix = imageCachePrefix(hostGeneration, imageId)
  var found: Bitmap? = null
  for ((key, bitmap) in bitmaps) {
    if (key.startsWith(prefix)) found = bitmap
  }
  return found
}
