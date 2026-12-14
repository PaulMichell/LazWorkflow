package computing.michell.monitor.net

/* Cancellable long polling and link freshness (c) 2026 Michell Computing.

   One in-flight call is cancelled when the attempt is superseded. An older
   attempt does not publish link state, pulse text, or timestamps. The envelope
   is validated before Connected. Occupied and unpaired wait for a state change.
   With an apply hook, a changed pulse is applied on this thread and `after`
   advances only once it has applied, so `after` is an acknowledgement. Each
   pulse is parsed once, into a `PulseView` that travels with the message. */

import java.util.concurrent.Executors
import java.util.concurrent.ThreadLocalRandom
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import okhttp3.Call
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.HttpUrl

const val ConnectedWindowMs = 20_000L
const val PulseRetryCapMs = 15_000L
const val PulseIntervalDefaultMs = 250L
const val PulseIntervalWatchMs = 50L
const val PulseIntervalMinMs = 50L
const val PulseIntervalMaxMs = 10_000L

private val PulseRetryBases = longArrayOf(1_000L, 2_000L, 4_000L, 8_000L, PulseRetryCapMs)

/** Equal jitter in [base/2, base]. Roll 999 returns the base. 15 seconds is not jittered. */
fun jitteredPulseDelayMs(baseMs: Long, roll: Int): Long {
  if (baseMs >= PulseRetryCapMs) return PulseRetryCapMs
  if (baseMs <= 1L) return baseMs
  val half = baseMs / 2L
  val unit = Math.floorMod(roll, 1000)
  return half + (half * unit) / 999L
}

/** Failure 0 waits 1 second, then 2, 4, 8, and 15 seconds. */
fun pulseRetryDelayMs(failureIndex: Int, roll: Int): Long {
  val index = failureIndex.coerceAtLeast(0).coerceAtMost(PulseRetryBases.lastIndex)
  return jitteredPulseDelayMs(PulseRetryBases[index], roll)
}

/** A wake starts a fresh handshake unless the link is live, a pin check is open, or a handshake is already running. */
fun wakeShouldReconnect(state: LinkState, connecting: Boolean): Boolean {
  if (connecting) return false
  return state !is LinkState.Connected && state !is LinkState.PinMismatch
}

sealed class LinkState {
  data object Stopped : LinkState()
  data object Unpaired : LinkState()
  data object PinMismatch : LinkState()
  data class Connected(val at: Long) : LinkState()
  data class Retrying(val nextAttemptAt: Long) : LinkState()
}

data class PulseQuery(
  val after: Long,
  val epoch: String,
  val intervalMs: Long,
  val token: String,
  val heldId: String = "",
  val heldBytes: Int = 0,
  val heldCheck: String = "",
  /** True when [after] is the revision the phone has applied, not only received. */
  val applied: Boolean = false
)

data class PulseMessage(
  val epoch: String,
  val rev: Long,
  val json: String,
  val at: Long,
  val receivedAtMs: Long = System.currentTimeMillis(),
  val requestedAtNanos: Long = System.nanoTime(),
  val stopPending: Boolean = false,
  val sending: Boolean = false,
  /** The pulse parsed once on the loop thread. [json] stays only for the watch bridge. */
  val view: PulseView? = null
)

sealed class PulseFetch {
  /** [view] is null only when a source did not decode the pulse; the loop then decodes it once. */
  data class Ok(val epoch: String, val rev: Long, val json: String, val view: PulseView? = null) : PulseFetch()
  data class Status(val code: Int) : PulseFetch()
  data class Unauthorized(val code: Int) : PulseFetch()
  data object TimedOut : PulseFetch()
  data object Reset : PulseFetch()
  data object PinMismatch : PulseFetch()
}

fun interface PulseSource {
  fun fetch(query: PulseQuery): PulseFetch

  fun fetch(query: PulseQuery, register: (Call) -> Boolean): PulseFetch = fetch(query)
}

