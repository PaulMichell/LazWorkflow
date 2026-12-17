package computing.michell.monitor.ui

/* Pulse loop and sync engine for one paired desktop (c) 2026 Michell Computing.

   The view model observes this session's link, pulse and Room database. */

import android.app.Application
import android.net.ConnectivityManager
import android.util.Log
import computing.michell.monitor.WatchBridge
import computing.michell.monitor.data.MonitorDatabase
import computing.michell.monitor.data.openMonitorDatabase
import computing.michell.monitor.net.ConnectResult
import computing.michell.monitor.net.CommandSender
import computing.michell.monitor.net.ImageLoader
import computing.michell.monitor.net.ImageRequest
import computing.michell.monitor.net.LagMeter
import computing.michell.monitor.net.RetryWake
import computing.michell.monitor.net.connectEndpoint
import computing.michell.monitor.net.SaveQuestion
import computing.michell.monitor.net.LinkState
import computing.michell.monitor.net.LiveTail
import computing.michell.monitor.net.LiveTailSnapshot
import computing.michell.monitor.net.MonitorHttp
import computing.michell.monitor.net.PairingStore
import computing.michell.monitor.net.monitorEndpoint
import computing.michell.monitor.net.pulseRetryDelayMs
import computing.michell.monitor.net.PulseIntervalDefaultMs
import computing.michell.monitor.net.PulseIntervalWatchMs
import computing.michell.monitor.net.PulseLoop
import computing.michell.monitor.net.PulseView
import computing.michell.monitor.net.httpPulseSource
import computing.michell.monitor.net.SyncEngine
import computing.michell.monitor.net.WifiRoute
import computing.michell.monitor.net.WifiSample
import computing.michell.monitor.net.WifiSocketFactory
import computing.michell.monitor.ui.model.MonitorLimits
import computing.michell.monitor.ui.model.MonitorImageDirectoryName
import java.io.File
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import okhttp3.HttpUrl
import java.util.concurrent.atomic.AtomicReference

