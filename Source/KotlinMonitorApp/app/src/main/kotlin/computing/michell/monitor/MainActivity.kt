package computing.michell.monitor

/* Monitor phone shell (c) 2026 Michell Computing. */

import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import android.view.MotionEvent
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.absoluteOffset
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.toSize
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DrawerState
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalDrawerSheet
import androidx.compose.material3.ModalNavigationDrawer
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Tab
import androidx.compose.material3.TabRow
import androidx.compose.material3.TabRowDefaults
import androidx.compose.material3.TabRowDefaults.tabIndicatorOffset
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberDrawerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import computing.michell.monitor.ui.model.LinkPhase
import computing.michell.monitor.ui.model.PlanInlineBytes
import computing.michell.monitor.ui.model.PlanRow
import computing.michell.monitor.ui.model.statusNotice
import computing.michell.monitor.ui.ActivityStatus
import computing.michell.monitor.ui.AppMenu
import computing.michell.monitor.ui.AppTab
import computing.michell.monitor.ui.MenuSheetWidth
import computing.michell.monitor.ui.menuEdgeSwipeEnabled
import computing.michell.monitor.ui.menuEdgeSwipeToOpen
import computing.michell.monitor.ui.menuFlyoutConsumesBack
import computing.michell.monitor.ui.ApprovalSheet
import computing.michell.monitor.ui.SaveQuestionDialog
import computing.michell.monitor.ui.CachedListDialog
import computing.michell.monitor.ui.ConversationImagePreviewHost
import computing.michell.monitor.ui.ConversationScreen
import computing.michell.monitor.ui.LocalOpenImagePreview
import computing.michell.monitor.ui.menuCurrentCaption
import computing.michell.monitor.ui.MainTabs
import computing.michell.monitor.ui.MonitorViewModel
import computing.michell.monitor.ui.PlanPreviewPanel
import computing.michell.monitor.ui.PlanScreen
import computing.michell.monitor.ui.planLoaded
import computing.michell.monitor.ui.planSectionCaption
import computing.michell.monitor.ui.planSectionExcerpt
import computing.michell.monitor.ui.planSectionNotice
import computing.michell.monitor.ui.SettingsScreen
import computing.michell.monitor.ui.pageForTab
import computing.michell.monitor.ui.tabAfterSwipe
import computing.michell.monitor.ui.tabCaption
import computing.michell.monitor.ui.tabForPage
import computing.michell.monitor.net.LagFigures
import kotlin.math.roundToInt
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private val MonitorTeal = Color(0xFF006C4C)
private val MonitorQuiet = Color(0xFF666666)