interface PulseClock {
  fun now(): Long
  fun wake()
  fun delayUntil(deadline: Long, cancel: () -> Boolean)
}

class SystemPulseClock : PulseClock {
  private val lock = ReentrantLock()
  private val arrived = lock.newCondition()

  override fun now(): Long = TimeUnit.NANOSECONDS.toMillis(System.nanoTime())

  override fun wake() {
    lock.withLock { arrived.signalAll() }
  }

  override fun delayUntil(deadline: Long, cancel: () -> Boolean) {
    lock.withLock {
      while (!cancel() && now() < deadline) {
        if (deadline == Long.MAX_VALUE) arrived.await()
        else arrived.await((deadline - now()).coerceAtLeast(0L), TimeUnit.MILLISECONDS)
      }
    }
  }
}

/** Test clock. Time moves only when [advanceTo] is called. */
class VirtualClock(start: Long = 0L) : PulseClock {
  private val lock = ReentrantLock()
  private val arrived = lock.newCondition()
  private var time = start

  override fun now(): Long = lock.withLock { time }

  fun advance(ms: Long) {
    advanceTo(now() + ms)
  }

  fun advanceTo(at: Long) {
    lock.withLock {
      if (at > time) time = at
      arrived.signalAll()
    }
  }

  override fun wake() {
    lock.withLock { arrived.signalAll() }
  }

  override fun delayUntil(deadline: Long, cancel: () -> Boolean) {
    lock.withLock {
      while (!cancel() && time < deadline) arrived.await()
    }
  }
}