class MonitorSession internal constructor(
  val database: MonitorDatabase,
  private val pairing: PairingStore?,
  private val routeForAttempt: () -> WifiRoute? = { null },
  private val sessionDispatcher: CoroutineDispatcher = Dispatchers.Main,
  private val waitForRetry: suspend (Long) -> Unit = { delay(it) },
  private val imageStorage: File? = null,
  /** Pulse and heartbeat collectors. The tail is applied earlier, on the pulse thread. */
  private val collectorDispatcher: CoroutineDispatcher = Dispatchers.Default
) : AutoCloseable {
  constructor(application: Application) : this(
    openMonitorDatabase(application),
    openPairingStore(application),
    { application.getSystemService(ConnectivityManager::class.java)?.let(::WifiRoute) },
    imageStorage = File(application.filesDir, MonitorImageDirectoryName)
  )

  private data class ConnectionRequest(
    val url: HttpUrl,
    val code: String?,
    val settingsPin: String,
    val replacementPin: String,
    val applyPin: Boolean,
    val expiredToken: String? = null
  )
  private val linkState = MutableStateFlow<LinkState>(LinkState.Stopped)
  val link: StateFlow<LinkState> = linkState.asStateFlow()
  private val pulseState = MutableStateFlow("")
  val pulseJson: StateFlow<String> = pulseState.asStateFlow()
  /** The same pulse, parsed once on the pulse thread. Set with [pulseJson], before it. */
  @Volatile var pulseView: PulseView? = null
    private set
  private val tailState = MutableStateFlow(LiveTailSnapshot.Empty)
  val liveTail: StateFlow<LiveTailSnapshot> = tailState.asStateFlow()
  private val incidentRing = IncidentRing()
  /** The newest sync incidents, oldest first, one per line. Empty until the first one. Kept across attempts. */
  val incidents: StateFlow<String> = incidentRing.text

  /** Adds a line from outside the sync engine, such as a projection that failed. */
  fun noteIncident(line: String) = incidentRing.add(line)
  private val seenState = MutableStateFlow(0L)
  val seenAtMs: StateFlow<Long> = seenState.asStateFlow()
  @Volatile var pulseReceivedAtMs: Long = 0L
    private set
  /** Lag, apply time and pulse rate for the developer overlay. Fed on the pulse thread; read when the overlay asks. */
  val lagMeter = LagMeter()
  private var controlSerial = 0L
  private val controlState = MutableStateFlow(PulseControls())
  val pulseControls: StateFlow<PulseControls> = controlState.asStateFlow()
  @Volatile var paired: Boolean = false
    private set
  @Volatile var capabilities: Set<String> = emptySet()
    private set

  private val lifetime = SupervisorJob()
  @Volatile private var generation = SupervisorJob(lifetime)
  val attempt: Job get() = generation
  private val connectingState = MutableStateFlow(false)
  val connecting = connectingState.asStateFlow()
  private val feedbackState = MutableStateFlow("")
  val feedback = feedbackState.asStateFlow()
  private val certificateState = MutableStateFlow("")
  val certificate = certificateState.asStateFlow()
  private var certificateEndpoint: HttpUrl? = null
  private val codeRequiredState = MutableStateFlow(false)
  val codeRequired = codeRequiredState.asStateFlow()
  private val pollingAllowed = MutableStateFlow(true)
  private var target: HttpUrl? = null
  private var loop: PulseLoop? = null
  private var wifiObserver: AutoCloseable? = null
  private val networkWake = RetryWake()
  private val publication = Any()
  private var publicationId = 0L
  private var transport: MonitorHttp? = null
  @Volatile private var sync: SyncEngine? = null
  @Volatile private var commands: CommandSender? = null
  @Volatile private var images: ImageLoader? = null
  var onSaveQuestion: (SaveQuestion) -> Unit = {}

  fun promptSender(): CommandSender? = commands

  fun runPlan(): String = commands?.runPlan().orEmpty()

  fun stop(): String = commands?.stop().orEmpty()

  fun stopPlan(): String = commands?.stopPlan().orEmpty()

  fun runTask(taskId: String, note: String): String = commands?.runTask(taskId, note).orEmpty()

  fun insertTask(taskId: String, note: String): String = commands?.insertTask(taskId, note).orEmpty()

  fun decideApproval(toolId: String, decision: String, attempt: Job): String? {
    val sender = synchronized(publication) { commands.takeIf { generation === attempt } }
      ?: return "The link is down."
    return sender.approvalFailure(toolId, decision)
  }

  fun confirmSave(id: String) { commands?.confirmSave(id) }

  fun declineSave(id: String) { commands?.declineSave(id) }

  fun approvalDetail(): String = sync?.approvalDetail().orEmpty()

  fun loadVisibleImages(requests: List<ImageRequest>, attempt: Job) {
    val loader = synchronized(publication) { images.takeIf { generation === attempt } } ?: return
    loader.load(if (linkState.value is LinkState.Connected) requests else emptyList())
  }

  fun imageReason(id: String): String = images?.missingReason(id).orEmpty()

  fun deleteQueued(id: String): Boolean = commands?.deletePrompt(id) ?: false

  fun savedEndpoint(): HttpUrl? = runCatching {
    pairing?.selected()?.let { monitorEndpoint(it.address, it.port) }
  }.getOrNull()

  fun connectionName(host: String, port: Int) = pairing?.nameFor(host, port).orEmpty()

  fun connectionPin(host: String, port: Int) = pairing?.lookup(host, port)?.pin.orEmpty()

  fun saveConnectionName(host: String, port: Int, name: String) = checkNotNull(pairing).setName(host, port, name)

  fun savedConnections() = pairing?.connections().orEmpty()

  fun selectConnection(connection: computing.michell.monitor.net.SavedConnection) =
    checkNotNull(pairing).select(connection)

  fun savedPin(): String = runCatching { pairing?.selected()?.pin.orEmpty() }.getOrDefault("")

  /** Unit tests call this. A radio change is not required. */
  fun networkChanged() = networkWake.changed()

  fun connect(
    address: String, port: Int, code: String? = null, confirmedPin: String = "",
    settingsPin: String = "", applyPin: Boolean = false
  ) {
    val url = monitorEndpoint(address, port)
    if (url != null && target == url &&
      (connectingState.value || (!applyPin && linkState.value is LinkState.Connected))) return
    val replacementPin = confirmedPin.takeIf {
      it.isNotEmpty() && certificateEndpoint == url && certificateState.value == it
    }.orEmpty()
    if (url == null) {
      clearConnectionInput()
      if (code != null) feedbackState.value = "Enter a host address and a port from 1 to 65535."
      return
    }
    certificateEndpoint = null
    certificateState.value = ""
    val saved = runCatching { pairing?.selected() }.getOrNull()
    val configured = saved?.let { monitorEndpoint(it.address, it.port) == url && it.clientId.isNotEmpty() } == true
    startAttempt(ConnectionRequest(url, code ?: if (configured) "" else null, settingsPin, replacementPin, applyPin))
  }

  private fun startAttempt(request: ConnectionRequest) {
    detach()
    val url = request.url
    target = url
    linkState.value = LinkState.Unpaired
    feedbackState.value = ""
    codeRequiredState.value = false
    val store = pairing
    if (store == null) {
      feedbackState.value = "Secure pairing storage is unavailable on this phone."
      return
    }

    connectingState.value = true
    val scope = CoroutineScope(generation + sessionDispatcher)
    val attempt = synchronized(publication) { publicationId }
    val route = routeForAttempt()
    val sockets = WifiSocketFactory(route ?: WifiSample { })
    scope.launch {
      try {
      if (request.expiredToken != null) pollingAllowed.first { it }
      var failures = 0
      while (true) {
        val result = connectEndpoint(
          store, url.host, url.port, request.code, request.settingsPin, request.replacementPin,
          request.applyPin && failures == 0, request.expiredToken
        ) { pins, presented -> MonitorHttp(pins, sockets, presented) }
        // A blocking hello can finish after the user has switched desktops.
        if (synchronized(publication) { attempt != publicationId }) {
          if (result is ConnectResult.Ready) result.http.close()
          return@launch
        }
        when (result) {
          is ConnectResult.Ready -> {
            feedbackState.value = ""
            capabilities = result.capabilities
            attach(result.url, result.http, result.pairing.token, scope, route, attempt,
              newlyClaimed = result.claimed)
            return@launch
          }
          is ConnectResult.Occupied -> {
            val backoff = pulseRetryDelayMs(failures, 999)
            failures = (failures + 1).coerceAtMost(4)
            feedbackState.value = result.message
            linkState.value = LinkState.Retrying(System.currentTimeMillis() + backoff)
            waitForRetry(backoff)
            pollingAllowed.first { it }
          }
          is ConnectResult.CodeRequired -> {
            connectingState.value = false
            linkState.value = LinkState.Unpaired
            feedbackState.value = result.message
            codeRequiredState.value = true
            return@launch
          }
          is ConnectResult.PinRejected -> {
            connectingState.value = false
            offerCertificate(url, result.presented)
            return@launch
          }
          is ConnectResult.Stopped -> {
            connectingState.value = false
            feedbackState.value = result.message
            if (request.replacementPin.isNotEmpty()) offerCertificate(url, request.replacementPin)
            return@launch
          }
        }
      }
      } catch (error: Exception) {
        if (error is kotlinx.coroutines.CancellationException) throw error
        Log.e("RemoteMonitor", "Could not connect", error)
        connectingState.value = false
        if (feedbackState.value.isEmpty()) feedbackState.value = "Could not connect."
      }
    }
  }

  fun clearConnectionInput() {
    if (target != null || connectingState.value) {
      detach()
      target = null
      linkState.value = LinkState.Unpaired
    }
    certificateEndpoint = null
    certificateState.value = ""
    feedbackState.value = ""
    codeRequiredState.value = false
  }

  private fun offerCertificate(url: HttpUrl, pin: String) {
    linkState.value = LinkState.PinMismatch
    certificateEndpoint = url
    certificateState.value = pin
    feedbackState.value = "The desktop certificate changed. Compare the fingerprint below with Remote Monitor before trusting it and pairing again."
  }

  fun foreground() {
    pollingAllowed.value = true
    val current = loop ?: return
    current.intervalMs = PulseIntervalWatchMs
    current.foreground()
    current.start()
  }

  fun background(watching: Boolean) {
    pollingAllowed.value = watching
    if (watching) loop?.intervalMs = PulseIntervalDefaultMs
    loop?.background(watching)
    WatchBridge.setWatching(watching)
  }

  fun touch() {
    loop?.touch()
  }

  fun planOpen(open: Boolean) {
    val engine = sync ?: return
    engine.planScreenOpen = open && linkState.value is LinkState.Connected
  }

  fun followHead(following: Boolean) {
    sync?.followHead = following
  }

  override fun close() {
    detach()
    lifetime.cancel()
    database.close()
  }

  private fun attach(
    url: HttpUrl, http: MonitorHttp, token: String, scope: CoroutineScope, route: WifiRoute?, attempt: Long, newlyClaimed: Boolean
  ) {
    val presented = AtomicReference("")
    // One tail per attempt: a late apply from a retired loop cannot touch the next attempt's text.
    val tail = LiveTail()
    val latest = AtomicReference<AppliedPulse?>(null)
    // Runs on the pulse thread before rev advances. Parsing holds only the tail lock; publishing takes publication.
    val applyPulse: (PulseView) -> Boolean = { pulse ->
      var published = false
      tail.apply(pulse) { snapshot ->
        published = owned(attempt) {
          tailState.value = snapshot
          latest.set(AppliedPulse(pulse, snapshot, System.currentTimeMillis()))
        }
      }
      // Apply time runs from the body being read to the tail being published, so it includes the parse.
      if (published) lagMeter.note(pulse)
      published
    }
    val created = PulseLoop(
      httpPulseSource(http.pulse, url, presented::set), heldCursor = { tail.heldCursor() }, onPulse = applyPulse
    )
    created.intervalMs = if (pollingAllowed.value) PulseIntervalWatchMs else PulseIntervalDefaultMs
    val endpoint = "${url.host}:${url.port}"
    val engine = SyncEngine(database, http.reads, url, endpoint, token)
    engine.onIncident = incidentRing::add
    engine.onLiveBody = { id, body, revision, total ->
      tail.acceptFetch(id, body, revision, total) { snapshot -> owned(attempt) { tailState.value = snapshot } }
    }
    engine.onLiveFetch = { id, open ->
      tail.noteFetch(id, open) { snapshot -> owned(attempt) { tailState.value = snapshot } }
    }
    val sender = CommandSender(
      database, http.commands, url, endpoint, token,
      onSaveQuestion = { question -> scope.launch { onSaveQuestion(question) } },
      dispatchDrain = { drain -> scope.launch(Dispatchers.IO) { drain() } }
    )
    sender.noteLink(false)
    created.useToken(token)
    loop = created
    // Retire pooled sockets first, so the pulse that wifiChanged starts opens a fresh one.
    val wake = networkWake.listen {
      http.routeChanged()
      created.wifiChanged()
    }
    wifiObserver = try {
      val routeWatch = route?.observeChanges(networkWake::changed)
      AutoCloseable {
        wake.close()
        routeWatch?.close()
      }
    } catch (error: RuntimeException) {
      wake.close()
      Log.w("RemoteMonitor", "Could not observe Wi-Fi changes", error)
      null
    }
    transport = http
    WatchBridge.attach(created)
    sync = engine
    if (!owned(attempt) {
      commands = sender
      images = imageStorage?.let { ImageLoader(database, http.openLane(), url, it, endpoint, token) }
      paired = true
    }) return
    scope.launch {
      created.state.collect {
        val state = created.state.value
        val reclaim = state is LinkState.Unpaired && (!newlyClaimed || created.heartbeats.replayCache.isNotEmpty())
        if (!owned(attempt) {
          if (state !is LinkState.Connected) sender.noteLink(false)
          linkState.value = state
          when (state) {
            LinkState.Unpaired -> if (!reclaim) {
              connectingState.value = false
              feedbackState.value = "The desktop rejected the new pairing. Try Connect again."
            }
            LinkState.PinMismatch -> {
              connectingState.value = false
              offerCertificate(url, presented.get())
            }
            else -> Unit
          }
        }) return@collect
        if (reclaim) startAttempt(ConnectionRequest(url, "", "", "", applyPin = false, expiredToken = token))
      }
    }
    // The state collector stays on the session dispatcher: it may restart the attempt.
    scope.launch(collectorDispatcher) {
      var firstPulse = true
      created.pulses.collect {
        // The newest applied pulse and the tail it made travel together, so the engine never sees a mismatched pair.
        val applied = latest.getAndSet(null) ?: return@collect
        try {
          if (!owned(attempt) {
            if (firstPulse) {
              firstPulse = false
              runCatching {
                if (Log.isLoggable("RemoteMonitor", Log.DEBUG)) Log.d("RemoteMonitor", "First valid v4 pulse received")
              }
            }
            pulseReceivedAtMs = applied.receivedAtMs
            pulseView = applied.pulse
            pulseState.value = applied.pulse.json
            connectingState.value = false
            engine.onPulse(applied.pulse, applied.tail)
          }) return@collect
          // The watch bridge is the one reader that keeps the raw text.
          WatchBridge.publish(applied.pulse.json)
        } catch (error: Exception) {
          if (error is kotlinx.coroutines.CancellationException) throw error
          Log.e("RemoteMonitor", "Could not publish a pulse", error)
        }
      }
    }
    scope.launch(collectorDispatcher) {
      created.heartbeats.collect { message ->
        owned(attempt) {
          seenState.value = message.receivedAtMs
          noteControls(message.stopPending, message.sending)
          val state = created.state.value
          if (state is LinkState.Connected && state.at == message.at && created.heartbeats.replayCache.lastOrNull() === message) {
            engine.onHeartbeat(message.epoch, message.rev, message.at)
            message.view?.let { pulse -> sender.onPulse(pulse, message.requestedAtNanos) }
            sender.noteLink(true)
          }
        }
      }
    }
    if (pollingAllowed.value) created.start()
  }

  private fun noteControls(stopPending: Boolean, sending: Boolean) {
    controlSerial += 1
    controlState.value = PulseControls(stopPending, sending, controlSerial)
  }

  /** False when [detach] has retired this attempt. The check and [body] share that lock. */
  private fun owned(id: Long, body: () -> Unit): Boolean {
    synchronized(publication) {
      if (id != publicationId) return false
      body()
      return true
    }
  }

  private fun detach() {
    val oldImages = synchronized(publication) {
      publicationId += 1
      commands?.noteLink(false)
      commands = null
      connectingState.value = false
      pulseReceivedAtMs = 0L
      tailState.value = LiveTailSnapshot.Empty
      pulseView = null
      pulseState.value = ""
      seenState.value = 0L
      noteControls(false, false)
      images.also { images = null }
    }
    oldImages?.close()
    generation.cancel()
    generation = SupervisorJob(lifetime)
    val current = loop
    current?.close()
    runCatching { wifiObserver?.close() }
    wifiObserver = null
    synchronized(publication) {
      WatchBridge.detach(current)
    }
    val oldTransport = transport
    transport = null
    // TLS socket cleanup can perform network I/O even after the attempt is cancelled.
    if (oldTransport != null || oldImages != null) CoroutineScope(Dispatchers.IO).launch {
      oldTransport?.close()
      oldImages?.images?.let { client ->
        client.connectionPool.evictAll()
        client.dispatcher.executorService.shutdown()
      }
    }
    loop = null
    sync?.close()
    sync = null
    paired = false
  }
}

