package computing.michell.monitor.ui

/* Pulse loop and sync engine for one paired desktop (c) 2026 Michell Computing.

   The view model observes this session's link, pulse and Room database. */

import android.app.Application
import android.net.ConnectivityManager
import android.util.Log
import computing.michell.monitor.WatchBridge
import computing.michell.monitor.data.MonitorDatabase
import computing.michell.monitor.data.openMonitorDatabase
import computing.michell.monitor.net.CommandSender
import computing.michell.monitor.net.SaveQuestion
import computing.michell.monitor.net.LinkState
import computing.michell.monitor.net.MonitorHttp
import computing.michell.monitor.net.PairingStore
import computing.michell.monitor.net.PairingFailure
import computing.michell.monitor.net.PinSource
import computing.michell.monitor.net.monitorEndpoint
import computing.michell.monitor.net.EndpointPairing
import computing.michell.monitor.net.OccupiedMessage
import computing.michell.monitor.net.pulseRetryDelayMs
import computing.michell.monitor.net.mismatchFingerprint
import computing.michell.monitor.net.requestMonitorHello
import computing.michell.monitor.net.requestPairing
import computing.michell.monitor.net.PulseLoop
import computing.michell.monitor.net.PulseMessage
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
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.CancellationException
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
  var paired: Boolean = false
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
  private val publication = Any()
  private var publicationId = 0L
  private var transport: MonitorHttp? = null
  private var sync: SyncEngine? = null
  private var commands: CommandSender? = null
  var onSaveQuestion: (SaveQuestion) -> Unit = {}

  fun sendPrompt(text: String): String = commands?.send(text).orEmpty()

  fun runPlan(): String = commands?.runPlan().orEmpty()

  fun stop(): String = commands?.stop().orEmpty()

  fun stopPlan(): String = commands?.stopPlan().orEmpty()

  fun workOnPlan(section: Int): String = commands?.workOnPlan(section).orEmpty()

  fun runTask(taskId: String, note: String): String = commands?.runTask(taskId, note).orEmpty()

  fun insertTask(taskId: String, note: String): String = commands?.insertTask(taskId, note).orEmpty()

  fun decideApproval(toolId: String, decision: String): String = commands?.approval(toolId, decision).orEmpty()

  fun confirmSave(id: String) { commands?.confirmSave(id) }

  fun declineSave(id: String) { commands?.declineSave(id) }

  fun approvalDetail(): String = sync?.approvalDetail().orEmpty()

  fun steerPrompt(text: String): String = commands?.steer(text).orEmpty()

  fun editQueued(id: String, text: String): Boolean = commands?.editPrompt(id, text) ?: false

  fun deleteQueued(id: String): Boolean = commands?.deletePrompt(id) ?: false

  fun savedEndpoint(): HttpUrl? = runCatching {
    pairing?.selected()?.let { monitorEndpoint(it.address, it.port) }
  }.getOrNull()

  fun connect(address: String, port: Int, code: String? = null, confirmedPin: String = "") {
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
    val presented = AtomicReference("")
    scope.launch {
      try {
        val record = try {
          store.lookup(url.host, url.port)
        } catch (error: Exception) {
          throw PairingFailure("Could not read the saved pairing.")
        }
        val replace = replacementPin.isNotEmpty() || url in needsPairing
        val route = application.getSystemService(ConnectivityManager::class.java)?.let(::WifiRoute)
        val sockets = WifiSocketFactory(route ?: WifiSample { })
        var credentials = record
        if (record.paired && !replace) {
          val probe = MonitorHttp(PinSource { host, port ->
            if (host == url.host && port == url.port) record.pin else "invalid"
          }, sockets)
          if (!requestMonitorHello(probe.commands, url, record.token)) {
            store.save(record.copy(token = ""))
            credentials = record.copy(token = "")
          }
        }
        if (credentials.token.isEmpty()) {
          if (!record.paired && code == null) {
            connectingState.value = false
            return@launch
          }
          val clientId = try {
            store.clientIdentity(record.clientId)
          } catch (error: Exception) {
            throw PairingFailure("Could not save this phone’s pairing identity. Check storage and try again.")
          }
          val expectedPin = replacementPin.ifEmpty { record.pin }
          val bootstrap = MonitorHttp(PinSource { _, _ -> expectedPin }, sockets, presented::set)
          try {
            credentials = requestPairing(bootstrap.commands, url, code.orEmpty(), clientId, presented::get).also {
              savePairing(store, it)
            }
            occupiedUntil = 0L
            occupiedFailures = 0
          } catch (error: PairingFailure) {
            if (!error.occupied) throw error
            val delay = pulseRetryDelayMs(occupiedFailures, 999)
            occupiedFailures += 1
            occupiedUntil = System.currentTimeMillis() + delay
            feedbackState.value = error.message.orEmpty()
            linkState.value = LinkState.Retrying(occupiedUntil)
            connectingState.value = false
            val retryAt = occupiedUntil
            CoroutineScope(lifetime).launch {
              delay(delay)
              if (occupiedUntil == retryAt) connect(address, port, code, confirmedPin)
            }
            return@launch
          }
        }
        val http = MonitorHttp(PinSource { host, port ->
          if (host == url.host && port == url.port) credentials.pin else "invalid"
        }, sockets)
        if (!requestMonitorHello(http.commands, url, credentials.token)) {
          store.save(credentials.copy(token = ""))
          needsPairing.add(url)
          throw PairingFailure("The saved pairing was revoked or rejected. Pair again from Settings.")
        }
        if (credentials == record && code != null) savePairing(store, credentials)
        needsPairing.remove(url)
        attach(url, http, credentials.token, scope, route)
      } catch (error: CancellationException) {
        throw error
      } catch (error: Exception) {
        connectingState.value = false
        val mismatch = mismatchFingerprint(error)
        if (mismatch != null) {
          offerCertificate(url, mismatch)
        } else {
          if (replacementPin.isNotEmpty()) offerCertificate(url, replacementPin)
          feedbackState.value = if (error is PairingFailure) error.message.orEmpty()
          else "Could not reach the desktop. Check the address and Remote Monitor, then try Connect again."
        }
      }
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

  private fun savePairing(store: PairingStore, credentials: EndpointPairing) {
    try {
      store.save(credentials)
    } catch (error: Exception) {
      throw PairingFailure("Could not save the pairing on this phone. Check storage before trying again.")
    }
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
    sync?.planScreenOpen = open
  }

  fun followHead(following: Boolean) {
    sync?.followHead = following
  }

  override fun close() {
    detach()
    lifetime.cancel()
    database.close()
  }

  private fun attach(url: HttpUrl, http: MonitorHttp, token: String, scope: CoroutineScope, route: WifiRoute?) {
    val presented = AtomicReference("")
    val created = PulseLoop(httpPulseSource(http.pulse, url, presented::set))
    val endpoint = "${url.host}:${url.port}"
    val engine = SyncEngine(database, http.reads, url, endpoint, token)
    val sender = CommandSender(database, http.commands, url, endpoint, token, onSaveQuestion = { question ->
      scope.launch { onSaveQuestion(question) }
    })
    sender.noteLink(false)
    created.useToken(token)
    loop = created
    wifiObserver = try {
      route?.observeChanges(created::wifiChanged)
    } catch (error: RuntimeException) {
      Log.w("RemoteMonitor", "Could not observe Wi-Fi changes", error)
      null
    }
    transport = http
    WatchBridge.attach(created)
    sync = engine
    commands = sender
    paired = true
    val attempt = synchronized(publication) { publicationId }
    val commandPulses = Channel<PulseMessage>(Channel.CONFLATED)
    scope.launch {
      created.state.collect { state ->
        if (!owned(attempt) {
          sender.linkUp = state is LinkState.Connected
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
      created.pulses.collect { message ->
        if (!owned(attempt) {
          seenState.value = message.receivedAtMs
          pulseState.value = message.json
          connectingState.value = false
          commandPulses.trySend(message)
          WatchBridge.publish(message.json)
          engine.onPulse(message.json)
        }) return@collect
      }
    }
    scope.launch(Dispatchers.IO) {
      for (message in commandPulses) {
        if (!owned(attempt) {}) break
        if (created.state.value is LinkState.Connected) sender.onPulse(message.json)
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
      connectingState.value = false
      pulseState.value = ""
      seenState.value = 0L
    }
    generation.cancel()
    generation = SupervisorJob(lifetime)
    val current = loop
    current?.close()
    runCatching { wifiObserver?.close() }
    wifiObserver = null
    commands?.linkUp = false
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
    commands = null
    paired = false
  }
}

fun savedMonitorPort(text: String): Int {
  return text.toIntOrNull()?.takeIf { it in 1..65535 } ?: MonitorLimits.ListenPort
}