class PulseLoop(
  private val source: PulseSource,
  private val clock: PulseClock = SystemPulseClock(),
  private val heldCursor: () -> HeldCursor = { HeldCursor.Empty },
  /** Applies a changed pulse on the loop thread. Without it, `after` is the last revision received.
      With it, `after` advances only when this returns true, and the query says so with `applied=1`. */
  private val onPulse: ((PulseView) -> Boolean)? = null,
  private val roll: () -> Int = { ThreadLocalRandom.current().nextInt(1000) }
) : AutoCloseable {
  private val states = MutableStateFlow<LinkState>(LinkState.Stopped)
  val state: StateFlow<LinkState> = states.asStateFlow()
  private val pulseFlow = MutableSharedFlow<PulseMessage>(replay = 1, onBufferOverflow = BufferOverflow.DROP_OLDEST)
  val pulses: SharedFlow<PulseMessage> = pulseFlow.asSharedFlow()
  // Heartbeats carry transport readiness and Stop transitions independently of the content revision.
  private val heartbeatFlow = MutableSharedFlow<PulseMessage>(
    replay = 1, extraBufferCapacity = 8, onBufferOverflow = BufferOverflow.DROP_OLDEST
  )
  val heartbeats: SharedFlow<PulseMessage> = heartbeatFlow.asSharedFlow()

  @Volatile var intervalMs: Long = PulseIntervalDefaultMs

  private val gate = Any()
  @Volatile private var running = false
  @Volatile private var changes = 0L
  @Volatile private var nudges = 0L
  private var generation = 0L
  private var closed = false
  private var awaitingChange = false
  private var activeCall: Call? = null
  private var failureIndex = 0
  private var epoch = ""
  private var rev = 0L
  private val retiredEpochs = mutableSetOf<String>()
  @Volatile private var token = ""
  private val threads = Executors.newFixedThreadPool(2) { runnable ->
    Thread(runnable, "PulseLoop").apply { isDaemon = true }
  }
  private val dispatcher = threads.asCoroutineDispatcher()
  private val scope = CoroutineScope(SupervisorJob() + dispatcher)

  init {
    scope.launch { runInterruptible { loop() } }
    scope.launch { runInterruptible { watchFreshness() } }
  }

  fun start() = synchronized(gate) {
    if (closed || running || awaitingChange || states.value is LinkState.Unpaired ||
      states.value is LinkState.PinMismatch) return
    resumePolling()
  }

  /** A credential change invalidates any request already using the old token. */
  fun useToken(value: String) = synchronized(gate) {
    if (token == value) return
    token = value
    invalidateRequest()
    wakeRetry()
  }

  fun disconnect() = synchronized(gate) {
    running = false
    invalidateRequest()
    if (states.value !is LinkState.Unpaired && states.value !is LinkState.PinMismatch) {
      states.value = LinkState.Stopped
    }
    signalChange()
  }

  /** Nothing to watch in the background stops the loop. A live run does not. */
  fun background(watching: Boolean) {
    if (!watching) disconnect()
  }

  fun touch() = nudge()

  fun foreground() = synchronized(gate) {
    if (closed || awaitingChange || states.value is LinkState.Unpaired || states.value is LinkState.PinMismatch) return
    // Sleep stops the loop, or leaves a long poll hung on a dead socket. Ask again now.
    if (!running) {
      resumePolling()
      return
    }
    invalidateRequest()
    if (states.value is LinkState.Retrying) states.value = LinkState.Retrying(clock.now())
    wakeRetry()
  }

  fun wifiChanged() = synchronized(gate) {
    if (!running) return
    invalidateRequest()
    states.value = LinkState.Retrying(clock.now())
    signalChange()
  }

  fun reconnect() = nudge()

  /** Leaves Unpaired or occupied. A pin mismatch stays until [acceptPin]. */
  fun pairedAgain(newToken: String = token) = synchronized(gate) {
    val resumeHeld = awaitingChange || states.value is LinkState.Unpaired
    awaitingChange = false
    useToken(newToken)
    if (closed || !resumeHeld || states.value is LinkState.PinMismatch) return
    resumePolling()
  }

  /** Leaves pin mismatch. Unpaired stays until [pairedAgain]. */
  fun acceptPin() = synchronized(gate) {
    if (closed || states.value !is LinkState.PinMismatch) return
    resumePolling()
  }

  override fun close() {
    synchronized(gate) {
      if (closed) return
      closed = true
      disconnect()
    }
    scope.cancel()
    clock.wake()
    dispatcher.close()
  }

  private fun resumePolling() {
    failureIndex = 0
    running = true
    states.value = LinkState.Retrying(clock.now())
    signalChange()
  }

  private fun invalidateRequest() {
    generation++
    activeCall?.cancel()
    activeCall = null
    nudges++
  }

  private fun signalChange() {
    changes++
    clock.wake()
  }

  private fun wakeRetry() {
    nudges++
    clock.wake()
  }

  private fun nudge() = synchronized(gate) {
    if (running) wakeRetry()
  }

  private fun loop() {
    while (scope.isActive) {
      if (!running) {
        clock.delayUntil(Long.MAX_VALUE) { running || !scope.isActive }
        continue
      }
      val held = heldCursor()
      val (requestGeneration, seen, query) = synchronized(gate) {
        if (!running) return@synchronized null
        Triple(generation, nudges, PulseQuery(
          rev, epoch, intervalMs.coerceIn(PulseIntervalMinMs, PulseIntervalMaxMs), token,
          held.id, held.bytes, held.check, onPulse != null
        ))
      } ?: continue
      val requestedAt = System.nanoTime()
      val result = try {
        source.fetch(query) { call ->
          synchronized(gate) {
            if (requestGeneration != generation || !running) false
            else {
              activeCall = call
              true
            }
          }
        }
      } catch (error: kotlinx.coroutines.CancellationException) {
        throw error
      } catch (error: Exception) {
        classifyPulseFailure(error)
      }
      // The HTTP source has already parsed the pulse. Only a source that did not is parsed here.
      val checked = if (result is PulseFetch.Ok && result.view == null) decodePulse(result.json) else result
      val accepted = synchronized(gate) {
        if (requestGeneration != generation || !running) return@synchronized null
        activeCall = null
        if (checked is PulseFetch.Ok &&
          (checked.epoch in retiredEpochs || (checked.epoch == epoch && checked.rev < rev))) PulseFetch.Status(502)
        else checked
      } ?: continue
      // Only this thread moves epoch and rev, so the test still holds while the hook parses outside the gate.
      val applied = accepted !is PulseFetch.Ok || !isNewPulse(accepted) || applyPulse(accepted.view)
      val waitUntil = synchronized(gate) {
        if (requestGeneration != generation || !running) return@synchronized null
        apply(clock.now(), accepted, requestedAt, applied).also { signalChange() }
      } ?: continue
      clock.delayUntil(waitUntil) { nudges != seen || !running || !scope.isActive }
    }
  }

  private fun isNewPulse(result: PulseFetch.Ok): Boolean = synchronized(gate) {
    epoch.isEmpty() || result.epoch != epoch || result.rev != rev
  }

  private fun applyPulse(view: PulseView?): Boolean {
    val hook = onPulse ?: return true
    if (view == null) return false
    return try {
      hook(view)
    } catch (error: kotlinx.coroutines.CancellationException) {
      throw error
    } catch (error: Exception) {
      false
    }
  }

  private fun watchFreshness() {
    while (scope.isActive) {
      val (seen, deadline) = synchronized(gate) {
        val phase = states.value as? LinkState.Connected
        changes to (phase?.let { it.at + ConnectedWindowMs + 1L } ?: Long.MAX_VALUE)
      }
      clock.delayUntil(deadline) { changes != seen || !scope.isActive }
      synchronized(gate) {
        if (scope.isActive && changes == seen && deadline != Long.MAX_VALUE && clock.now() >= deadline) {
          states.value = LinkState.Retrying(clock.now())
        }
      }
    }
  }

  /** [applied] false keeps epoch and rev, so the next request asks for this pulse again. */
  private fun apply(now: Long, result: PulseFetch, requestedAt: Long, applied: Boolean): Long? {
    when (result) {
      is PulseFetch.Ok -> {
        failureIndex = 0
        awaitingChange = false
        val changed = epoch.isEmpty() || result.epoch != epoch || result.rev != rev
        if (applied) {
          if (result.epoch != epoch) {
            if (epoch.isNotEmpty()) retiredEpochs.add(epoch)
            epoch = result.epoch
          }
          rev = result.rev
        }
        val view = result.view
        val message = PulseMessage(
          result.epoch, result.rev, result.json, now, requestedAtNanos = requestedAt,
          stopPending = view?.stopPending == true, sending = view?.sending == true, view = view
        )
        // Connected comes before the heartbeat, which the session matches against it.
        states.value = LinkState.Connected(now)
        if (applied && changed) pulseFlow.tryEmit(message)
        heartbeatFlow.tryEmit(message)
        // A pulse that did not apply is asked for again after one interval, not in a tight loop.
        return if (applied) null else now + intervalMs.coerceIn(PulseIntervalMinMs, PulseIntervalMaxMs)
      }
      is PulseFetch.Unauthorized -> {
        running = false
        awaitingChange = true
        states.value = LinkState.Unpaired
        return null
      }
      PulseFetch.PinMismatch -> {
        running = false
        states.value = LinkState.PinMismatch
        return null
      }
      is PulseFetch.Status -> {
        val at = now + pulseRetryDelayMs(failureIndex, roll())
        failureIndex += 1
        states.value = LinkState.Retrying(at)
        return at
      }
      PulseFetch.TimedOut, PulseFetch.Reset -> {
        val at = now + pulseRetryDelayMs(failureIndex, roll())
        failureIndex += 1
        states.value = LinkState.Retrying(at)
        return at
      }
    }
  }
}

