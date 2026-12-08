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
import computing.michell.monitor.net.RetryWake
import computing.michell.monitor.net.connectEndpoint
import computing.michell.monitor.net.SaveQuestion
import computing.michell.monitor.net.LinkState
import computing.michell.monitor.net.MonitorHttp
import computing.michell.monitor.net.PairingStore
import computing.michell.monitor.net.monitorEndpoint
import computing.michell.monitor.net.OccupiedMessage
import computing.michell.monitor.net.pulseRetryDelayMs
import computing.michell.monitor.net.PulseLoop
import computing.michell.monitor.net.httpPulseSource
import computing.michell.monitor.net.SyncEngine
import computing.michell.monitor.net.WifiRoute
import computing.michell.monitor.net.WifiSample
import computing.michell.monitor.net.WifiSocketFactory
import computing.michell.monitor.ui.model.MonitorLimits
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl
import java.util.concurrent.atomic.AtomicReference

class MonitorSession(private val application: Application) : AutoCloseable {
  val database: MonitorDatabase = openMonitorDatabase(application)
  private val pairing = runCatching { PairingStore(application) }.getOrNull()
  private val linkState = MutableStateFlow<LinkState>(LinkState.Stopped)
  val link: StateFlow<LinkState> = linkState.asStateFlow()
  private val pulseState = MutableStateFlow("")
  val pulseJson: StateFlow<String> = pulseState.asStateFlow()
  private val seenState = MutableStateFlow(0L)
  val seenAtMs: StateFlow<Long> = seenState.asStateFlow()
  @Volatile var pulseReceivedAtMs: Long = 0L
    private set
  private val stopPendingState = MutableStateFlow(false)
  val stopPending: StateFlow<Boolean> = stopPendingState.asStateFlow()
  var paired: Boolean = false
    private set
  var capabilities: Set<String> = emptySet()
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
  private val needsPairing = mutableSetOf<HttpUrl>()
  private var target: HttpUrl? = null
  private var occupiedUntil = 0L
  private var occupiedFailures = 0
  private var loop: PulseLoop? = null
  private var wifiObserver: AutoCloseable? = null
  private val networkWake = RetryWake()
  private val publication = Any()
  private var publicationId = 0L
  private var transport: MonitorHttp? = null
  private var sync: SyncEngine? = null
  @Volatile private var commands: CommandSender? = null
  var onSaveQuestion: (SaveQuestion) -> Unit = {}

  fun promptSender(): CommandSender? = commands

  fun runPlan(): String = commands?.runPlan().orEmpty()

  fun stop(): String = commands?.stop().orEmpty()

  fun stopPlan(): String = commands?.stopPlan().orEmpty()

  fun workOnPlan(section: Int): String = commands?.workOnPlan(section).orEmpty()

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

  fun deleteQueued(id: String): Boolean = commands?.deletePrompt(id) ?: false

  fun savedEndpoint(): HttpUrl? = runCatching {
    pairing?.selected()?.let { monitorEndpoint(it.address, it.port) }
  }.getOrNull()

  fun savedPin(): String = runCatching { pairing?.selected()?.pin.orEmpty() }.getOrDefault("")

  /** Unit tests call this. A radio change is not required. */
  fun networkChanged() = networkWake.changed()

  fun connect(
    address: String, port: Int, code: String? = null, confirmedPin: String = "",
    settingsPin: String = "", applyPin: Boolean = false
  ) {
    val now = System.currentTimeMillis()
    if (occupiedUntil > now) {
      feedbackState.value = OccupiedMessage
      linkState.value = LinkState.Retrying(occupiedUntil)
      return
    }
    val url = monitorEndpoint(address, port)
    if (url != null && target == url &&
      (connectingState.value || linkState.value is LinkState.Connected)) return

    val replacementPin = confirmedPin.takeIf {
      it.isNotEmpty() && certificateEndpoint == url && certificateState.value == it
    }.orEmpty()
    clearConnectionInput()
    detach()
    target = url
    linkState.value = LinkState.Unpaired
    if (url == null) {
      if (code != null) feedbackState.value = "Enter a host address and a port from 1 to 65535."
      return
    }
    val store = pairing
    if (store == null) {
      feedbackState.value = "Secure pairing storage is unavailable on this phone."
      return
    }

    connectingState.value = true
    val scope = CoroutineScope(generation + Dispatchers.Main)
    val attempt = synchronized(publication) { publicationId }
    val route = application.getSystemService(ConnectivityManager::class.java)?.let(::WifiRoute)
    val sockets = WifiSocketFactory(route ?: WifiSample { })
    scope.launch {
      val result = connectEndpoint(
        store, address, port, code, settingsPin, replacementPin, applyPin, occupiedUntil, now
      ) { pins, presented -> MonitorHttp(pins, sockets, presented) }
      when (result) {
        is ConnectResult.Ready -> {
          occupiedUntil = 0L
          occupiedFailures = 0
          needsPairing.remove(url)
          capabilities = result.capabilities
          // CommandSender recovers a stuck outbox row. Room rejects that query on the main thread.
          withContext(Dispatchers.IO) {
            attach(result.url, result.http, result.pairing.token, scope, route, attempt)
          }
        }
        is ConnectResult.Occupied -> holdOccupied(address, port, code, confirmedPin, settingsPin, applyPin, result.message)
        is ConnectResult.PinRejected -> {
          connectingState.value = false
          offerCertificate(url, result.presented)
        }
        is ConnectResult.Stopped -> {
          connectingState.value = false
          if (result.message.isNotEmpty()) feedbackState.value = result.message
          if (replacementPin.isNotEmpty()) offerCertificate(url, replacementPin)
        }
      }
    }
  }