class MainActivity : ComponentActivity() {
  private val model: MonitorViewModel by viewModels()
  private var screenWakeRegistered = false
  private val screenWake = object : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
      when (intent.action) {
        Intent.ACTION_SCREEN_OFF -> model.noteScreenOff(false)
        Intent.ACTION_SCREEN_ON, Intent.ACTION_USER_PRESENT -> model.noteScreenOn()
      }
    }
  }

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    registerScreenWake()
    if (savedInstanceState == null) openFromNotice(intent)
    setContent {
      MaterialTheme {
        MonitorShell(model)
      }
    }
  }

  override fun onDestroy() {
    unregisterScreenWake()
    super.onDestroy()
  }

  override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    setIntent(intent)
    openFromNotice(intent)
  }

  /** A tap on the approval heads-up opens the sheet once. The extra is consumed so a rotation does not reopen it. */
  private fun openFromNotice(intent: Intent?) {
    if (intent?.getBooleanExtra(MonitorWatchService.ExtraOpenApproval, false) != true) return
    intent.removeExtra(MonitorWatchService.ExtraOpenApproval)
    model.openApproval()
  }

  override fun onStart() {
    super.onStart()
    model.enterForeground()
  }

  override fun onResume() {
    super.onResume()
    // A screen that only paused, or a wake that was missed in onStart, still reconnects.
    model.enterForeground()
  }

  override fun onStop() {
    if (!isChangingConfigurations) {
      model.leaveDictation()
      model.leaveForeground()
    }
    super.onStop()
  }

  /** Screen on and unlock are delivered even when the activity never left the resumed state. */
  private fun registerScreenWake() {
    if (screenWakeRegistered) return
    val filter = IntentFilter().apply {
      addAction(Intent.ACTION_SCREEN_OFF)
      addAction(Intent.ACTION_SCREEN_ON)
      addAction(Intent.ACTION_USER_PRESENT)
    }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
      registerReceiver(screenWake, filter, RECEIVER_NOT_EXPORTED)
    } else {
      @Suppress("UnspecifiedRegisterReceiverFlag")
      registerReceiver(screenWake, filter)
    }
    screenWakeRegistered = true
  }

  private fun unregisterScreenWake() {
    if (!screenWakeRegistered) return
    unregisterReceiver(screenWake)
    screenWakeRegistered = false
  }

  /** Every finger-down is use. After a quiet spell it is what brings an offline link back. The touch still goes on. */
  override fun dispatchTouchEvent(event: MotionEvent): Boolean {
    if (event.actionMasked == MotionEvent.ACTION_DOWN) model.noteUserActivity()
    return super.dispatchTouchEvent(event)
  }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MonitorShell(model: MonitorViewModel) {
  val ui by model.ui.collectAsState()
  val tab by model.tab.collectAsState()
  val dictation by model.dictation.collectAsState()
  val permissionRequest by model.dictationPermissionRequest.collectAsState()
  val link by model.link.collectAsState()
  val incidentRing by model.incidentRingText.collectAsState()
  val bitmaps by model.bitmaps.collectAsState()
  val connections by model.connections.collectAsState()
  val address by model.pairAddress.collectAsState()
  val port by model.pairPort.collectAsState()
  val pairCode by model.pairCode.collectAsState()
  val pairPin by model.pairPin.collectAsState()
  val pairingActive by model.pairingActive.collectAsState()
  val pairingFeedback by model.pairingFeedback.collectAsState()
  val pairingCertificate by model.pairingCertificate.collectAsState()
  val conversationCap by model.conversationCapText.collectAsState()
  val imageBudget by model.imageBudgetText.collectAsState()
  val lagOverlay by model.lagOverlay.collectAsState()
  val showSettings = ui.settingsOpen
  val context = LocalContext.current
  val statusNoticeText = statusNotice(ui.banner)
  val holdNotice by model.holdNotice.collectAsState()
  // A missing window or a rejected sign-in is a toast. It is not a status chip.
  // A refused screen-off hold is a separate toast, not an authentication failure.
  LaunchedEffect(statusNoticeText) {
    if (statusNoticeText.isNotEmpty()) Toast.makeText(context, statusNoticeText, Toast.LENGTH_LONG).show()
  }
  LaunchedEffect(holdNotice) {
    if (holdNotice.isNotEmpty()) {
      Toast.makeText(context, holdNotice, Toast.LENGTH_LONG).show()
      model.holdNotice.compareAndSet(holdNotice, "")
    }
  }
  val imagePreview by model.imagePreview.collectAsState()
  val previewBitmap by model.previewBitmap.collectAsState()
  ConversationImagePreviewHost(imagePreview, previewBitmap, model::closeImagePreview)
  val offerNewPrompt by model.offerNewPrompt.collectAsState()
  if (offerNewPrompt) {
    AlertDialog(
      onDismissRequest = { model.answerNewPrompt(false) },
      title = { Text("Queued message can no longer be edited") },
      text = { Text("Send this draft as a new message?") },
      confirmButton = {
        TextButton(onClick = { model.answerNewPrompt(true) }) {
          Text("Send as new")
        }
      },
      dismissButton = {
        TextButton(onClick = { model.answerNewPrompt(false) }) {
          Text("Keep draft")
        }
      }
    )
  }
  val cacheListOpen by model.cacheListOpen.collectAsState()
  val stored by model.storedBoard.collectAsState()
  val cacheRows by model.cacheRows.collectAsState()
  val cacheBackToList by model.cacheBackToList.collectAsState()
  val scope = rememberCoroutineScope()
  val pagerState = rememberPagerState(initialPage = pageForTab(tab)) { MainTabs.size }
  val drawerState = rememberDrawerState(DrawerValue.Closed) { next ->
    next != DrawerValue.Open || menuMayOpenDrawer(model.ui.value.approvalOpen)
  }
  var menuFlyout by remember { mutableStateOf<String?>(null) }
  var hostWidthPx by remember { mutableIntStateOf(0) }
  var sheetWidthPx by remember { mutableIntStateOf(0) }
  var planPreviewOpen by remember { mutableStateOf(false) }
  var sectionPreview by remember { mutableStateOf<PlanRow?>(null) }
  // A cancelled swipe never settles on the other page, so dictation and plan refresh stay put.
  LaunchedEffect(ui.planPath) {
    if (!planLoaded(ui.planPath)) {
      planPreviewOpen = false
      sectionPreview = null
    }
  }
  LaunchedEffect(pagerState) {
    snapshotFlow { pagerState.settledPage }.collect { page ->
      val next = tabAfterSwipe(page, model.tab.value)
      if (next != null) model.selectTab(next)
    }
  }
  LaunchedEffect(showSettings) {
    if (showSettings) {
      menuFlyout = null
      closeDrawer(drawerState)
    }
  }
  LaunchedEffect(drawerState.targetValue) {
    if (drawerState.targetValue != DrawerValue.Open) menuFlyout = null
  }
  // One request when the sheet is actually open, the link is live, and a list is still empty.
  LaunchedEffect(drawerState.currentValue) {
    if (drawerState.currentValue == DrawerValue.Open)
      model.requestMenuChoices(link.phase == LinkPhase.Live)
  }
  BackHandler(enabled = showSettings || cacheListOpen || cacheBackToList) {
    when (settingsBackTarget(cacheListOpen, showSettings, cacheBackToList)) {
      SettingsBack.CacheList -> model.closeCachedList()
      SettingsBack.Settings -> model.closeSettings()
      SettingsBack.CacheReturn -> model.showCachedList()
      SettingsBack.None -> {}
    }
  }
  // Later than settings, so an open drawer wins back before settings or the activity finishes.
  BackHandler(enabled = drawerConsumesBack(drawerState.isOpen, drawerState.targetValue == DrawerValue.Open)) {
    menuFlyout = null
    scope.launch { closeDrawer(drawerState) }
  }
  // Later than the drawer, so an open flyout wins back and leaves the headings in place.
  BackHandler(enabled = menuFlyoutConsumesBack(menuFlyout != null)) {
    menuFlyout = null
  }
  val dismissDrawer: () -> Unit = {
    menuFlyout = null
    scope.launch { closeDrawer(drawerState) }
  }
  val shownFlyout = if (drawerState.currentValue == DrawerValue.Open) menuFlyout else null
  Scaffold { padding ->
    val modifier = Modifier.padding(padding).fillMaxSize()
    if (showSettings) {
      Box(modifier) {
        SettingsScreen(
          address, port, pairCode, pairPin, ui.banner, link.phase, ui.disconnected, ui.showThinking, ui.showTools,
          conversationCap, imageBudget, true,
          model::changePairAddress,
          model::changePairPort,
          model::changePairCode,
          model::changePairPin,
          model::connectFromPair,
          model::setShowThinking,
          model::setShowTools,
          model::setConversationCapText,
          model::setImageBudgetText,
          model::showCachedList,
          model::closeSettings,
          link.failureReason,
          incidentRing,
          false,
          model::restartTransient,
          {
            val text = model.copyDiagnostics()
            val clipboard = context.getSystemService(ClipboardManager::class.java)
            clipboard?.setPrimaryClip(ClipData.newPlainText("Monitor diagnostics", text))
            Toast.makeText(context, "Diagnostics copied", Toast.LENGTH_SHORT).show()
          },
          pairingActive = pairingActive,
          pairingFeedback = pairingFeedback,
          pairingCertificate = pairingCertificate,
          onCancelPairing = model::cancelPairing,
          onConfirmCertificate = model::confirmPairCertificate,
          lagOverlay = lagOverlay,
          onLagOverlay = model::setLagOverlay,
          connections = connections.rows,
          connectionName = model.connectionName.collectAsState().value,
          nameFeedback = model.nameFeedback.collectAsState().value,
          onConnection = model::editConnection,
          onName = model::changeConnectionName
        )
      }
    } else {
      Box(modifier.onSizeChanged { hostWidthPx = it.width }) {
        // Overlay, not a pager page. Conversation and Plan both stay underneath.
        ModalNavigationDrawer(
          drawerContent = {
            ModalDrawerSheet(
              modifier = Modifier.width(MenuSheetWidth).onSizeChanged { sheetWidthPx = it.width },
              windowInsets = WindowInsets(0, 0, 0, 0)
            ) {
              AppMenu(
                connections, model::chooseConnection,
                ui, shownFlyout, { menuFlyout = it }, dismissDrawer,
                model::setMode, model::selectPlanPath, model::selectConversation,
                model::setShowThinking, model::setShowTools
              )
            }
          },
          drawerState = drawerState,
          // The pager owns horizontal swipes. Conversation adds its own left-edge opener below.
          gesturesEnabled = false
        ) {
          Column(Modifier.fillMaxSize()) {
            MonitorHeader(
              onMenu = {
                if (menuMayOpenDrawer(ui.approvalOpen)) scope.launch { drawerState.open() }
              },
              onSettings = {
                scope.launch {
                  closeDrawer(drawerState)
                  planPreviewOpen = false
                  sectionPreview = null
                  model.showSettings()
                }
              },
              menuEnabled = menuMayOpenDrawer(ui.approvalOpen)
            )
            var lagBounds by remember { mutableStateOf(Rect.Zero) }
            var lagPosition by rememberSaveable(stateSaver = lagPositionSaver) { mutableStateOf(Offset.Unspecified) }
            val page = Modifier.weight(1f).fillMaxWidth()
            val movable = lagOverlay && !planPreviewOpen && sectionPreview == null
            Box(if (!movable) page else page.dragLagOverlay({ lagBounds }) { lagPosition = it }) {
              Column(Modifier.fillMaxSize()) {
                MonitorTabs(pagerState.currentPage) { item ->
                  planPreviewOpen = false
                  sectionPreview = null
                  model.selectTab(item)
                  scope.launch { pagerState.animateScrollToPage(pageForTab(item)) }
                }
                // The other page stays composed, so a swipe shows the cached plan at once.
                HorizontalPager(
                  state = pagerState,
                  modifier = Modifier.weight(1f).fillMaxWidth(),
                  beyondViewportPageCount = 1,
                  userScrollEnabled = !ui.approvalOpen && !planPreviewOpen && sectionPreview == null
                ) { page ->
                  when (tabForPage(page)) {
                    AppTab.Conversation -> Box(
                      Modifier
                        .fillMaxSize()
                        .then(
                          if (menuEdgeSwipeEnabled(AppTab.Conversation, ui.approvalOpen)) {
                            Modifier.menuEdgeSwipeToOpen {
                              if (menuMayOpenDrawer(model.ui.value.approvalOpen)) scope.launch { drawerState.open() }
                            }
                          } else {
                            Modifier
                          }
                        )
                    ) {
                      CompositionLocalProvider(LocalOpenImagePreview provides model::openImagePreview) {
                        ConversationScreen(
                          ui, link.phase, bitmaps, model::changePrompt, model::sendOrSteer, model::stop, model::newConversation,
                          model::noteReading, model::noteViewWidth,
                          dictation, model::toggleDictationOn, model::toggleDictationOff,
                          permissionRequest, model::dictationPermission, model::consumeDictationPermissionRequest,
                          model::retryUndelivered, stored, model::editPending, model::deletePending,
                          menuCurrentCaption(connections).ifBlank { address }
                        )
                      }
                    }
                    AppTab.Plan -> PlanScreen(
                      ui, model::selectPlan, model::runPlan, model::stopPlan, model::newPlan,
                      onPreview = {
                        planPreviewOpen = true
                        sectionPreview = null
                      },
                      onPreviewSection = { row ->
                        sectionPreview = row
                        planPreviewOpen = false
                      },
                      onClose = model::closePlan,
                      onCancelFetch = model::cancelPlanFetch,
                      onContinueFetch = model::continuePlanFetch
                    )
                  }
                }
              }
              // Above both pages. A plan preview, drawn after it, covers it while open.
              if (lagOverlay) LagOverlay(model::lagFigures, lagPosition, Modifier.matchParentSize()) { lagBounds = it }
              val shownSection = sectionPreview
              val planWindow = remember(shownSection, ui.planPath, ui.planBody, ui.planTotal) {
                if (ui.planTotal > PlanInlineBytes) model.readPlanWindow(shownSection)
                else if (shownSection == null) ui.planBody
                else planSectionExcerpt(ui.planBody, shownSection)
              }
              // Asks once for each preview, reconnection or change of text. A section that is really gone cannot repeat it.
              LaunchedEffect(planPreviewOpen, shownSection, ui.planPath, ui.planBody, ui.disconnected) {
                if ((planPreviewOpen || shownSection != null) && planWindow.isEmpty() && !ui.disconnected) model.fetchPlanText()
              }
              if ((planPreviewOpen || shownSection != null) && planLoaded(ui.planPath) && tabForPage(pagerState.currentPage) == AppTab.Plan) {
                val text = if (shownSection == null) planWindow.ifEmpty { ui.planBody } else planWindow.ifEmpty {
                  planSectionNotice(!ui.disconnected, ui.planBody)
                }
                PlanPreviewPanel(
                  if (shownSection == null) ui.planTitle else planSectionCaption(shownSection),
                  ui.planPath,
                  text,
                  if (shownSection == null) ui.planRows else emptyList(),
                  onDismiss = {
                    planPreviewOpen = false
                    sectionPreview = null
                  },
                  modifier = Modifier.fillMaxSize()
                )
              }
            }
            HorizontalDivider()
            ActivityStatus(
              ui,
              link.phase,
              dictation.listening,
              dictation.statusMessage,
              planTab = tabForPage(pagerState.currentPage) == AppTab.Plan,
              modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp)
            )
          }
        }
        DrawerScrimClose(drawerState, hostWidthPx, sheetWidthPx, dismissDrawer)
      }
    }
  }
  val notice = ui.approval
  if (cacheListOpen) {
    CachedListDialog(cacheRows, model::openCachedRow, model::pinCached, model::deleteCached, model::closeCachedList)
  }
  if (!showSettings && ui.approvalOpen && notice != null) {
    ApprovalSheet(notice, ui.approvalSubmission, model::allowApproval, model::denyApproval, model::dismissApproval)
  }
  if (ui.saveQuestion.isNotEmpty()) {
    SaveQuestionDialog(onYes = { model.answerSaveQuestion(true) }, onNo = { model.answerSaveQuestion(false) })
  }
}