fun classifyPulseFailure(error: Throwable): PulseFetch {
  if (namedPinError(error) != null) return PulseFetch.PinMismatch
  val text = generateSequence(error) { it.cause }.joinToString(" ") { it.message.orEmpty() }.lowercase()
  if ("reset" in text || "broken pipe" in text || "connection abort" in text) return PulseFetch.Reset
  return PulseFetch.TimedOut
}

fun requestPulse(
  client: OkHttpClient, url: HttpUrl, query: PulseQuery, onPinMismatch: (String) -> Unit = {}
): PulseFetch = requestPulse(client, url, query, { true }, onPinMismatch)

fun httpPulseSource(client: OkHttpClient, url: HttpUrl, onPinMismatch: (String) -> Unit): PulseSource =
  object : PulseSource {
    override fun fetch(query: PulseQuery): PulseFetch = requestPulse(client, url, query, onPinMismatch)

    override fun fetch(query: PulseQuery, register: (Call) -> Boolean): PulseFetch =
      requestPulse(client, url, query, register, onPinMismatch)
  }

private fun requestPulse(
  client: OkHttpClient, url: HttpUrl, query: PulseQuery, register: (Call) -> Boolean, onPinMismatch: (String) -> Unit
): PulseFetch {
  val target = url.newBuilder()
    .addPathSegments("v4/pulse")
    .addQueryParameter("after", query.after.toString())
    .addQueryParameter("epoch", query.epoch)
    .addQueryParameter("interval", query.intervalMs.toString())
    .apply {
      if (query.heldId.isNotEmpty()) {
        addQueryParameter("held_id", query.heldId)
        addQueryParameter("held_bytes", query.heldBytes.toString())
        if (query.heldCheck.isNotEmpty()) addQueryParameter("held_check", query.heldCheck)
      }
      // The host then omits text the phone already holds at after, so send it only when after means applied.
      if (query.applied) addQueryParameter("applied", "1")
    }
    .build()
  // The host keeps the connection, so pulses reuse one TLS socket. A cancelled call drops its socket.
  val builder = Request.Builder().url(target).get()
  if (query.token.isNotEmpty()) builder.header("Authorization", "Bearer ${query.token}")
  return try {
    val call = client.newCall(builder.build())
    if (!register(call)) {
      call.cancel()
      return PulseFetch.Reset
    }
    call.execute().use { response ->
      when (response.code) {
        401, 403 -> PulseFetch.Unauthorized(response.code)
        200 -> decodePulse(response.body?.string().orEmpty())
        else -> PulseFetch.Status(response.code)
      }
    }
  } catch (error: Exception) {
    mismatchFingerprint(error)?.let(onPinMismatch)
    classifyPulseFailure(error)
  }
}