  private fun holdOccupied(
    address: String, port: Int, code: String?, confirmedPin: String, settingsPin: String, applyPin: Boolean,
    message: String
  ) {
    val delay = pulseRetryDelayMs(occupiedFailures, 999)
    occupiedFailures += 1
    occupiedUntil = System.currentTimeMillis() + delay
    feedbackState.value = message
    linkState.value = LinkState.Retrying(occupiedUntil)
    connectingState.value = false
    val retryAt = occupiedUntil
    CoroutineScope(lifetime).launch {
      delay(delay)
      if (occupiedUntil == retryAt) connect(address, port, code, confirmedPin, settingsPin, applyPin)
    }
  }

  fun clearConnectionInput() {
    if (connectingState.value) {
      detach()
      linkState.value = LinkState.Unpaired
    }
    certificateEndpoint = null
    certificateState.value = ""
    feedbackState.value = ""
  }

  private fun offerCertificate(url: HttpUrl, pin: String) {
    linkState.value = LinkState.PinMismatch
    certificateEndpoint = url
    certificateState.value = pin
    feedbackState.value = "The desktop certificate changed. Compare the fingerprint below with Remote Monitor before trusting it and pairing again."
  }

  fun foreground() {
    val current = loop ?: return
    current.foreground()
    current.start()
  }

  fun background(watching: Boolean) {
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
    url: HttpUrl, http: MonitorHttp, token: String, scope: CoroutineScope, route: WifiRoute?, attempt: Long
  ) {
    val presented = AtomicReference("")
    val created = PulseLoop(httpPulseSource(http.pulse, url, presented::set))
    val endpoint = "${url.host}:${url.port}"
    val engine = SyncEngine(database, http.reads, url, endpoint, token)
    val sender = CommandSender(
      database, http.commands, url, endpoint, token,
      onSaveQuestion = { question -> scope.launch { onSaveQuestion(question) } },
      dispatchDrain = { drain -> scope.launch(Dispatchers.IO) { drain() } }
    )
    sender.noteLink(false)
    created.useToken(token)
    loop = created
    val wake = networkWake.listen(created::wifiChanged)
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
      paired = true
    }) return
    scope.launch {
      created.state.collect { state ->
        if (!owned(attempt) {
          if (created.state.value !is LinkState.Connected) sender.noteLink(false)
          linkState.value = state
          when (state) {
            LinkState.Unpaired -> {
              connectingState.value = false
              needsPairing.add(url)
              feedbackState.value = "The saved pairing was revoked or rejected. Pair again from Settings."
            }
            LinkState.PinMismatch -> {
              connectingState.value = false
              offerCertificate(url, presented.get())
            }
            else -> Unit
          }
        }) return@collect
      }
    }
    scope.launch {
      var firstPulse = true
      created.pulses.collect { message ->
        if (!owned(attempt) {
          if (firstPulse) {
            firstPulse = false
            if (Log.isLoggable("RemoteMonitor", Log.DEBUG)) Log.d("RemoteMonitor", "First valid v4 pulse received")
          }
          pulseReceivedAtMs = message.receivedAtMs
          pulseState.value = message.json
          connectingState.value = false
          WatchBridge.publish(message.json)
          engine.onPulse(message.json)
        }) return@collect
      }
    }
    scope.launch {
      created.heartbeats.collect { message ->
        owned(attempt) {
          seenState.value = message.receivedAtMs
          stopPendingState.value = message.stopPending
          val state = created.state.value
          if (state is LinkState.Connected && state.at == message.at && created.heartbeats.replayCache.lastOrNull() === message) {
            engine.onHeartbeat(message.epoch, message.rev, message.at)
            sender.onPulse(message.json, message.requestedAtNanos)
            sender.noteLink(true)
          }
        }
      }
    }
    created.start()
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
    synchronized(publication) {
      publicationId += 1
      commands?.noteLink(false)
      commands = null
      connectingState.value = false
      pulseReceivedAtMs = 0L
      pulseState.value = ""
      seenState.value = 0L
      stopPendingState.value = false
    }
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
    if (oldTransport != null) {
      // TLS socket cleanup can perform network I/O even after the attempt is cancelled.
      CoroutineScope(Dispatchers.IO).launch {
        for (client in listOf(oldTransport.pulse, oldTransport.reads, oldTransport.commands)) {
          client.dispatcher.cancelAll()
          client.connectionPool.evictAll()
        }
      }
    }
    loop = null
    sync?.close()
    sync = null
    paired = false
  }
}

fun savedMonitorPort(text: String): Int {
  return text.toIntOrNull()?.takeIf { it in 1..65535 } ?: MonitorLimits.ListenPort
}