/** An approval sheet sits above the pages, so the menu button must not open the drawer. */
internal fun menuMayOpenDrawer(approvalOpen: Boolean): Boolean = !approvalOpen

/** The cache list sits on Settings, so back closes that list before the form. */
internal enum class SettingsBack { CacheList, Settings, CacheReturn, None }

internal fun settingsBackTarget(cacheListOpen: Boolean, settingsOpen: Boolean, cacheBackToList: Boolean): SettingsBack {
  if (cacheListOpen) return SettingsBack.CacheList
  if (settingsOpen) return SettingsBack.Settings
  if (cacheBackToList) return SettingsBack.CacheReturn
  return SettingsBack.None
}

/** Back closes the drawer before settings or the activity, including while the sheet is still sliding. */
internal fun drawerConsumesBack(isOpen: Boolean, targetOpen: Boolean): Boolean = isOpen || targetOpen

/**
 * Uncovered page width, in pixels. The sheet slides in from the start, so a negative offset still covers nothing.
 * Material 3 ignores scrim taps when gestures are disabled, and this strip is that close target.
 */
internal fun drawerScrimStripPx(hostWidthPx: Int, sheetWidthPx: Int, sheetOffsetPx: Float): Int {
  if (hostWidthPx <= 0 || sheetWidthPx <= 0 || sheetOffsetPx.isNaN()) return 0
  val covered = (sheetOffsetPx + sheetWidthPx).roundToInt().coerceIn(0, hostWidthPx)
  return hostWidthPx - covered
}