private fun decodePulse(json: String): PulseFetch {
  // Received is taken before the parse, so the lag overlay counts parsing as part of applying.
  val receivedAtMs = System.currentTimeMillis()
  val receivedAtNanos = System.nanoTime()
  val root = parseJson(json)
  val cursor = pulseCursor(root)
  if (cursor == null || root?.field("status") !is JsonValue.Obj ||
    root.field("conversation") !is JsonValue.Obj || root.field("plan") !is JsonValue.Obj) {
    return PulseFetch.Status(502)
  }
  val view = pulseViewOf(root, json, receivedAtMs, receivedAtNanos) ?: return PulseFetch.Status(502)
  return PulseFetch.Ok(cursor.first, cursor.second, json, view)
}

const val LagWindowMs = 120_000L
const val LagRateWindowMs = 5_000L
private const val LagSampleCap = 4096

/** Figures for the developer lag overlay. A lag or apply figure is -1 when no sample has it. */
data class LagFigures(
  /** Pulses in the window that carried `published_ms` and `server_time`. */
  val samples: Int = 0,
  val lastLagMs: Long = -1L,
  val medianLagMs: Long = -1L,
  val p95LagMs: Long = -1L,
  val lastApplyMs: Double = -1.0,
  val medianApplyMs: Double = -1.0,
  val pulsesPerSecond: Double = 0.0
) {
  fun describe(): String {
    val lag = if (samples == 0) "Lag  no published_ms yet"
    else "Lag  $lastLagMs ms · median $medianLagMs · p95 $p95LagMs (n=$samples)"
    val apply = if (lastApplyMs < 0.0) "Apply  none yet"
    else "Apply  ${"%.1f".format(lastApplyMs)} ms · median ${"%.1f".format(medianApplyMs)}"
    return "$lag\n$apply\nPulses  ${"%.1f".format(pulsesPerSecond)}/s"
  }
}