/** A pulse the tail has applied, with the snapshot it made. */
private class AppliedPulse(val pulse: PulseView, val tail: LiveTailSnapshot, val receivedAtMs: Long)

/** The newest [capacity] incident lines, each stamped with the phone's local time. Safe from any thread. */
internal class IncidentRing(private val capacity: Int = 40, private val clock: () -> Long = { System.currentTimeMillis() }) {
  private val lines = ArrayDeque<String>()
  private val state = MutableStateFlow("")
  val text: StateFlow<String> = state.asStateFlow()

  fun add(line: String) {
    val stamp = java.time.Instant.ofEpochMilli(clock()).atZone(java.time.ZoneId.systemDefault()).toLocalTime().withNano(0)
    synchronized(lines) {
      lines.addLast("$stamp $line")
      while (lines.size > capacity) lines.removeFirst()
      state.value = lines.joinToString("\n")
    }
  }
}

/** Latest pulse control flags. [serial] changes on every answer, including a same-revision stop. */
data class PulseControls(
  val stopPending: Boolean = false,
  val sending: Boolean = false,
  val serial: Long = 0L
)

private fun openPairingStore(application: Application): PairingStore? =
  runCatching { PairingStore(application) }.getOrNull()

fun savedMonitorPort(text: String): Int {
  return text.toIntOrNull()?.takeIf { it in 1..65535 } ?: MonitorLimits.ListenPort
}