@OptIn(ExperimentalMaterial3Api::class)
private suspend fun closeDrawer(drawerState: DrawerState) {
  if (!drawerState.isClosed || drawerState.targetValue != DrawerValue.Closed) drawerState.close()
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DrawerScrimClose(drawerState: DrawerState, hostWidthPx: Int, sheetWidthPx: Int, onClose: () -> Unit) {
  val settlingOpen = drawerConsumesBack(drawerState.isOpen, drawerState.targetValue == DrawerValue.Open)
  val offset = drawerState.currentOffset
  val stripPx = if (settlingOpen) drawerScrimStripPx(hostWidthPx, sheetWidthPx, offset) else 0
  if (stripPx <= 0) return
  val coveredPx = hostWidthPx - stripPx
  val strip = with(LocalDensity.current) { stripPx.toDp() }
  Box(
    Modifier
      .offset { IntOffset(coveredPx, 0) }
      .width(strip)
      .fillMaxHeight()
      .semantics { contentDescription = "Close menu" }
      .pointerInput(onClose) { detectTapGestures { onClose() } }
  )
}

private val lagPositionSaver = androidx.compose.runtime.saveable.Saver<Offset, FloatArray>(
  save = { if (it == Offset.Unspecified) null else floatArrayOf(it.x, it.y) },
  restore = { Offset(it[0], it[1]) }
)

private fun Offset.clampedTo(limit: Offset) = Offset(x.coerceIn(0f, limit.x), y.coerceIn(0f, limit.y))

private fun IntSize.travel(content: IntSize) =
  Offset((width - content.width).coerceAtLeast(0).toFloat(), (height - content.height).coerceAtLeast(0).toFloat())

// Observe before the pager and lists, leaving taps alone until movement exceeds touch slop.
private fun Modifier.dragLagOverlay(bounds: () -> Rect, move: (Offset) -> Unit) = pointerInput(Unit) {
  awaitEachGesture {
    val down = awaitFirstDown(pass = PointerEventPass.Initial)
    if (down.position !in bounds()) return@awaitEachGesture
    var target = bounds().topLeft
    var dragging = false
    while (true) {
      val event = awaitPointerEvent(PointerEventPass.Initial)
      val change = event.changes.firstOrNull { it.id == down.id } ?: break
      if (change.isConsumed || !change.pressed) break
      if (!dragging && (change.position - down.position).getDistance() <= viewConfiguration.touchSlop) continue
      val delta = change.position - if (dragging) change.previousPosition else down.position
      dragging = true
      change.consume()
      val rect = bounds()
      target = (target + delta).clampedTo(size.travel(IntSize(rect.width.roundToInt(), rect.height.roundToInt())))
      move(target)
    }
  }
}

@Composable
private fun LagOverlay(figures: () -> LagFigures, position: Offset, modifier: Modifier, reportBounds: (Rect) -> Unit) {
  // Developer lag figures, read twice a second while shown. Plain text, so taps reach the page underneath.
  var text by remember { mutableStateOf(figures().describe()) }
  LaunchedEffect(figures) {
    while (true) {
      text = figures().describe()
      delay(500L)
    }
  }
  var pageSize by remember { mutableStateOf(IntSize.Zero) }
  var labelSize by remember { mutableStateOf(IntSize.Zero) }
  Box(modifier.onSizeChanged { pageSize = it }, contentAlignment = androidx.compose.ui.AbsoluteAlignment.TopLeft) {
    Text(
      text,
      modifier = Modifier
        .absoluteOffset {
          val limit = pageSize.travel(labelSize)
          val desired = if (position == Offset.Unspecified) Offset(limit.x - 8.dp.toPx(), 52.dp.toPx()) else position
          val origin = desired.clampedTo(limit)
          IntOffset(origin.x.roundToInt(), origin.y.roundToInt())
        }
        .onSizeChanged { labelSize = it }
        .onPlaced { reportBounds(Rect(it.positionInParent(), it.size.toSize())) }
        .background(Color(0xCC000000)).padding(horizontal = 6.dp, vertical = 4.dp),
      color = Color.White,
      fontFamily = FontFamily.Monospace,
      style = MaterialTheme.typography.labelSmall
    )
  }
}

@Composable
private fun MonitorHeader(onMenu: () -> Unit, onSettings: () -> Unit, menuEnabled: Boolean) {
  Row(
    Modifier.fillMaxWidth().padding(start = 4.dp, end = 4.dp, top = 4.dp),
    verticalAlignment = Alignment.CenterVertically
  ) {
    IconButton(onClick = onMenu, enabled = menuEnabled) {
      Icon(painterResource(R.drawable.ic_menu), contentDescription = "Menu")
    }
    Text(
      "Assistant Monitor",
      style = MaterialTheme.typography.headlineMedium,
      maxLines = 1,
      overflow = TextOverflow.Ellipsis,
      modifier = Modifier.weight(1f)
    )
    IconButton(onClick = onSettings) {
      Icon(painterResource(R.drawable.ic_settings), contentDescription = "Settings")
    }
  }
}

@Composable
private fun MonitorTabs(selectedPage: Int, onSelect: (AppTab) -> Unit) {
  val page = selectedPage.coerceIn(0, MainTabs.lastIndex)
  TabRow(
    selectedTabIndex = page,
    containerColor = Color.Transparent,
    contentColor = MonitorTeal,
    indicator = { positions ->
      if (page in positions.indices) {
        TabRowDefaults.SecondaryIndicator(Modifier.tabIndicatorOffset(positions[page]), color = MonitorTeal)
      }
    }
  ) {
    MainTabs.forEach { item ->
      Tab(
        selected = page == pageForTab(item),
        onClick = { onSelect(item) },
        selectedContentColor = MonitorTeal,
        unselectedContentColor = MonitorQuiet,
        text = { Text(tabCaption(item)) }
      )
    }
  }
}