/**
 * Published-to-received lag, apply time and pulse rate for the pulses that changed, over [windowMs].
 *
 * The phone and host clocks differ by an unknown amount. Each pulse gives receive time minus `server_time`, which is
 * that difference plus the one-way trip. The smallest value in the window is the best estimate of the difference, so
 * a pulse's lag is its receive time, less that smallest offset, less `published_ms`. That keeps the host's hold
 * before answering and any transit jitter in the figure, and leaves out only the fastest one-way trip.
 */
class LagMeter(private val windowMs: Long = LagWindowMs, private val rateWindowMs: Long = LagRateWindowMs) {
  private class Sample(val atMs: Long, val offsetMs: Long?, val publishedMs: Long, val applyMs: Double)

  private val samples = ArrayDeque<Sample>()

  /** Notes one applied pulse. [appliedAtNanos] is [System.nanoTime] when the apply finished. */
  fun note(view: PulseView, appliedAtNanos: Long = System.nanoTime()) {
    val applyMs = if (view.receivedAtNanos == 0L) -1.0 else (appliedAtNanos - view.receivedAtNanos) / 1_000_000.0
    note(view.receivedAtMs, view.serverTimeMs, view.publishedMs, applyMs)
  }

  @Synchronized
  fun note(receivedAtMs: Long, serverTimeMs: Long, publishedMs: Long, applyMs: Double) {
    if (receivedAtMs <= 0L) return
    val offset = if (serverTimeMs > 0L && publishedMs > 0L) receivedAtMs - serverTimeMs else null
    samples.addLast(Sample(receivedAtMs, offset, publishedMs, applyMs))
    while (samples.size > LagSampleCap) samples.removeFirst()
    prune(receivedAtMs)
  }

  @Synchronized
  fun clear() = samples.clear()

  @Synchronized
  fun figures(nowMs: Long = System.currentTimeMillis()): LagFigures {
    prune(nowMs)
    if (samples.isEmpty()) return LagFigures()
    val timed = samples.filter { it.offsetMs != null }
    val bestOffset = timed.minOfOrNull { it.offsetMs!! } ?: 0L
    val lags = timed.map { (it.atMs - bestOffset - it.publishedMs).coerceAtLeast(0L) }
    val applies = samples.map { it.applyMs }.filter { it >= 0.0 }
    val recent = samples.count { it.atMs > nowMs - rateWindowMs }
    val sortedLags = lags.sorted()
    val sortedApplies = applies.sorted()
    return LagFigures(
      samples = lags.size,
      lastLagMs = lags.lastOrNull() ?: -1L,
      medianLagMs = nearestRank(sortedLags, 0.5) ?: -1L,
      p95LagMs = nearestRank(sortedLags, 0.95) ?: -1L,
      lastApplyMs = applies.lastOrNull() ?: -1.0,
      medianApplyMs = nearestRank(sortedApplies, 0.5) ?: -1.0,
      pulsesPerSecond = recent * 1000.0 / rateWindowMs
    )
  }

  private fun prune(nowMs: Long) {
    while (samples.isNotEmpty() && samples.first().atMs <= nowMs - windowMs) samples.removeFirst()
  }
}

/** Nearest-rank percentile of a sorted list, or null when it is empty. */
internal fun <T> nearestRank(sorted: List<T>, fraction: Double): T? {
  if (sorted.isEmpty()) return null
  val rank = kotlin.math.ceil(fraction * sorted.size).toInt().coerceIn(1, sorted.size)
  return sorted[rank - 1]
}
