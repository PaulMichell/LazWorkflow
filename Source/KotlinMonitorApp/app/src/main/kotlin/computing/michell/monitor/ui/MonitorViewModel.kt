package computing.michell.monitor.ui

/* Screen host for the pulse-and-fetch link (c) 2026 Michell Computing.

   Builds MonitorUi from Room, the latest pulse and the link state. Dictation,
   drafts and display preferences stay in PromptController. Send queues in the
   outbox, including while the link is down. Approval and plan commands wait
   for their own items. */

import android.app.Application
import android.content.Context
import android.util.Log
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import computing.michell.monitor.MonitorWatchService
import computing.michell.monitor.data.OutboxSent
import computing.michell.monitor.net.ConnectionSettings
import computing.michell.monitor.net.SavedConnection
import computing.michell.monitor.net.ImageRequest
import computing.michell.monitor.net.LagFigures
import computing.michell.monitor.net.LinkState
import computing.michell.monitor.net.wakeShouldReconnect
import computing.michell.monitor.net.parsePulse
import computing.michell.monitor.watchSnapshotOf
import computing.michell.monitor.ui.model.ConversationRecord
import computing.michell.monitor.ui.model.LinkStatus
import computing.michell.monitor.ui.model.MonitorDatabaseName
import computing.michell.monitor.ui.model.MonitorImageDirectoryName
import computing.michell.monitor.ui.model.MonitorLink
import computing.michell.monitor.ui.model.MonitorUi
import computing.michell.monitor.ui.model.PlanRow
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MonitorViewModel(application: Application) : AndroidViewModel(application) {
  private val preferences = application.getSharedPreferences(DisplayPreferenceFile, Context.MODE_PRIVATE)

  init {
    clearCatalogue3Files(application)
  }

  private val session = MonitorSession(application)
  private val savedEndpoint = session.savedEndpoint()
  private val initialLink = monitorLinkOf(LinkState.Stopped, paired = false, savedPairing = savedEndpoint != null)
  private val uiState = MutableStateFlow(MonitorUi(disconnected = true, linkKind = initialLink))
  private val projectionRequests = Channel<Unit>(Channel.CONFLATED)
  private var draftRevision = 0L
  private val prompts = PromptController(
    application,
    viewModelScope,
    preferences,
    draftOf = { uiState.value.draft },
    storeDraft = ::storeDraft
  )
  val ui: StateFlow<MonitorUi> = uiState.asStateFlow()
  private val tabState = MutableStateFlow(AppTab.Conversation)
  @Volatile private var pendingMode = ""
  val tab: StateFlow<AppTab> = tabState.asStateFlow()
  val dictation = prompts.dictation
  val dictationPermissionRequest = prompts.dictationPermissionRequest
  val link = MutableStateFlow(LinkStatus(phase = linkPhaseOf(initialLink), failureReason = linkFailureOf(initialLink)))
  val incidentRingText = MutableStateFlow("")
  val bitmaps = MutableStateFlow(emptyMap<String, android.graphics.Bitmap>())
  private val visibleImageIds = MutableStateFlow(emptyList<String>())
  private val imageViewWidth = MutableStateFlow(0)
  private var profiles = session.connectionSettings()
  private val previousId = session.selectedProfile() ?: savedEndpoint?.let { SavedConnection(it.host, it.port).label }
  private val previous = profiles.firstOrNull { it.id == previousId }
    ?: profiles.firstOrNull { previousId != null && it.endpointId == previousId }
  private var editingId = previous?.id ?: previousId ?: java.util.UUID.randomUUID().toString()
  private var activeId = previous?.id.orEmpty()
  val pairAddress = MutableStateFlow(previous?.address ?: savedEndpoint?.host ?: preferences.getString(AddressKey, "").orEmpty())
  val pairPort = MutableStateFlow(previous?.port ?: savedEndpoint?.port?.toString() ?:
    preferences.getString(PortKey, computing.michell.monitor.ui.model.MonitorLimits.ListenPort.toString()).orEmpty())
  val pairingActive = session.connecting
  val pairingFeedback = session.feedback
  val pairingCertificate = session.certificate
  val pairCode = MutableStateFlow("")
  val connectionName = MutableStateFlow(previous?.name.orEmpty())
  val nameFeedback = MutableStateFlow("")
  val pairPin = MutableStateFlow(previous?.pin ?: session.savedPin())
  val conversationCapText = MutableStateFlow(prompts.conversationCapText())
  val imageBudgetText = MutableStateFlow(prompts.imageBudgetText())
  /** Developer lag overlay. Kept out of [MonitorUi], so the projection never has to carry it. */
  val lagOverlay = MutableStateFlow(prompts.lagOverlay())
  /** Kept here so a configuration-change dismiss can lay the same preview out again. */
  val imagePreview = MutableStateFlow<OpenImagePreview?>(null)
  /** Stored-file decode. Rotation must not swap this for the conversation column sample. */
  val previewBitmap = MutableStateFlow<android.graphics.Bitmap?>(null)
  private var previewLoad = 0
  val holdNotice = MutableStateFlow("")
  val cacheListOpen = MutableStateFlow(false)
  val storedBoard = MutableStateFlow<BoardContent?>(null)
  val cacheRows = MutableStateFlow(emptyList<ConversationRecord>())
  val cacheBackToList = MutableStateFlow(false)
  private val dao = session.database.monitor()
  private val pinnedIds = preferences.getStringSet(PinnedKey, emptySet()).orEmpty().toMutableSet()
  private var submittingPrompt = false
  val offerNewPrompt = MutableStateFlow(false)
  private var editingCommandId = ""
  private var reviewedId = ""
  private var saveCommandId = ""
  private var appVisible = false
  private var watchedPulse = ""
  private var stopAttempt = 0

  init {
    session.onSaveQuestion = { question ->
      saveCommandId = question.id
      uiState.update { it.copy(saveQuestion = computing.michell.monitor.ui.model.SaveBeforeTurnQuestion) }
    }
    uiState.value = uiState.value.copy(showThinking = prompts.thinking(), showTools = prompts.tools())
    reconnectCurrent()
    observeVisibleImages()
    viewModelScope.launch(Dispatchers.IO) {
      session.database.invalidationTracker.createFlow("turn", "item", "image", "conversation", "plan", "outbox")
        .collect { publish() }
    }
    viewModelScope.launch(Dispatchers.IO) {
      for (request in projectionRequests) projectLatest()
    }
    viewModelScope.launch {
      session.incidents.collect { text -> incidentRingText.value = text }
    }
    viewModelScope.launch(Dispatchers.IO) {
      session.link.distinctUntilChanged { previous, next -> previous::class == next::class }.collect { state ->
        if (state is LinkState.Connected && uiState.value.settingsOpen) requestMenuChoices(true)
        if (tabState.value == AppTab.Plan) session.planOpen(state is LinkState.Connected)
        publish()
      }
    }
    viewModelScope.launch(Dispatchers.IO) {
      session.pulseJson.collect { publish() }
    }
    viewModelScope.launch(Dispatchers.IO) {
      session.liveTail.collect { publish() }
    }
    viewModelScope.launch {
      session.pulseControls.collect { controls ->
        uiState.update { current ->
          current.copy(stopPending = nextStopPending(current.stopPending, controls.stopPending, controls.sending, false))
        }
      }
    }
    viewModelScope.launch {
      session.codeRequired.collect { required -> if (required) showSettings() }
    }
  }

  override fun onCleared() {
    session.close()
    super.onCleared()
  }

  fun enterForeground() {
    appVisible = true
    session.foreground()
    if (!uiState.value.settingsOpen && editingId == activeId && wakeShouldReconnect(session.link.value, session.connecting.value)) {
      reconnectCurrent()
    }
    MonitorWatchService.stop(getApplication())
  }

  fun leaveForeground() {
    appVisible = false
    prompts.leave()
    holdIfNeeded(true)
  }

  fun noteUserActivity() {
    session.touch()
  }

  fun noteScreenOff(@Suppress("UNUSED_PARAMETER") taskResumed: Boolean) {
    if (!taskResumed) {
      appVisible = false
      holdIfNeeded(true)
    }
  }

  private fun holdIfNeeded(force: Boolean) {
    val pulse = session.pulseJson.value
    val watch = watchSnapshotOf(pulse)?.watching == true
    session.background(watch)
    if (appVisible || !watch) return
    if (force || !MonitorWatchService.running) {
      MonitorWatchService.start(getApplication(), pulse, System.currentTimeMillis())
    }
  }

  fun noteScreenOn() {
    enterForeground()
  }

  fun selectTab(tab: AppTab) {
    if (tab != AppTab.Conversation) prompts.leave()
    tabState.value = tab
    session.planOpen(tab == AppTab.Plan)
  }

  private var restoreOnBack: String? = null
  val connections = MutableStateFlow(connectionSection(emptyList(), ""))

  private fun reconnectCurrent() {
    val settings = profiles.firstOrNull { it.id == editingId }
    if (settings == null) session.connect(pairAddress.value, savedMonitorPort(pairPort.value))
    else settings.endpoint?.let { url ->
      if (profiles.any { it.id != editingId && it.endpoint == url }) return
      val changed = session.savedEndpoint() != url || settings.pin != session.savedPin()
      session.connect(url.host, url.port, settingsPin = settings.pin, applyPin = changed)
    }
  }

  private fun refreshChoices() {
    connections.value = connectionSection(
      profiles.map { it.id }, activeId, profiles.associate { it.id to it.caption },
      profiles.associate { it.id to (it.endpointId ?: "Incomplete") }
    )
  }

  fun requestMenuChoices(@Suppress("UNUSED_PARAMETER") live: Boolean) {
    viewModelScope.launch { refreshChoices() }
  }

  private fun loadSettings(settings: ConnectionSettings) {
    editingId = settings.id
    pairAddress.value = settings.address
    pairPort.value = settings.port
    pairPin.value = settings.pin
    connectionName.value = settings.name
    pairCode.value = ""
    nameFeedback.value = ""
  }

  fun chooseConnection(id: String) {
    if (id == AddConnection) {
      restoreOnBack = activeId.takeIf { it.isNotEmpty() }
      session.clearConnectionInput()
      loadSettings(ConnectionSettings(java.util.UUID.randomUUID().toString(), "",
        computing.michell.monitor.ui.model.MonitorLimits.ListenPort.toString(), "", ""))
      showSettings()
      return
    }
    val settings = profiles.firstOrNull { it.id == id } ?: return
    loadSettings(settings)
    val url = settings.endpoint
    if (url == null || profiles.any { it.id != id && it.endpoint == url }) {
      session.clearConnectionInput()
      showSettings()
      nameFeedback.value = if (url == null) "Enter a valid address and port." else "Another connection uses this address and port."
      return
    }
    if (id == activeId && session.link.value is LinkState.Connected) return
    if (!saveEdits(select = true)) {
      showSettings()
      nameFeedback.value = "Could not select this connection."
      return
    }
    activeId = id
    refreshChoices()
    pendingMode = ""
    editingCommandId = ""
    reviewedId = ""
    offerNewPrompt.value = false
    bitmaps.value = emptyMap()
    uiState.update { it.copy(stopPending = false, approvalOpen = false) }
    session.connect(url.host, url.port, code = "", settingsPin = settings.pin, applyPin = true)
    publish()
  }

  fun changeConnectionName(value: String) {
    connectionName.value = value
    saveEdits()
  }

  fun editConnection(id: String) {
    if (id == AddConnection) return chooseConnection(id)
    val settings = profiles.firstOrNull { it.id == id } ?: return
    restoreOnBack = activeId.takeIf { it.isNotEmpty() }
    session.clearConnectionInput()
    loadSettings(settings)
  }

  private fun saveEdits(select: Boolean = false): Boolean {
    val settings = ConnectionSettings(editingId, pairAddress.value, pairPort.value, connectionName.value, pairPin.value)
    return try {
      session.saveSettings(settings, select)
      profiles = if (profiles.any { it.id == editingId }) profiles.map { if (it.id == editingId) settings else it }
        else profiles + settings
      refreshChoices()
      nameFeedback.value = ""
      true
    } catch (error: Exception) {
      nameFeedback.value = "Could not save connection settings."
      false
    }
  }

  fun openImagePreview(id: String, name: String) {
    if (id.isEmpty()) return
    val ticket = ++previewLoad
    imagePreview.value = OpenImagePreview(id, name)
    val generation = uiState.value.hostGeneration
    previewBitmap.value = findCachedBitmap(bitmaps.value, generation, id)
    viewModelScope.launch(Dispatchers.IO) {
      val path = dao.image(id)?.localPath.orEmpty()
      val decoded = if (path.isEmpty()) null else runCatching { decodePreviewBitmap(path) }.getOrNull()
      withContext(Dispatchers.Main) {
        if (ticket != previewLoad || imagePreview.value?.id != id) {
          decoded?.recycle()
          return@withContext
        }
        if (decoded != null) previewBitmap.value = decoded
      }
    }
  }

  fun closeImagePreview() {
    previewLoad += 1
    imagePreview.value = null
    previewBitmap.value = null
  }

  fun showSettings() {
    requestMenuChoices(false)
    nameFeedback.value = ""
    uiState.update { it.copy(settingsOpen = true) }
  }

  fun closeSettings() {
    if (pairingActive.value) cancelPairing()
    pairCode.value = ""
    uiState.update { it.copy(settingsOpen = false) }
    restoreOnBack?.let { id ->
      val previous = profiles.firstOrNull { it.id == id }
      if (previous != null) {
        loadSettings(previous)
        reconnectCurrent()
      }
    }
    restoreOnBack = null
    cacheListOpen.value = false
    cacheBackToList.value = false
  }

  fun showCachedList() {
    cacheBackToList.value = false
    viewModelScope.launch(Dispatchers.IO) {
      refreshCacheRows()
      cacheListOpen.value = true
    }
  }

  fun closeCachedList() {
    cacheListOpen.value = false
    cacheBackToList.value = true
  }

  fun changePairAddress(value: String) {
    session.clearConnectionInput()
    pairAddress.value = value
    saveEdits()
    pairCode.value = ""
  }

  fun changePairPort(value: String) {
    session.clearConnectionInput()
    pairPort.value = value
    saveEdits()
    pairCode.value = ""
  }

  fun changePairPin(value: String) {
    session.clearConnectionInput()
    pairPin.value = value
    saveEdits()
    pairCode.value = ""
  }

  fun changePairCode(value: String) {
    if (pairingActive.value) session.clearConnectionInput()
    pairCode.value = value
  }

  fun cancelPairing() {
    session.clearConnectionInput()
    pairCode.value = ""
  }

  fun connectFromPair() = connectFromPair("")

  fun confirmPairCertificate() = connectFromPair(pairingCertificate.value)

  private fun connectFromPair(confirmedPin: String) {
    if (pairingActive.value) return
    val port = pairPort.value.trim().ifEmpty {
      computing.michell.monitor.ui.model.MonitorLimits.ListenPort.toString()
    }.toIntOrNull() ?: 0
    val url = computing.michell.monitor.net.monitorEndpoint(pairAddress.value, port)
    if (url != null) {
      if (profiles.any { it.id != editingId && it.endpoint == url }) {
        nameFeedback.value = "Another connection uses this address and port."
        return
      }
      if (confirmedPin.isNotEmpty()) pairPin.value = confirmedPin
      if (!saveEdits(select = true)) return
      activeId = editingId
      refreshChoices()
    }
    restoreOnBack = null
    session.connect(pairAddress.value, port, pairCode.value.trim(), confirmedPin, pairPin.value.trim(), true)
    pairCode.value = ""
  }

  fun setShowThinking(value: Boolean) {
    prompts.setThinking(value)
    uiState.update { it.copy(showThinking = value) }
  }

  fun setShowTools(value: Boolean) {
    prompts.setTools(value)
    uiState.update { it.copy(showTools = value) }
  }

  /** Turning the overlay on starts a fresh two-minute window, so a measured run is not mixed with older pulses. */
  fun setLagOverlay(value: Boolean) {
    prompts.setLagOverlay(value)
    if (value) session.lagMeter.clear()
    lagOverlay.value = value
  }

  fun lagFigures(): LagFigures = session.lagMeter.figures()

  fun setConversationCapText(text: String) {
    prompts.setConversationCapText(text)
    conversationCapText.value = text
  }

  fun setImageBudgetText(text: String) {
    prompts.setImageBudgetText(text)
    imageBudgetText.value = text
  }

  fun copyDiagnostics(): String {
    val state = uiState.value
    return "${monitorChip(state.linkKind, state.statusBusy).label} ${state.hostEpoch} ${state.banner}".trim()
  }

  fun restartTransient() {
    session.touch()
    session.foreground()
  }

  fun setMode(mode: String) {
    val chosen = mode.trim()
    if (chosen.isEmpty()) return
    pendingMode = chosen
    viewModelScope.launch(Dispatchers.IO) { publish() }
  }

  fun selectPlanPath(path: String) = navigateOnDesktop("select_plan", path)

  fun selectConversation(id: String) = navigateOnDesktop("select_conversation", id)

  private fun navigateOnDesktop(command: String, value: String = "") {
    viewModelScope.launch {
      val failure = withContext(Dispatchers.IO) {
        val sender = session.promptSender()
        if (sender == null) "The link is down."
        else if (command !in session.capabilities) "The desktop does not offer this command."
        else runCatching { sender.navigationFailure(command, value) }
          .getOrElse { "The desktop did not confirm the command." }
      }
      if (failure != null) holdNotice.value = failure
    }
  }

  fun changePrompt(text: String, selectionStart: Int, selectionEnd: Int) {
    prompts.changePrompt(text, selectionStart, selectionEnd, uiState.value.pendingPrompt)
  }

  private fun storeDraft(text: String) {
    draftRevision += 1
    offerNewPrompt.value = false
    uiState.update { it.copy(draft = text) }
  }

  fun sendOrSteer() = submitPrompt(asNew = uiState.value.pendingPrompts.any { it.retryable })

  fun answerNewPrompt(send: Boolean) {
    if (!offerNewPrompt.value) return
    offerNewPrompt.value = false
    if (send) submitPrompt(asNew = true)
  }

  private fun submitPrompt(asNew: Boolean) {
    if (submittingPrompt || offerNewPrompt.value) return
    val state = uiState.value
    val text = state.draft.trim()
    if (text.isEmpty()) return
    val sender = session.promptSender()
    if (sender == null) {
      holdNotice.value = "No desktop is ready. Your draft is still here."
      return
    }
    val revision = draftRevision
    val editing = editingCommandId
    val editQueued = editing.isNotEmpty() && !asNew
    val steer = editing.isEmpty() && !asNew && state.view.canSteer && !state.disconnected
    val mode = pendingMode.ifEmpty { state.view.mode }
    val enqueue = !editQueued && !steer
    holdNotice.value = ""
    submittingPrompt = true
    viewModelScope.launch {
      try {
        val outcome = withContext(Dispatchers.IO) {
          when {
            editQueued -> if (sender.editPrompt(editing, text)) null else ""
            steer -> sender.steerFailure(text)
            else -> {
              sender.recordSend(text, mode, state.conversationId)
              null
            }
          }
        }
        when {
          outcome == null && draftRevision == revision -> {
            editingCommandId = ""
            storeDraft("")
          }
          outcome == "" && draftRevision == revision -> offerNewPrompt.value = true
          outcome == "" -> holdNotice.value = "The queued message can no longer be edited."
          outcome != null -> holdNotice.value = outcome
        }
        if (enqueue) {
          // Room owns the prompt even if starting delivery fails.
          submittingPrompt = false
          viewModelScope.launch(Dispatchers.IO) {
            try {
              sender.flushPrompts()
            } catch (error: CancellationException) {
              throw error
            } catch (error: Exception) {
              Log.w("RemoteMonitor", "Could not start queued delivery", error)
            }
          }
        }
      } catch (error: CancellationException) {
        throw error
      } catch (error: Exception) {
        Log.w("RemoteMonitor", "Could not submit prompt", error)
        holdNotice.value = if (steer) "Steering could not be confirmed. Your draft is still here."
          else "Could not save the message on this phone. Your draft is still here."
      } finally {
        submittingPrompt = false
      }
    }
  }

  fun editPending(id: String) {
    val mark = uiState.value.pendingPrompts.firstOrNull { it.id == id && it.editable } ?: return
    editingCommandId = id
    storeDraft(mark.text)
  }

  fun deletePending(id: String) {
    viewModelScope.launch(Dispatchers.IO) {
      session.deleteQueued(id)
      publish()
    }
  }

  fun stop() {
    val attempt = ++stopAttempt
    uiState.update { it.copy(stopPending = true) }
    viewModelScope.launch(Dispatchers.IO) {
      val id = session.stop()
      if (dao.outboxItem(id)?.state == OutboxSent) return@launch
      withContext(Dispatchers.Main) {
        if (attempt != stopAttempt) return@withContext
        uiState.update { it.copy(stopPending = false) }
      }
    }
  }

  fun newConversation() = navigateOnDesktop("new_conversation")

  fun noteReading(demand: ReadingDemand) {
    session.followHead(demand.followingHead)
    visibleImageIds.value = demand.visibleImageIds
  }

  fun noteViewWidth(px: Int) {
    imageViewWidth.value = px
  }

  private fun observeVisibleImages() {
    val viewport = combine(visibleImageIds, imageViewWidth) { ids, width -> ids to width }
    val hostGeneration = uiState.map { it.hostGeneration }.distinctUntilChanged()
    val connected = session.link.map { it is LinkState.Connected }.distinctUntilChanged()
    val imageChanges = session.database.invalidationTracker.createFlow("image", "turn")
    viewModelScope.launch(Dispatchers.IO) {
      combine(viewport, imageChanges, hostGeneration, connected) { area, _, generation, _ ->
        area to generation
      }.collectLatest { (area, generation) ->
        val (ids, width) = area
        val images = dao.imagesById(ids).associateBy { it.id }
        val attempt = session.attempt
        val endpoint = configuredEndpoint()
        val requests = ids.mapNotNull { id ->
          val image = images[id] ?: return@mapNotNull null
          val turn = dao.turn(image.turnId)?.takeIf { it.host == endpoint } ?: return@mapNotNull null
          ImageRequest(image.id, turn.id, image.itemId, image.name, turn.etag)
        }
        session.loadVisibleImages(requests, attempt)

        val cached = bitmaps.value
        val decoded = linkedMapOf<String, android.graphics.Bitmap>()
        val reasons = linkedMapOf<String, String>()
        for (request in requests) {
          val path = images.getValue(request.id).localPath
          val reason = session.imageReason(request.id)
          if (reason.isNotEmpty()) reasons[request.id] = reason
          if (path.isEmpty()) continue
          val key = imageCachePrefix(generation, request.id) + path + "\u0000" + width
          val bitmap = cached[key] ?: runCatching { decodeCachedBitmap(path, width) }.getOrNull()
          if (bitmap != null) decoded[key] = bitmap
          else reasons[request.id] = "could not decode the cached image"
        }
        withContext(Dispatchers.Main) {
          if (session.attempt !== attempt || endpoint != configuredEndpoint() || ids != visibleImageIds.value ||
            generation != uiState.value.hostGeneration) return@withContext
          bitmaps.value = decoded
          uiState.update { it.copy(imageReasons = reasons) }
        }
      }
    }
  }

  fun toggleDictationOn(selectionStart: Int, selectionEnd: Int, showRationale: Boolean) {
    prompts.toggleDictationOn(selectionStart, selectionEnd, showRationale)
  }

  fun toggleDictationOff() {
    prompts.toggleDictationOff()
  }

  fun leaveDictation() {
    prompts.leave()
  }

  fun dictationPermission(granted: Boolean) {
    prompts.dictationPermission(granted)
  }

  fun consumeDictationPermissionRequest() {
    prompts.consumeDictationPermissionRequest()
  }

  fun retryUndelivered() {
    val state = uiState.value
    val mark = retryablePrompt(state) ?: return
    val sender = session.promptSender()
    if (sender == null) {
      holdNotice.value = "No desktop is ready to retry this prompt."
      return
    }
    viewModelScope.launch(Dispatchers.IO) {
      try {
        sender.retryPrompt(mark.id, state.conversationId)
      } catch (error: CancellationException) {
        throw error
      } catch (error: Exception) {
        Log.w("RemoteMonitor", "Could not retry prompt", error)
        holdNotice.value = "Could not retry the prompt. Its text is still here."
      } finally {
        publish()
      }
    }
  }

  fun selectPlan(index: Int) {
    uiState.update { it.copy(selectedPlan = index) }
  }

  fun runPlan() {
    viewModelScope.launch(Dispatchers.IO) { session.runPlan() }
  }

  fun stopPlan() {
    viewModelScope.launch(Dispatchers.IO) { session.stopPlan() }
  }

  fun selectTask(id: String) {
    viewModelScope.launch(Dispatchers.IO) { session.runTask(id, "") }
  }

  fun insertTask(id: String) {
    viewModelScope.launch(Dispatchers.IO) { session.insertTask(id, "") }
  }

  fun newPlan() = navigateOnDesktop("new_plan")

  /** The next pulse has no plan path, which clears the tab. The plan file stays in the desktop list. */
  fun closePlan() = navigateOnDesktop("close_plan")

  fun cancelPlanFetch() {}

  fun continuePlanFetch() {}

  /** Reads the rows and the document again, for a preview whose text is missing. Does nothing while the link is down. */
  fun fetchPlanText() {
    if (tabState.value == AppTab.Plan) session.planOpen(true)
  }

  fun readPlanWindow(row: PlanRow?): String {
    val body = uiState.value.planBody
    if (row == null) return body
    return planSectionExcerpt(body, row)
  }

  fun openCachedRow(row: ConversationRecord) {
    reviewedId = row.id
    cacheListOpen.value = false
    cacheBackToList.value = session.link.value !is LinkState.Connected
    viewModelScope.launch(Dispatchers.IO) { publish() }
  }

  fun pinCached(row: ConversationRecord) {
    synchronized(pinnedIds) {
      if (row.pinned) pinnedIds.remove(row.id) else pinnedIds.add(row.id)
      preferences.edit().putStringSet(PinnedKey, pinnedIds.toSet()).apply()
    }
    viewModelScope.launch(Dispatchers.IO) { refreshCacheRows() }
  }

  fun deleteCached(row: ConversationRecord) {
    viewModelScope.launch(Dispatchers.IO) {
      dao.deleteConversations(row.host, listOf(row.id))
      synchronized(pinnedIds) {
        pinnedIds.remove(row.id)
        preferences.edit().putStringSet(PinnedKey, pinnedIds.toSet()).apply()
      }
      if (reviewedId == row.id) reviewedId = ""
      publish()
    }
  }

  fun allowApproval() = answerApproval("allow")

  fun denyApproval() = answerApproval("deny")

  private fun answerApproval(decision: String) {
    val request = uiState.value.beginApprovalSubmission(decision) ?: return
    val attempt = session.attempt
    uiState.update { it.copy(approvalSubmission = request) }
    viewModelScope.launch {
      val failure = try {
        withContext(Dispatchers.IO) { session.decideApproval(request.toolId, decision, attempt) }
      } catch (cancelled: CancellationException) {
        throw cancelled
      } catch (error: Exception) {
        Log.w("RemoteMonitor", "Could not send the approval decision", error)
        "The decision was not confirmed."
      }
      val sameAttempt = session.attempt === attempt && attempt.isActive
      uiState.update { it.finishApprovalSubmission(request, if (sameAttempt) failure else "The link changed. Try again.") }
      if (sameAttempt) session.touch()
    }
  }

  fun dismissApproval() {
    uiState.update { it.copy(approvalOpen = false) }
  }

  /** The background approval notice was tapped. Settings would hide the sheet, so they close. A cold start opens it from the next pulse. */
  fun openApproval() {
    if (uiState.value.settingsOpen) closeSettings()
    uiState.update { it.copy(approvalOpen = it.approval != null) }
  }

  fun answerSaveQuestion(save: Boolean) {
    val id = saveCommandId
    saveCommandId = ""
    uiState.update { it.copy(saveQuestion = "") }
    if (id.isEmpty()) return
    viewModelScope.launch(Dispatchers.IO) {
      if (save) session.confirmSave(id) else session.declineSave(id)
    }
  }

  private fun publish() {
    projectionRequests.trySend(Unit)
  }

  private suspend fun projectLatest() {
    try {
      projectLatestNow()
    } catch (error: Exception) {
      Log.e("RemoteMonitor", "Could not project the screen", error)
      session.noteIncident("projection failed ${error.javaClass.simpleName}: ${error.message.orEmpty().take(160)}")
    }
  }

  private suspend fun projectLatestNow() {
    val attempt = session.attempt
    val connection = session.link.value
    val endpoint = configuredEndpoint()
    val paired = session.paired
    val pulseJson = session.pulseJson.value
    // The session sets the view first, so a view made from other text is newer; that pulse is then parsed here.
    val pulseView = session.pulseView?.takeIf { it.json === pulseJson }
      ?: if (pulseJson.isEmpty()) null else parsePulse(pulseJson)
    val projected = projectMonitor(
      dao,
      pulseView,
      connection,
      session.pulseReceivedAtMs,
      paired,
      uiState.value,
      reviewedId = if (connection is LinkState.Connected) "" else reviewedId,
      approvalDetail = session.approvalDetail(),
      assistantEndpoint = endpoint,
      capabilities = session.capabilities,
      savedPairing = session.savedEndpoint() != null,
      tail = session.liveTail.value
    )
    var chosen = pendingMode
    if (chosen.isNotEmpty() && projected.view.mode == chosen) {
      pendingMode = ""
      chosen = ""
    }
    val shown = if (chosen.isEmpty()) projected else projected.copy(view = projected.view.copy(mode = chosen))
    withContext(Dispatchers.Main) {
      if (session.attempt !== attempt || !attempt.isActive || session.link.value::class != connection::class ||
        configuredEndpoint() != endpoint || session.paired != paired) return@withContext
      if (!shouldApplyProjection(session.pulseJson.value == pulseJson, shown, uiState.value)) return@withContext
      if (connection is LinkState.Connected) reviewedId = ""
      uiState.update { current ->
        // A projection from an older pulse must not reopen a finished approval.
        val latest = pulseJson == session.pulseJson.value
        val notice = if (latest) shown.approval else current.approval
        shown.copy(
          approval = notice,
          approvalOpen = if (latest) shown.approvalOpen else current.approvalOpen,
          approvalSubmission = current.approvalSubmission?.takeIf {
            it.toolId == notice?.toolId && (!latest || shown.hostEpoch == current.hostEpoch)
          },
          draft = current.draft,
          imageReasons = if (shown.hostGeneration == current.hostGeneration) current.imageReasons else emptyMap(),
          stopPending = current.stopPending,
          settingsOpen = current.settingsOpen,
          showThinking = current.showThinking,
          showTools = current.showTools
        )
      }
      val shown = uiState.value
      link.value = LinkStatus(
        phase = linkPhaseOf(shown.linkKind),
        banner = shown.linkBanner,
        failureReason = linkFailureOf(shown.linkKind)
      )
      if (watchedPulse != pulseJson) {
        watchedPulse = pulseJson
        if (!appVisible) holdIfNeeded(false)
      }
    }
    if (cacheListOpen.value) refreshCacheRows()
  }

  private fun refreshCacheRows() {
    val endpoint = configuredEndpoint()
    val rows = if (endpoint.isEmpty()) emptyList() else dao.conversationsForAssistant(endpoint)
    val pinned = synchronized(pinnedIds) { pinnedIds.toSet() }
    val records = rows.map { row ->
      ConversationRecord(row.id, row.host, "", row.title, "", 0L, row.updatedAt, row.id in pinned)
    }
    cacheRows.value = conversationsForHost(records, endpoint)
  }

  private fun configuredEndpoint(): String {
    val address = pairAddress.value.trim()
    if (address.isEmpty()) return ""
    return address + ":" + savedMonitorPort(pairPort.value)
  }

}

private const val DisplayPreferenceFile = "monitor-display"
private const val AddressKey = "address"
private const val PortKey = "port"
private const val CatalogueClearedKey = "old-monitor-cache-cleared"
private const val PinnedKey = "pinned-conversations"

/** Pending from the tap until a pulse says the stop is done, or the POST fails. */
fun nextStopPending(showing: Boolean, pulseStopPending: Boolean, sending: Boolean, postFailed: Boolean): Boolean {
  if (postFailed) return false
  if (pulseStopPending) return true
  if (!sending) return false
  return showing
}

private fun clearCatalogue3Files(context: Context) {
  val preferences = context.getSharedPreferences(DisplayPreferenceFile, Context.MODE_PRIVATE)
  if (preferences.getBoolean(CatalogueClearedKey, false)) return
  context.deleteDatabase(MonitorDatabaseName)
  File(context.filesDir, MonitorImageDirectoryName).deleteRecursively()
  preferences.edit().putBoolean(CatalogueClearedKey, true).apply()
}