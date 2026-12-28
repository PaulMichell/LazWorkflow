package computing.michell.monitor.net

/* Act on a pulse. Compare it with Room and fetch what differs.
   (c) 2026 Michell Computing.

   Three lanes. The pulse lane (SyncItem) accepts each pulse in order and runs
   the live item GETs, so a turn page cannot hold the open tail. The
   catalogue lane (SyncEngine) runs the body flush first, then outline,
   turn, document, list, approval and history reads. SyncPlan fetches status
   rows independently of large downloads. A resource key is in flight
   at most once. The pulse interval is the only cadence.

   A pulse writes Room only for a new epoch, conversation or title, or to
   save the cursor at most every 3 s. The live body is flushed about every
   500 ms while it grows, and when an item or the turn closes. The live
   outline is read again only when the card shape changes. The plan document
   is fetched only while the plan screen is open, and older history only
   when the reader scrolls to it. State that multiple lanes touch is read and
   written under lock; the rest belongs to one lane. */

import computing.michell.monitor.data.ConversationRow
import computing.michell.monitor.data.HostRow
import computing.michell.monitor.data.ImageRow
import computing.michell.monitor.data.ItemRow
import computing.michell.monitor.data.MonitorDatabase
import computing.michell.monitor.data.PlanCacheRow
import computing.michell.monitor.data.TurnRow
import java.util.ArrayDeque
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request

const val LiveTurnOutcome = "live"
internal const val StoredCopyShorter = "Stored copy is shorter."
const val TurnPageBytes = 512 * 1024
internal const val TaskCachePath = "\u0000tasks"

private const val RankItem = 0
/** A body flush is a Room write, not a read. It leads the catalogue lane, so no page can hold a turn-close write. */
private const val RankBodyFlush = 1
private const val RankOutline = 2
private const val RankTurns = 3
private const val RankPlan = 4
private const val RankLists = 5
private const val RankApproval = 6
private const val RankHistory = 7

private const val BodyFlushKey = "persist:live"

private const val TailCheckBytes = 64

private enum class FetchKind {
  ItemTail,
  LiveOutline,
  StoredTurn,
  TurnPage,
  Plan,
  PlanDocument,
  ConversationList,
  PlanList,
  TaskList,
  Approval,
  History,
  PersistBody
}

private const val BodyPersistMs = 500L
/** Longest gap before a moving pulse cursor is saved. Epoch and conversation changes are saved at once. */
private const val HostCursorPersistMs = 3_000L

private data class FetchJob(
  val key: String,
  val rank: Int,
  val url: String,
  val kind: FetchKind,
  val epoch: String,
  val conversationId: String,
  val turnId: String,
  val turnIndex: Int,
  val itemId: String,
  val planPath: String,
  val planEtag: String,
  val seq: Long,
  val forceBody: Boolean = false,
  val failures: Int = 0,
  val itemRevision: Long = 0,
  val itemBytes: Long = 0,
  /** For a live outline read: the card shape the pulse showed when it was queued. */
  val outlineShape: String = ""
)

private data class ReadRetry(val job: FetchJob, val dueAt: Long)

private data class LiveTurnRef(val id: String, val conversationId: String, val index: Int)

/** The live turn whose outline is in Room, and the card shape it was read for. */
private data class LiveOutlineRef(val turnId: String, val shape: String) {
  companion object {
    val None = LiveOutlineRef("", "")
  }
}

private class PulseNotice(val pulse: PulseView, val tail: LiveTailSnapshot)

private data class BodyFlush(
  val tail: LiveTailSnapshot,
  val epoch: String,
  val conversationId: String,
  val turnId: String,
  val turnIndex: Int
)

class SyncEngine(
  private val database: MonitorDatabase,
  private val client: OkHttpClient,
  private val baseUrl: HttpUrl,
  private val endpoint: String,
  private val token: String = "",
  private val clock: () -> Long = { System.currentTimeMillis() },
  private val retryClock: () -> Long = { TimeUnit.NANOSECONDS.toMillis(System.nanoTime()) }
) : AutoCloseable {
  /** When false, a scrolled-away reader does not pull item tails. */
  @Volatile var followHead: Boolean = true

  /** Gap item text, so the in-memory tail can paint and claim those bytes on the next pulse. */
  @Volatile var onLiveBody: (String, String, Long, Long) -> Unit = { _, _, _, _ -> }

  /** An item GET for a live block was queued (true), or has ended with no retry left (false). The tail counts a gap
      block as Catching up only while its fetch is open. Called without the engine lock, from either lane. */
  @Volatile var onLiveFetch: (String, Boolean) -> Unit = { _, _ -> }

  @Volatile var planScreenOpen: Boolean = false
    set(value) {
      field = value
      lock.withLock {
        if (!value) {
          openPlan = false
          pending.entries.removeAll { it.value.kind == FetchKind.PlanDocument }
          retries.entries.removeAll { it.value.job.kind == FetchKind.PlanDocument }
        } else {
          openPlan = true
        }
        ready.signalAll()
      }
    }

  private val dao = database.monitor()
  private val lock = ReentrantLock()
  private val ready = lock.newCondition()
  private val idle = lock.newCondition()
  /* Shared by the pulse lane (SyncItem) and the catalogue lane (SyncEngine). Read and written only under lock. */
  private val pulses = ArrayDeque<PulseNotice>()
  private val history = ArrayDeque<String>()
  private val pending = LinkedHashMap<String, FetchJob>()
  private val retries = LinkedHashMap<String, ReadRetry>()
  private val inflight = HashSet<String>()
  private var closed = false
  private var busy = false
  private var openPlan = false
  private var jobSeq = 0L
  private var accepting = 0
  /** Stored reads that came back shorter than the held tail, by turn id. */
  private val storedShortTries = HashMap<String, Int>()
  /** The last pulse tail and its turn. The pulse lane writes them; a stored read compares with them. */
  private var heldTail = LiveTailSnapshot.Empty
  private var heldTurnId = ""
  /** The chat [heldTail] was streamed in. Owned by the pulse lane. */
  private var heldConversationId = ""
  /** The live body waiting for the persist job. The pulse lane puts it; the catalogue lane takes it. */
  private var queuedFlush: BodyFlush? = null
  /** A flush asked for while the last one runs. `finish` queues it again, so the newest body is never dropped. */
  private var flushDirty: FetchJob? = null
  /** The live turn seen on the last pulse. The catalogue lane clears it once the stored line is in Room. */
  private var watchingLive: LiveTurnRef? = null
  /** Finished live turns whose stored line has not been read yet. */
  private val awaitingStored = LinkedHashMap<String, LiveTurnRef>()
  /** Written by the catalogue lane after an outline read, cleared by the pulse lane on an epoch change. */
  private var liveOutline = LiveOutlineRef.None

  /** Written under lock by the pulse lane. Volatile so either lane may read it without the lock. */
  @Volatile private var latestPulse: PulseView? = null
  /** Written by the catalogue lane after a body flush, read by the pulse lane for the cadence. */
  @Volatile private var lastBodyWriteAt = Long.MIN_VALUE / 4
  /** Set by a test to see an exception that a lane would otherwise swallow. */
  @Volatile internal var onLaneFault: (Throwable) -> Unit = {}
  /** One line for each read that failed or was turned away, each lane fault, and each fallback. The session keeps the
      newest lines for the incident ring in Settings. Called from either lane, without the engine lock. */
  @Volatile var onIncident: (String) -> Unit = {}
  /** Set by a test: called once a pulse has been accepted, and when a body flush has taken its body. */
  @Volatile internal var onPulseAccepted: () -> Unit = {}
  @Volatile internal var onBodyFlush: () -> Unit = {}

  /** Owned by the pulse lane: bodies remembered for a suffix read. Item reads run on the same lane. */
  private val heldBodies = HashMap<String, String>()
  /** Owned by the pulse lane: the revision each live block was last fetched at, so a gap block is fetched once. */
  private val gapFetched = HashMap<String, Long>()
  private var watchingConversationId = ""
  /** Owned by the pulse lane: conversations already checked for turns stored without a place. */
  private val placesChecked = HashSet<String>()
  /** Pulse cursor and shown conversation, owned by the pulse lane. Room is written only when they change. */
  private var cursorLoaded = false
  private var cursorEpoch = ""
  private var cursorRev = 0L
  private var cursorSavedRev = 0L
  private var cursorSavedAt = Long.MIN_VALUE / 4
  /** The open plan as Room has it. Null until the desktop has said which, if any. */
  private var savedPlanPath: String? = null
  private var shownConversationId = ""
  private var shownConversationTitle = ""
  /* Catalogue validators. The catalogue lane writes them after a read and the pulse lane compares with them, so each
     is one volatile reference. A stale read only queues a read that answers 304 or rewrites the same row. */
  @Volatile private var conversationsEtag = ""
  @Volatile private var plansEtag = ""
  @Volatile private var tasksEtag = ""
  @Volatile private var approvalFetchedId = ""
  @Volatile private var approvalBody = ""
  @Volatile private var knownPlanPath = ""
  @Volatile private var knownPlanEtag = ""
  @Volatile private var documentForEtag = ""

  private val thread = Thread(::loop, "SyncEngine").apply {
    isDaemon = true
    start()
  }

  private val planThread = Thread(::planLoop, "SyncPlan").apply {
    isDaemon = true
    start()
  }

  private val itemThread = Thread(::itemLoop, "SyncItem").apply {
    isDaemon = true
    start()
  }

  /** Parses [json] and queues it. The session passes the view the pulse thread already parsed instead. */
  fun onPulse(json: String, tail: LiveTailSnapshot = LiveTailSnapshot.Empty) {
    onPulse(parsePulse(json) ?: return, tail)
  }

  fun onPulse(pulse: PulseView, tail: LiveTailSnapshot = LiveTailSnapshot.Empty) {
    lock.withLock {
      pulses.addLast(PulseNotice(pulse, tail))
      ready.signalAll()
    }
  }

  /** An unchanged heartbeat only makes due retries runnable. It never scans Room or schedules history. */
  fun onHeartbeat(epoch: String, rev: Long, receivedAt: Long = retryClock()) {
    lock.withLock {
      val pulse = latestPulse ?: return
      if (closed || pulse.epoch != epoch || pulse.rev != rev) return
      var queued = false
      val entries = retries.values.iterator()
      while (entries.hasNext()) {
        val retry = entries.next()
        if (retry.dueAt > receivedAt) continue
        pending[retry.job.key] = retry.job.copy(seq = jobSeq++)
        entries.remove()
        queued = true
      }
      if (queued) ready.signalAll()
    }
  }

  /** Last GET /v4/approval body. Empty when the pulse has no approval id. */
  fun approvalDetail(): String = approvalBody

  /** Older pages of a conversation. Not scheduled from a pulse. */
  fun scrollToHistory(conversationId: String) {
    if (conversationId.isEmpty()) return
    lock.withLock {
      history.addLast(conversationId)
      ready.signalAll()
    }
  }

  fun awaitIdle(timeoutMs: Long = 5_000): Boolean {
    val deadline = System.currentTimeMillis() + timeoutMs
    lock.withLock {
      while (!closed && (busy || accepting > 0 || pulses.isNotEmpty() || history.isNotEmpty() || pending.isNotEmpty() || inflight.isNotEmpty() || openPlan)) {
        val left = deadline - System.currentTimeMillis()
        if (left <= 0L) return false
        idle.await(left, TimeUnit.MILLISECONDS)
      }
      return true
    }
  }

  override fun close() {
    lock.withLock {
      closed = true
      ready.signalAll()
      idle.signalAll()
    }
    thread.join(2_000)
    itemThread.join(2_000)
    planThread.join(2_000)
  }

  private fun loop() {
    while (true) {
      val historyId = lock.withLock {
        if (closed) return
        history.pollFirst()
      }
      if (historyId != null) {
        try {
          scheduleHistory(historyId)
        } catch (error: Exception) {
          // The scroll can be repeated.
          laneFault(error)
        }
        continue
      }
      if (lock.withLock { openPlan }) {
        lock.withLock { openPlan = false; busy = true }
        try {
          scheduleShownPlan()
        } catch (error: Exception) {
          // The next pulse fetches the document if it is still missing.
          laneFault(error)
        }
        continue
      }
      val job = lock.withLock {
        if (closed) return
        if (openPlan) return@withLock null
        val next = nextCatalogue()
        if (next == null) {
          if (pulses.isEmpty() && history.isEmpty() && !catalogueBusy()) {
            busy = false
            idle.signalAll()
            ready.await()
          } else {
            ready.await(50, TimeUnit.MILLISECONDS)
          }
          null
        } else {
          take(next)
        }
      }
      if (job == null) continue
      finish(job)
    }
  }

  /** Accepts pulses and runs gap fetches. A catalogue read cannot hold either. */
  private fun itemLoop() {
    while (true) {
      val notice = lock.withLock {
        if (closed) return
        val next = pulses.pollFirst()
        if (next != null) accepting += 1
        next
      }
      if (notice != null) {
        try {
          acceptPulse(notice.pulse, notice.tail)
          onPulseAccepted()
        } catch (error: Exception) {
          // A bad pulse is ignored. The next one still shows any real difference.
          laneFault(error)
        } finally {
          lock.withLock {
            accepting -= 1
            idle.signalAll()
          }
        }
        continue
      }
      val job = lock.withLock {
        if (closed) return
        if (pulses.isNotEmpty()) null
        else {
          val next = nextItem()
          if (next == null) {
            ready.await()
            null
          } else take(next)
        }
      }
      if (job == null) continue
      finish(job)
    }
  }

  private fun take(job: FetchJob): FetchJob {
    pending.remove(job.key)
    inflight += job.key
    busy = true
    return job
  }

  private fun finish(job: FetchJob) {
    var retry = false
    var fetchEnded = false
    try {
      if (job.failures == 0 || retryStillNeeded(job)) retry = !runJob(job)
    } catch (error: Exception) {
      retry = true
      laneFault(error)
    } finally {
      lock.withLock {
        inflight -= job.key
        // A pulse can arrive while the catalogue thread is still reading the previous revision.
        val current = latestPulse
        if (!closed && current != null && current.planPath == job.planPath &&
          (current.epoch != job.epoch || current.planEtag != job.planEtag)) {
          if (job.kind == FetchKind.Plan) want(planJob(current), replace = true)
          if (job.kind == FetchKind.PlanDocument && planScreenOpen) want(documentJob(current), replace = true)
        }
        val again = if (job.key == BodyFlushKey) flushDirty.also { flushDirty = null } else null
        if (again != null && !closed) {
          // The rerun takes the newest queued body, so it also covers a failed one.
          retries.remove(job.key)
          pending[job.key] = again.copy(seq = jobSeq++)
        } else if (retry && !closed && retryMatches(job, latestPulse)) {
          val delay = pulseRetryDelayMs(job.failures, 999)
          retries[job.key] = ReadRetry(job.copy(failures = (job.failures + 1).coerceAtMost(4)), retryClock() + delay)
        }
        fetchEnded = isItem(job) && !itemFetchOpen(job.itemId)
        idle.signalAll()
        ready.signalAll()
      }
      if (fetchEnded) onLiveFetch(job.itemId, false)
      if (retry && job.key != BodyFlushKey) onIncident("retry ${job.kind} ${job.url.substringAfter("/v4/")} (failure ${job.failures + 1})")
      // The stored line of a watched turn comes only from its single-turn read. When that has failed twice, read the
      // conversation page as well, the way a restart would, so the turn is not left missing until one.
      if (retry && job.kind == FetchKind.StoredTurn && job.failures >= 1 && job.conversationId.isNotEmpty()) {
        val from = storedCount(job.conversationId)
        onIncident("fallback: turn ${job.turnId.takeLast(8)} not stored, reading the page from $from")
        want(turnPageJob(job.conversationId, from, job.epoch))
      }
    }
  }

  private fun laneFault(error: Throwable) {
    onLaneFault(error)
    onIncident("fault ${error.javaClass.simpleName}: ${error.message.orEmpty().take(160)}")
  }

  /** Under lock: an item GET for this block is queued, waiting to retry, or running. */
  private fun itemFetchOpen(itemId: String): Boolean {
    val keys = arrayOf("item:$itemId", "item:$itemId:close")
    return keys.any { key -> key in pending || key in retries || key in inflight }
  }

  /** Queues an item GET for a live block. The tail hears of it first, so a fetch that finishes at once cannot leave
      the block marked open. A job that want keeps as already queued, running, or backing off is still open. */
  private fun wantLiveItem(job: FetchJob, respectRetry: Boolean = false) {
    onLiveFetch(job.itemId, true)
    want(job, respectRetry = respectRetry)
  }

  private fun planLoop() {
    while (true) {
      val job = lock.withLock {
        if (closed) return
        val next = pending.values.firstOrNull { it.kind == FetchKind.Plan }
        if (next == null) {
          ready.await()
          null
        } else take(next)
      }
      if (job != null) finish(job)
    }
  }

  private fun nextCatalogue(): FetchJob? {
    return pending.values
      .filter { !isItem(it) && it.kind != FetchKind.Plan }
      .filter { job ->
        // Start the document only after its rows, so closing the tab can still cancel it.
        job.kind != FetchKind.PlanDocument ||
          ("plan:${job.planPath}" !in pending && "plan:${job.planPath}" !in inflight)
      }
      .minWithOrNull(compareBy<FetchJob> { it.rank }.thenBy { it.seq })
  }

  private fun nextItem(): FetchJob? {
    return pending.values
      .filter { isItem(it) }
      .minWithOrNull(compareBy<FetchJob> { it.rank }.thenBy { it.seq })
  }

  private fun isItem(job: FetchJob): Boolean =
    job.kind == FetchKind.ItemTail

  private fun catalogueBusy(): Boolean {
    if (pending.values.any { !isItem(it) }) return true
    return inflight.any { key -> pending[key]?.let { !isItem(it) } == true || !key.startsWith("item:") }
  }

  private fun acceptPulse(pulse: PulseView, tail: LiveTailSnapshot) {
    loadCursor()
    if (cursorEpoch == pulse.epoch && pulse.rev < cursorRev) return
    val epochChanged = cursorEpoch.isNotEmpty() && cursorEpoch != pulse.epoch
    // A token pulse changes only rev. The cursor reaches Room every few seconds, on an epoch change, or with a
    // conversation change, so the projection is not invalidated on every pulse.
    val conversationChanged = pulse.conversationId != shownConversationId
    val titleChanged = pulse.conversationTitle.isNotEmpty() && pulse.conversationTitle != shownConversationTitle
    val now = clock()
    val saveCursor = epochChanged || cursorEpoch.isEmpty() ||
      (pulse.rev != cursorSavedRev && now - cursorSavedAt >= HostCursorPersistMs)
    // A closed plan is remembered too, or the next offline start would show one from the cache. An assistant window that
    // is not open also sends no path, and says nothing about the plan.
    val planKnown = pulse.planPath.isNotEmpty() || pulse.root.field("status")?.bool("available") == true
    val planChanged = planKnown && pulse.planPath != savedPlanPath
    cursorEpoch = pulse.epoch
    cursorRev = pulse.rev
    if (saveCursor || conversationChanged || titleChanged || planChanged)
    inTransaction {
      if (saveCursor) {
        saveHost(pulse.epoch, pulse.rev)
        cursorSavedRev = pulse.rev
        cursorSavedAt = now
      }
      if (planChanged) {
        dao.updateHostPlan(endpoint, pulse.planPath)
        savedPlanPath = pulse.planPath
      }
      if (conversationChanged || titleChanged) ensureConversation(pulse.conversationId, pulse.conversationTitle)
      if (conversationChanged) dao.selectCurrentConversation(endpoint, pulse.conversationId)
      shownConversationId = pulse.conversationId
      if (pulse.conversationTitle.isNotEmpty()) shownConversationTitle = pulse.conversationTitle
    }
    if (epochChanged) {
      heldBodies.clear()
      gapFetched.clear()
    }
    val endedFetches = lock.withLock {
      if (epochChanged) {
        liveOutline = LiveOutlineRef.None
        storedShortTries.clear()
        heldTail = LiveTailSnapshot.Empty
        heldTurnId = ""
        queuedFlush = null
      }
      latestPulse = pulse
      val dropped = retries.values.map { it.job }.filter { !retryMatches(it, pulse) }
      dropped.forEach { retries.remove(it.key) }
      val stale = pending.values.filter { it.failures > 0 && !retryMatches(it, pulse) }
      stale.forEach { pending.remove(it.key) }
      (dropped + stale).filter { isItem(it) && !itemFetchOpen(it.itemId) }.map { it.itemId }.distinct()
    }
    endedFetches.forEach { onLiveFetch(it, false) }
    knownPlanPath = pulse.planPath
    knownPlanEtag = pulse.planEtag
    schedule(pulse, epochChanged, tail)
    noteLiveBody(pulse, tail)
  }

  /** Reads the saved cursor once. Later pulses compare with memory, not Room. */
  private fun loadCursor() {
    if (cursorLoaded) return
    cursorLoaded = true
    val host = dao.host(endpoint) ?: return
    cursorEpoch = host.lastEpoch
    cursorRev = host.lastRev
    cursorSavedRev = host.lastRev
    savedPlanPath = host.planPath
  }

  private fun retryMatches(job: FetchJob, pulse: PulseView?): Boolean {
    if (job.kind == FetchKind.PlanDocument && !planScreenOpen) return false
    if (pulse == null) return true
    if (job.epoch.isNotEmpty() && job.epoch != pulse.epoch) return false
    return when (job.kind) {
      FetchKind.ItemTail -> followHead && job.turnId == pulse.liveTurnId
      FetchKind.LiveOutline -> job.turnId == pulse.liveTurnId
      FetchKind.Plan, FetchKind.PlanDocument -> job.planPath == pulse.planPath && job.planEtag == pulse.planEtag
      FetchKind.ConversationList -> job.planEtag == pulse.listConversations
      FetchKind.PlanList -> job.planEtag == pulse.listPlans
      FetchKind.TaskList -> job.planEtag == pulse.listTasks
      FetchKind.Approval -> job.planEtag == pulse.approvalId
      else -> true
    }
  }

  private fun retryStillNeeded(job: FetchJob): Boolean {
    if (!retryMatches(job, latestPulse)) return false
    return when (job.kind) {
      FetchKind.StoredTurn -> !storedLineReady(job.turnId, job.conversationId)
      FetchKind.TurnPage, FetchKind.History -> job.turnIndex == 0 || storedCount(job.conversationId) <= job.turnIndex
      else -> true
    }
  }

  private fun schedule(pulse: PulseView, epochChanged: Boolean, tail: LiveTailSnapshot) {
    val conversationId = pulse.conversationId
    val stored = if (conversationId.isEmpty()) 0 else storedCount(conversationId)
    val watched = lock.withLock { watchingLive }
    val finishedLive = watched?.takeIf { it.id != pulse.liveTurnId || it.conversationId != conversationId }
    val becomingStored = finishedLive?.conversationId == conversationId
    val itemId = pulse.liveItemId
    if (pulse.liveTurnId != null && itemId != null && followHead && itemNeedsFetch(pulse, epochChanged, tail)) {
      rememberCursor(itemId, tail)
      wantLiveItem(itemJob(pulse))
    }
    scheduleGapBlocks(pulse, tail)
    val shape = if (pulse.liveTurnId == null) "" else outlineShape(pulse)
    if (pulse.liveTurnId != null && outlineDiffers(pulse, epochChanged, shape)) {
      want(outlineJob(pulse, shape), replace = true)
    }
    if (finishedLive != null && !storedLineReady(finishedLive.id, finishedLive.conversationId)) {
      lock.withLock { awaitingStored[finishedLive.id] = finishedLive }
    }
    retryAwaitingStored(pulse)
    val missing = pulse.turnCount - stored - if (becomingStored) 1 else 0
    val switched = conversationId.isNotEmpty() && watchingConversationId.isNotEmpty() &&
      watchingConversationId != conversationId
    // The pulse etag is not the stored-page etag. Fetch by the server cursor, not by comparing those hashes.
    if (conversationId.isNotEmpty() && (epochChanged || switched || missing > 0)) {
      val from = if (epochChanged || switched) 0 else stored
      want(turnPageJob(pulse, from))
    }
    if (conversationId.isNotEmpty() && placesChecked.add(conversationId) &&
      dao.countMisplacedTurns(endpoint, conversationId, LiveTurnOutcome) > 0) {
      // Turns an older host stored at its in-flight marker. Reading from 0 moves each to its place.
      onIncident("repair: reading ${conversationId.take(8)} from 0 to place misplaced turns")
      want(turnPageJob(pulse, 0))
    }
    if (conversationId.isNotEmpty()) watchingConversationId = conversationId
    if (pulse.planPath.isNotEmpty() && planDiffers(pulse)) want(planJob(pulse))
    if (pulse.planPath.isNotEmpty() && planScreenOpen && documentDiffers(pulse)) want(documentJob(pulse))
    if (pulse.listConversations != conversationsEtag) {
      want(listJob(pulse, FetchKind.ConversationList, "list:conversations", "conversations", pulse.listConversations))
    }
    if (pulse.listPlans != plansEtag) want(listJob(pulse, FetchKind.PlanList, "list:plans", "plans", pulse.listPlans))
    if (pulse.listTasks != tasksEtag) want(listJob(pulse, FetchKind.TaskList, "list:tasks", "tasks", pulse.listTasks))
    val approvalId = pulse.approvalId
    if (approvalId != null && approvalId != approvalFetchedId) want(approvalJob(pulse, approvalId))
    if (approvalId == null) {
      approvalFetchedId = ""
      approvalBody = ""
    }
    val nextLive = pulse.liveTurnId?.takeIf { conversationId.isNotEmpty() }
      ?.let { LiveTurnRef(it, conversationId, pulse.liveTurnIndex) }
    lock.withLock { watchingLive = nextLive }
  }

  /** A current pulse tail is not fetched. more, or a gap with no text, is one item GET. */
  private fun itemNeedsFetch(pulse: PulseView, epochChanged: Boolean, tail: LiveTailSnapshot): Boolean {
    val itemId = pulse.liveItemId ?: return false
    val item = pulse.item(itemId) ?: return itemTailDiffers(pulse, epochChanged)
    val held = tail.blocks.firstOrNull { it.id == itemId }
    if (item.more || (item.gap && item.text.isNullOrEmpty())) return true
    if (held == null) return itemTailDiffers(pulse, epochChanged)
    val revision = item.revision.takeIf { it > 0L } ?: pulse.liveItemRev
    val announced = item.bytes.takeIf { it > 0L } ?: pulse.liveItemBytes
    return held.revision != revision || held.bytes != announced || held.heldBytes.toLong() != announced
  }

  /** A block too large for the pulse comes as a gap with no text on every pulse until it is fetched. Each such block
      is fetched once at its revision. The running item is left to [itemNeedsFetch]. */
  private fun scheduleGapBlocks(pulse: PulseView, tail: LiveTailSnapshot) {
    gapFetched.keys.retainAll(tail.blocks.mapTo(HashSet()) { it.id })
    val turnId = pulse.liveTurnId ?: return
    if (!followHead || tail.turnId != turnId) return
    for (block in tail.blocks) {
      if (!block.gap || block.id == pulse.liveItemId) continue
      if ((gapFetched[block.id] ?: -1L) >= block.revision) continue
      wantLiveItem(itemJob(block.id, pulse.epoch, pulse.conversationId, turnId, pulse.liveTurnIndex, block.revision,
        block.bytes), respectRetry = true)
    }
  }

  private fun rememberCursor(itemId: String, tail: LiveTailSnapshot) {
    val body = tail.blocks.firstOrNull { it.id == itemId }?.body ?: return
    if (body.isNotEmpty()) heldBodies[itemId] = body
  }

  private fun itemTailDiffers(pulse: PulseView, epochChanged: Boolean): Boolean {
    val itemId = pulse.liveItemId ?: return false
    val row = dao.item(itemId) ?: return true
    return epochChanged || !bodyIsCurrent(row, pulse.epoch, pulse.liveItemRev)
  }

  private fun bodyIsCurrent(row: ItemRow?, epoch: String, revision: Long): Boolean =
    row?.epoch == epoch && row.bodyRevision?.let { it >= revision } == true

  /** Outline rows are read once per live turn and again when a card appears, closes, or is renamed. */
  private fun outlineDiffers(pulse: PulseView, epochChanged: Boolean, shape: String): Boolean {
    if (epochChanged) return true
    val known = lock.withLock { liveOutline }
    return known.turnId != pulse.liveTurnId || known.shape != shape
  }

  private fun planDiffers(pulse: PulseView): Boolean {
    val row = dao.plan(endpoint, pulse.planPath) ?: return true
    return row.etag != pulse.planEtag
  }

  private fun documentDiffers(pulse: PulseView): Boolean {
    if (documentForEtag != pulse.planEtag) return true
    val row = dao.plan(endpoint, pulse.planPath) ?: return true
    return row.documentText.isEmpty() || row.etag != pulse.planEtag
  }

  private fun scheduleHistory(conversationId: String) {
    val from = storedCount(conversationId)
    want(FetchJob(
      key = "history:$conversationId:$from",
      rank = RankHistory,
      url = resource("v4", "conversations", conversationId, "turns",
        query = listOf("from" to from.toString(), "max_bytes" to TurnPageBytes.toString())),
      kind = FetchKind.History,
      epoch = dao.host(endpoint)?.lastEpoch ?: "",
      conversationId = conversationId,
      turnId = "",
      turnIndex = from,
      itemId = "",
      planPath = "",
      planEtag = "",
      seq = 0L
    ))
  }

  private fun scheduleShownPlan() {
    if (!planScreenOpen || knownPlanPath.isEmpty()) return
    val epoch = dao.host(endpoint)?.lastEpoch ?: ""
    want(FetchJob("plan:$knownPlanPath", RankPlan, resource("v4", "plan"), FetchKind.Plan, epoch, "", "", 0, "",
      knownPlanPath, knownPlanEtag, 0L, forceBody = true), replace = true)
    want(FetchJob("plan-document:$knownPlanPath", RankPlan, resource("v4", "plan", "document"), FetchKind.PlanDocument,
      epoch, "", "", 0, "", knownPlanPath, knownPlanEtag, 0L, forceBody = true), replace = true)
  }

  private fun itemJob(pulse: PulseView): FetchJob =
    itemJob(pulse.liveItemId.orEmpty(), pulse.epoch, pulse.conversationId, pulse.liveTurnId.orEmpty(),
      pulse.liveTurnIndex, pulse.liveItemRev, pulse.liveItemBytes)

  private fun itemJob(itemId: String, epoch: String, conversationId: String, turnId: String, turnIndex: Int,
                      revision: Long, bytes: Long): FetchJob {
    return FetchJob("item:$itemId", RankItem, resource("v4", "items", itemId), FetchKind.ItemTail,
      epoch, conversationId, turnId, turnIndex, itemId, "", "", 0L, itemRevision = revision, itemBytes = bytes)
  }

  private fun outlineJob(pulse: PulseView, shape: String): FetchJob {
    val turnId = pulse.liveTurnId.orEmpty()
    // The pulse tail paints text and cards. This read only keeps the prompt, mode and card rows in Room.
    return FetchJob("turn:$turnId:outline", RankOutline,
      resource("v4", "turns", turnId, query = listOf("bodies" to "0")), FetchKind.LiveOutline,
      pulse.epoch, pulse.conversationId, turnId, pulse.liveTurnIndex, "", "", "", 0L, outlineShape = shape)
  }

  private fun storedLineReady(turnId: String, conversationId: String): Boolean {
    val row = dao.turn(turnId) ?: return false
    return row.host == endpoint && row.conversationId == conversationId &&
      row.outcome != LiveTurnOutcome && row.etag.isNotEmpty()
  }

  private fun retryAwaitingStored(pulse: PulseView) {
    // A copy, so the Room reads below run without the lock while the catalogue lane may finish a turn.
    val turns = lock.withLock { awaitingStored.values.toList() }
    for (turn in turns) {
      if (turn.id == pulse.liveTurnId) continue
      if (storedLineReady(turn.id, turn.conversationId)) {
        lock.withLock { if (awaitingStored[turn.id] == turn) awaitingStored.remove(turn.id) }
        continue
      }
      want(FetchJob("turn:${turn.id}:stored", RankTurns, resource("v4", "turns", turn.id, query = listOf("bodies" to "1")),
        FetchKind.StoredTurn, pulse.epoch, turn.conversationId, turn.id, turn.index, "", "", "", 0L))
    }
  }

  private fun turnPageJob(pulse: PulseView, from: Int): FetchJob {
    return FetchJob("turns:${pulse.conversationId}:$from", RankTurns,
      resource("v4", "conversations", pulse.conversationId, "turns",
        query = listOf("from" to from.toString(), "max_bytes" to TurnPageBytes.toString())),
      FetchKind.TurnPage, pulse.epoch, pulse.conversationId, "", from, "", "", "", 0L)
  }

  private fun planJob(pulse: PulseView): FetchJob {
    return FetchJob("plan:${pulse.planPath}", RankPlan, resource("v4", "plan"), FetchKind.Plan,
      pulse.epoch, pulse.conversationId, "", 0, "", pulse.planPath, pulse.planEtag, 0L)
  }

  private fun documentJob(pulse: PulseView): FetchJob {
    return FetchJob("plan-document:${pulse.planPath}", RankPlan, resource("v4", "plan", "document"), FetchKind.PlanDocument,
      pulse.epoch, pulse.conversationId, "", 0, "", pulse.planPath, pulse.planEtag, 0L)
  }

  private fun listJob(pulse: PulseView, kind: FetchKind, key: String, segment: String, etag: String): FetchJob {
    return FetchJob(key, RankLists, resource("v4", segment), kind, pulse.epoch, pulse.conversationId, "", 0, "", "", etag, 0L)
  }

  private fun approvalJob(pulse: PulseView, approvalId: String): FetchJob {
    return FetchJob("approval:$approvalId", RankApproval, resource("v4", "approval"), FetchKind.Approval,
      pulse.epoch, pulse.conversationId, "", 0, "", "", approvalId, 0L)
  }

  private fun want(job: FetchJob, replace: Boolean = false, respectRetry: Boolean = false) {
    lock.withLock {
      if (job.key in inflight) {
        // The running flush may already have taken its body. Mark it dirty so finish runs it once more.
        if (job.key == BodyFlushKey) flushDirty = job
        return
      }
      val queued = pending[job.key]
      val changedPlan = (job.kind == FetchKind.Plan || job.kind == FetchKind.PlanDocument) && queued?.planEtag != job.planEtag
      if (!replace && !changedPlan && queued != null && queued.epoch == job.epoch && queued.itemRevision >= job.itemRevision) return
      if (respectRetry && retries[job.key]?.job?.let { it.epoch == job.epoch && it.itemRevision >= job.itemRevision } == true) return
      val failed = retries.remove(job.key)?.job
      val failures = if (failed?.epoch == job.epoch && failed.url == job.url && failed.planEtag == job.planEtag) failed.failures else 0
      pending[job.key] = job.copy(seq = jobSeq++, failures = failures)
      ready.signalAll()
    }
  }

  private fun runJob(job: FetchJob): Boolean {
    if (job.kind == FetchKind.ItemTail) return fetchItem(job)
    if (job.kind == FetchKind.PersistBody) return persistLiveBody()
    val answer = httpGet(job.url, validatorFor(job)) ?: return false.also {
      onIncident("no answer ${job.kind} ${job.url.substringAfter("/v4/")}")
    }
    if (answer.code == 304) return true
    if (answer.code !in 200..299) {
      onIncident("HTTP ${answer.code} ${job.kind} ${job.url.substringAfter("/v4/")}")
      return !retryableReadStatus(answer.code)
    }
    val body = answer.body
    inTransaction {
      when (job.kind) {
        FetchKind.ItemTail -> error("Item jobs are handled before reading an outline.")
        FetchKind.LiveOutline -> applyOutline(job, body)
        FetchKind.StoredTurn -> applyStoredTurn(job, body)
        FetchKind.TurnPage, FetchKind.History -> applyTurnPage(job, body)
        FetchKind.Plan -> applyPlan(job, body)
        FetchKind.PlanDocument -> if (planScreenOpen) applyDocument(job, body)
        FetchKind.ConversationList -> applyConversationList(job, body)
        FetchKind.PlanList -> applyPlanList(job, body)
        FetchKind.TaskList -> applyTaskList(job, body)
        FetchKind.Approval -> applyApproval(job, body)
        FetchKind.PersistBody -> error("A body flush does not read the catalogue.")
      }
    }
    // An idle pulse can arrive before the final stored body is visible.
    return job.kind != FetchKind.StoredTurn || lock.withLock { job.turnId !in awaitingStored }
  }

  private fun retryableReadStatus(code: Int): Boolean = code in 500..599 || code == 404 || code == 408 || code == 429

  private fun fetchItem(job: FetchJob): Boolean {
    if (storedLineReady(job.turnId, job.conversationId)) return true
    val row = dao.item(job.itemId)
    if (job.kind == FetchKind.ItemTail && bodyIsCurrent(row, job.epoch, job.itemRevision)) {
      val held = row?.body.orEmpty()
      gapFetched[job.itemId] = maxOf(row?.bodyRevision ?: 0L, job.itemRevision)
      if (held.isNotEmpty()) onLiveBody(job.itemId, held, row?.bodyRevision ?: job.itemRevision, row?.byteLength ?: utf8Size(held).toLong())
      return true
    }
    val remembered = heldBodies[job.itemId]
    val roomBody = row?.takeIf { it.epoch == job.epoch }?.body.orEmpty()
    val prior = if (remembered != null && utf8Size(remembered) >= utf8Size(roomBody)) remembered else roomBody
    val bytes = prior.toByteArray(Charsets.UTF_8)
    // A matched cursor is enough. A revision jump with that cursor is still a suffix.
    var from = if (job.itemBytes > bytes.size && bytes.size >= TailCheckBytes) bytes.size else 0
    while (true) {
      val query = if (from == 0) listOf("from" to "0")
        else listOf("from" to from.toString(), "check" to monitorHash(bytes, from - TailCheckBytes, TailCheckBytes))
      val url = resource("v4", "items", job.itemId, query = query)
      val answer = httpGet(url, "") ?: return false.also { onIncident("no answer item ${job.itemId.takeLast(8)}") }
      if (answer.code !in 200..299) {
        onIncident("HTTP ${answer.code} item ${job.itemId.takeLast(8)}")
        return !retryableReadStatus(answer.code)
      }

      val parsed = parseTail(answer.body) ?: return false
      if (parsed.id != job.itemId || parsed.rev < job.itemRevision) return false
      if (from > 0 && parsed.start != 0 &&
        (!bodyPositionMatches(from, parsed.start) || parsed.totalBytes <= from)) {
        from = 0
        continue
      }
      if (!bodyPositionMatches(from, parsed.start)) return false
      val merged = mergeTail(prior, parsed.start, parsed.text)
      if ((parsed.start + parsed.text.toByteArray(Charsets.UTF_8).size).toLong() != parsed.totalBytes ||
        merged.toByteArray(Charsets.UTF_8).size.toLong() != parsed.totalBytes) {
        if (from == 0) return false
        from = 0
        continue
      }
      inTransaction { applyItem(job, parsed, merged) }
      // Item reads run on the pulse lane, which owns gapFetched.
      gapFetched[job.itemId] = parsed.rev
      onLiveBody(job.itemId, merged, parsed.rev, parsed.totalBytes)
      return true
    }
  }

  /** Room gets the live body on close, or about every 500 ms while it grows. Not on each pulse. */
  private fun noteLiveBody(pulse: PulseView, tail: LiveTailSnapshot) {
    // Only this lane writes the held tail, so the copy taken here is still current when it is replaced below.
    val (priorTail, priorTurnId) = lock.withLock { heldTail to heldTurnId }
    val closedId = pulse.closedTurn
    val turnClosed = priorTurnId.isNotEmpty() && (closedId == priorTurnId || pulse.liveTurnId != priorTurnId)
    val itemClosed = priorTail.blocks.any { previous ->
      previous.state.equals("running", ignoreCase = true) &&
        tail.blocks.none { it.id == previous.id && it.state.equals("running", ignoreCase = true) }
    }
    val grew = tail.blocks.any { block ->
      val previous = priorTail.blocks.firstOrNull { it.id == block.id }
      block.heldBytes > (previous?.heldBytes ?: 0)
    }
    val flush = when {
      turnClosed && priorTail.blocks.any { it.body.isNotEmpty() } ->
        // The turn may have closed by a switch of chat, and this pulse then names the next one.
        BodyFlush(priorTail, pulse.epoch, heldConversationId.ifEmpty { pulse.conversationId }, priorTurnId, priorTail.turnIndex)
      (itemClosed || (grew && clock() - lastBodyWriteAt >= BodyPersistMs)) && tail.blocks.any { it.body.isNotEmpty() } ->
        BodyFlush(tail, pulse.epoch, pulse.conversationId, tail.turnId.ifEmpty { pulse.liveTurnId.orEmpty() }, tail.turnIndex)
      else -> null
    }
    val queued = flush != null && flush.turnId.isNotEmpty() && flush.conversationId.isNotEmpty()
    lock.withLock {
      heldTail = tail
      heldTurnId = tail.turnId.ifEmpty { pulse.liveTurnId.orEmpty() }
      heldConversationId = pulse.conversationId
      if (queued) queuedFlush = flush
    }
    if (flush == null || !queued) return
    want(FetchJob(
      BodyFlushKey, RankBodyFlush, "", FetchKind.PersistBody, flush.epoch, flush.conversationId,
      flush.turnId, flush.turnIndex, "", "", "", 0L
    ), replace = true)
  }

  private fun persistLiveBody(): Boolean {
    val flush = lock.withLock { queuedFlush.also { queuedFlush = null } } ?: return true
    onBodyFlush()
    inTransaction {
      // A stored line replaces live rows. A flush that reaches Room after it must not put live text back.
      if (storedLineReady(flush.turnId, flush.conversationId)) return@inTransaction
      ensureConversation(flush.conversationId)
      ensureTurn(flush.turnId, flush.conversationId, flush.turnIndex, LiveTurnOutcome)
      flush.tail.blocks.forEachIndexed { index, block ->
        if (block.body.isEmpty()) return@forEachIndexed
        val existing = dao.item(block.id)
        if (existing != null && existing.turnId != flush.turnId) return@forEachIndexed
        val bytes = block.heldBytes.toLong()
        if (existing != null && existing.epoch == flush.epoch && (existing.bodyRevision ?: 0L) >= block.revision &&
          existing.byteLength >= bytes) return@forEachIndexed
        dao.replaceItem(ItemRow(
          id = block.id,
          turnId = flush.turnId,
          ordinal = existing?.ordinal ?: index,
          kind = block.kind.ifEmpty { existing?.kind ?: "note" },
          state = block.state.ifEmpty { existing?.state ?: "running" },
          title = block.title.ifEmpty { existing?.title.orEmpty() },
          toolName = block.toolName.ifEmpty { existing?.toolName.orEmpty() },
          body = block.body,
          revision = block.revision,
          epoch = flush.epoch,
          byteLength = bytes,
          durationMs = existing?.durationMs ?: 0,
          bodyRevision = block.revision
        ))
      }
    }
    lastBodyWriteAt = clock()
    return true
  }

  private fun applyItem(job: FetchJob, parsed: ParsedTail, merged: String) {
    if (storedLineReady(job.turnId, job.conversationId)) return
    val existing = dao.item(job.itemId)
    if (existing != null && existing.turnId != job.turnId) return
    ensureConversation(job.conversationId)
    ensureTurn(job.turnId, job.conversationId, job.turnIndex, LiveTurnOutcome)
    val ordinal = existing?.ordinal ?: ((dao.items(job.turnId).lastOrNull()?.ordinal ?: -1) + 1)
    dao.replaceItem(ItemRow(
      id = job.itemId,
      turnId = job.turnId,
      ordinal = ordinal,
      kind = existing?.kind ?: "answer",
      state = parsed.state.ifEmpty { existing?.state ?: "running" },
      title = existing?.title ?: "",
      toolName = existing?.toolName ?: "",
      body = merged,
      revision = parsed.rev,
      epoch = job.epoch,
      byteLength = parsed.totalBytes,
      durationMs = existing?.durationMs ?: 0,
      bodyRevision = parsed.rev
    ))
  }

  private fun applyOutline(job: FetchJob, body: String) {
    val parsed = parseTurn(body) ?: return
    if (parsed.id.isNotEmpty() && parsed.id != job.turnId) return
    ownTurn(job.turnId)
    if (storedLineReady(job.turnId, job.conversationId)) return
    ensureConversation(job.conversationId)
    saveTurn(TurnRow(
      id = job.turnId,
      conversationId = job.conversationId,
      index = job.turnIndex,
      etag = parsed.etag,
      prompt = parsed.prompt,
      mode = parsed.mode,
      createdAt = parsed.createdAt,
      outcome = LiveTurnOutcome,
      duration = 0,
      errorText = parsed.error,
      clientCommandId = parsed.clientCommandId,
      host = endpoint
    ))
    mergeOutlineItems(job, job.turnId, parsed.items)
    // An outline read queued before an epoch change does not stand for the new epoch.
    lock.withLock {
      if (latestPulse?.epoch == job.epoch) liveOutline = LiveOutlineRef(job.turnId, job.outlineShape)
    }
  }

  /** The running item and each live card: id, kind, state, title and tool. Text and revisions are not part of it. */
  private fun outlineShape(pulse: PulseView): String {
    if (!pulse.hasLive) return ""
    val head = if (pulse.liveItemId == null && pulse.liveItemKind.isEmpty() && pulse.liveItemState.isEmpty()) ""
      else listOf(pulse.liveItemId.orEmpty(), pulse.liveItemKind, pulse.liveItemState).joinToString("\u0000")
    return head + "\n" + pulse.items.joinToString("\n") { item ->
      listOf(item.id, item.kind, item.state, item.title, item.toolName).joinToString("\u0000")
    }
  }

  private fun applyStoredTurn(job: FetchJob, body: String) {
    val parsed = parseTurn(body) ?: return onIncident("stored ${job.turnId.takeLast(8)}: body did not parse")
    val turnId = parsed.id.ifEmpty { job.turnId }
    if (parsed.live || parsed.etag.isEmpty() || turnId != job.turnId) {
      return onIncident("stored ${job.turnId.takeLast(8)}: turned away (live=${parsed.live}, etag=${parsed.etag.isNotEmpty()}, " +
        "id=${turnId.takeLast(8)})")
    }
    val existing = ownTurn(turnId)
    if (existing != null && existing.conversationId == job.conversationId &&
      existing.etag == parsed.etag && existing.outcome != LiveTurnOutcome) {
      finishStoredTurn(turnId, job.conversationId)
      return
    }
    val held = frozenTailBytes(turnId)
    val stored = parsed.items.sumOf { utf8Size(it.body.orEmpty()) }
    if (held > 0 && stored < held) {
      val tries = lock.withLock { ((storedShortTries[turnId] ?: 0) + 1).also { storedShortTries[turnId] = it } }
      onIncident("stored ${turnId.takeLast(8)}: $stored bytes, shorter than the $held held (try $tries)")
      if (tries < 2) return
      keepFrozenTail(turnId, job, parsed.etag)
      finishStoredTurn(turnId, job.conversationId)
      return
    }
    lock.withLock { storedShortTries.remove(turnId) }
    ensureConversation(job.conversationId)
    dao.deleteItemsForTurn(turnId)
    saveTurn(TurnRow(
      id = turnId,
      conversationId = job.conversationId,
      index = existing?.takeIf { it.conversationId == job.conversationId }?.index ?: job.turnIndex,
      etag = parsed.etag,
      prompt = parsed.prompt,
      mode = parsed.mode,
      createdAt = parsed.createdAt,
      outcome = if (parsed.error.isEmpty()) "" else "failed",
      duration = existing?.duration ?: 0,
      errorText = parsed.error,
      clientCommandId = parsed.clientCommandId.ifEmpty { existing?.clientCommandId ?: "" },
      host = endpoint
    ))
    writeItems(turnId, parsed.items, job.epoch)
    ensureConversation(job.conversationId, turnCount = storedCount(job.conversationId))
    finishStoredTurn(turnId, job.conversationId)
  }

  private fun finishStoredTurn(turnId: String, conversationId: String) {
    lock.withLock {
      if (awaitingStored[turnId]?.conversationId == conversationId) awaitingStored.remove(turnId)
      storedShortTries.remove(turnId)
      val watched = watchingLive
      if (watched?.id == turnId && watched.conversationId == conversationId) watchingLive = null
    }
  }

  private fun frozenBlocks(turnId: String): List<LiveTailBlock> {
    val (flush, tail) = lock.withLock { queuedFlush to heldTail }
    if (flush?.turnId == turnId) return flush.tail.blocks
    if (tail.closedTurnId == turnId && tail.closedBlocks.isNotEmpty()) return tail.closedBlocks
    if (tail.turnId == turnId) return tail.blocks
    return emptyList()
  }

  private fun frozenTailBytes(turnId: String): Int = frozenBlocks(turnId).sumOf { it.heldBytes }

  /** The stored line was short twice. Keep the words already read and say so quietly. */
  private fun keepFrozenTail(turnId: String, job: FetchJob, etag: String) {
    val blocks = frozenBlocks(turnId)
    ensureConversation(job.conversationId)
    ensureTurn(turnId, job.conversationId, job.turnIndex, "")
    val existing = dao.turn(turnId) ?: return
    saveTurn(existing.copy(etag = etag, outcome = "", errorText = StoredCopyShorter))
    val roomBytes = dao.items(turnId).sumOf { utf8Size(it.body) }
    val held = blocks.sumOf { it.heldBytes }
    if (held == 0 || roomBytes >= held) return
    dao.deleteItemsForTurn(turnId)
    blocks.forEachIndexed { index, block ->
      if (block.body.isEmpty()) return@forEachIndexed
      dao.replaceItem(ItemRow(
        id = block.id,
        turnId = turnId,
        ordinal = index,
        kind = block.kind.ifEmpty { "note" },
        state = block.state.ifEmpty { "done" },
        title = block.title,
        toolName = block.toolName,
        body = block.body,
        revision = block.revision,
        epoch = job.epoch,
        byteLength = block.heldBytes.toLong(),
        bodyRevision = block.revision
      ))
    }
  }

  private fun applyTurnPage(job: FetchJob, body: String) {
    val page = parseTurnPage(body) ?: return
    val conversationId = job.conversationId
    if (page.id.isNotEmpty() && page.id != conversationId) return
    ensureConversation(conversationId)
    page.turns.forEachIndexed { offset, parsed ->
      val existing = ownTurn(parsed.id)
      val index = page.from + offset
      if (existing != null && existing.conversationId == conversationId && existing.etag.isNotEmpty() && existing.etag == parsed.etag) {
        // The same text in the wrong place, from a host that sent the in-flight marker. Move it; keep its items.
        if (existing.index != index) saveTurn(existing.copy(index = index))
        if (!parsed.live) finishStoredTurn(parsed.id, conversationId)
        return@forEachIndexed
      }
      dao.deleteItemsForTurn(parsed.id)
      saveTurn(TurnRow(
        id = parsed.id,
        conversationId = conversationId,
        index = index,
        etag = parsed.etag,
        prompt = parsed.prompt,
        mode = parsed.mode,
        createdAt = parsed.createdAt,
        outcome = if (parsed.live) LiveTurnOutcome else if (parsed.error.isEmpty()) "" else "failed",
        duration = 0,
        errorText = parsed.error,
        clientCommandId = parsed.clientCommandId,
        host = endpoint
      ))
      writeItems(parsed.id, parsed.items, job.epoch)
      if (!parsed.live && parsed.etag.isNotEmpty()) finishStoredTurn(parsed.id, conversationId)
    }
    val stored = storedCount(conversationId)
    val nextFrom = page.next
    val caughtUp = nextFrom == null
    val etag = if (caughtUp && page.etag.isNotEmpty()) page.etag else dao.conversation(endpoint, conversationId)?.etag ?: ""
    val count = if (caughtUp && page.turns.isEmpty()) page.from else stored
    ensureConversation(conversationId, etag = etag, turnCount = count)
    if (nextFrom != null) want(turnPageJob(conversationId, nextFrom, job.epoch))
  }

  private fun turnPageJob(conversationId: String, from: Int, epoch: String): FetchJob {
    return FetchJob("turns:$conversationId:$from", RankTurns,
      resource("v4", "conversations", conversationId, "turns",
        query = listOf("from" to from.toString(), "max_bytes" to TurnPageBytes.toString())),
      FetchKind.TurnPage, epoch, conversationId, "", from, "", "", "", 0L)
  }

  private fun applyPlan(job: FetchJob, body: String) {
    val parsed = parseJson(body) ?: return
    ensureHost(job.epoch, dao.host(endpoint)?.lastRev ?: 0L)
    val etag = parsed.text("etag").ifEmpty { job.planEtag }
    val existing = dao.plan(endpoint, job.planPath)
    val document = if (documentForEtag == etag) existing?.documentText.orEmpty() else ""
    if (documentForEtag != etag) documentForEtag = ""
    dao.replacePlan(PlanCacheRow(
      endpoint,
      parsed.text("path").ifEmpty { job.planPath },
      parsed.text("title"),
      etag,
      rawJsonField(body, "rows").ifEmpty { "[]" },
      document
    ))
  }

  private fun applyDocument(job: FetchJob, body: String) {
    ensureHost(job.epoch, dao.host(endpoint)?.lastRev ?: 0L)
    val existing = dao.plan(endpoint, job.planPath)
    dao.replacePlan(PlanCacheRow(
      endpoint,
      job.planPath,
      existing?.title ?: "",
      // Only the rows response can certify the cached item statuses.
      existing?.etag.orEmpty(),
      existing?.rowsJson ?: "[]",
      body
    ))
    documentForEtag = job.planEtag
  }

  private fun applyPlanList(job: FetchJob, body: String) {
    plansEtag = job.planEtag
    val root = parseJson(body) ?: return
    val rows = if (root is JsonValue.Arr) root.values else root.array("items")
    ensureHost(job.epoch, dao.host(endpoint)?.lastRev ?: 0L)
    for (row in rows) {
      val path = row.text("path")
      if (path.isEmpty() || path == TaskCachePath) continue
      val existing = dao.plan(endpoint, path)
      dao.replacePlan(PlanCacheRow(
        endpoint,
        path,
        row.text("title").ifEmpty { existing?.title ?: "" },
        existing?.etag ?: "",
        existing?.rowsJson ?: "[]",
        existing?.documentText ?: ""
      ))
    }
  }

  private fun applyTaskList(job: FetchJob, body: String) {
    tasksEtag = job.planEtag
    val parsed = parseJson(body)
    val items = if (parsed is JsonValue.Arr) body else rawJsonField(body, "items").ifEmpty { "[]" }
    ensureHost(job.epoch, dao.host(endpoint)?.lastRev ?: 0L)
    dao.replacePlan(PlanCacheRow(endpoint, TaskCachePath, "", job.planEtag, items, ""))
  }

  private fun applyApproval(job: FetchJob, body: String) {
    val id = parseJson(body)?.text("id").orEmpty()
    if (id.isNotEmpty() && id != job.planEtag) return
    approvalFetchedId = job.planEtag
    approvalBody = body
  }

  private fun applyConversationList(job: FetchJob, body: String) {
    val root = parseJson(body) ?: return
    val rows = when (root) {
      is JsonValue.Arr -> root.values
      else -> root.array("conversations")
    }
    ensureHost(job.epoch, dao.host(endpoint)?.lastRev ?: 0L)
    for (row in rows) {
      val id = row.text("id")
      if (id.isEmpty()) continue
      val existing = dao.conversation(endpoint, id)
      val createdAt = parseMonitorTime(row.text("created_at"))
      // The listed etag is the one the turns page has. Storing it here would claim turns the phone has not read, and
      // the page read that follows would be answered 304. Only a turns page may write it.
      if (existing == null) {
        dao.replaceConversation(ConversationRow(
          id, endpoint, row.text("title"), "", 0, false, createdAt.takeIf { it > 0L } ?: clock()
        ))
      } else if (id == job.conversationId) {
        ensureConversation(id, row.text("title"))
      } else {
        ensureConversation(id, row.text("title"), turnCount = row.int("turn_count"))
      }
      if (createdAt > 0L) dao.dateConversation(endpoint, id, createdAt)
    }
    conversationsEtag = job.planEtag
  }

  private fun mergeOutlineItems(job: FetchJob, turnId: String, items: List<ParsedItem>) {
    val previous = dao.items(turnId).associateBy { it.id }
    val seen = HashSet<String>()
    items.forEachIndexed { ordinal, item ->
      seen += item.id
      val old = previous[item.id]
      val keepBody = bodyIsCurrent(old, job.epoch, item.revision) || item.body == null
      val body = if (keepBody) old?.body.orEmpty() else item.body.orEmpty()
      val bodyRevision = if (keepBody) old?.bodyRevision else item.revision
      val bodyEpoch = if (keepBody) old?.epoch.orEmpty() else job.epoch
      dao.replaceItem(ItemRow(
        id = item.id,
        turnId = turnId,
        ordinal = ordinal,
        kind = item.kind.ifEmpty { old?.kind ?: "" },
        state = item.state.ifEmpty { old?.state ?: "" },
        title = item.title.ifEmpty { old?.title ?: "" },
        toolName = item.toolName.ifEmpty { old?.toolName ?: "" },
        body = body,
        revision = item.revision,
        epoch = bodyEpoch,
        byteLength = item.bytes,
        durationMs = if (item.durationMs > 0) item.durationMs else old?.durationMs ?: 0,
        bodyRevision = bodyRevision
      ))
      rememberImages(turnId, item)
      // The pulse only names one item. A missed body may now belong to an older block of this live turn.
      if (followHead && latestPulse?.liveTurnId == turnId &&
        (item.bytes > 0 || body.isNotEmpty()) && (bodyEpoch != job.epoch || bodyRevision == null || bodyRevision < item.revision)) {
        wantLiveItem(itemJob(item.id, job.epoch, job.conversationId, turnId, job.turnIndex, item.revision, item.bytes),
          respectRetry = true)
      }
    }
    val activeId = latestPulse?.liveItemId
    fun removed(id: String): Boolean = id !in seen && id != activeId
    for (old in previous.values) if (removed(old.id)) dao.deleteItem(old.id)
    lock.withLock {
      pending.entries.removeAll { (_, fetch) -> fetch.turnId == turnId && fetch.itemId.isNotEmpty() && removed(fetch.itemId) }
      retries.entries.removeAll { (_, retry) ->
        val fetch = retry.job
        fetch.turnId == turnId && fetch.itemId.isNotEmpty() && removed(fetch.itemId)
      }
    }
  }

  private fun writeItems(turnId: String, items: List<ParsedItem>, epoch: String) {
    items.forEachIndexed { ordinal, item ->
      dao.replaceItem(ItemRow(
        id = item.id,
        turnId = turnId,
        ordinal = ordinal,
        kind = item.kind,
        state = item.state,
        title = item.title,
        toolName = item.toolName,
        body = item.body.orEmpty(),
        revision = item.revision,
        epoch = epoch,
        byteLength = item.bytes.takeIf { it > 0L } ?: item.body.orEmpty().toByteArray(Charsets.UTF_8).size.toLong(),
        durationMs = item.durationMs,
        bodyRevision = item.body?.let { item.revision }
      ))
      rememberImages(turnId, item)
    }
  }

  private fun rememberImages(turnId: String, item: ParsedItem) {
    val keep = item.images.map { it.id }.filter { it.isNotEmpty() }.toSet()
    val stale = dao.imagesForItem(item.id).filter { it.id !in keep }.map { it.id }
    if (stale.isNotEmpty()) dao.deleteImages(stale)
    for (image in item.images) {
      if (image.id.isEmpty()) continue
      val existing = dao.image(image.id)
      dao.replaceImage(ImageRow(
        image.id, turnId, item.id, image.name.ifEmpty { existing?.name ?: "" },
        existing?.size ?: 0L, existing?.localPath ?: "", existing?.modifiedAt ?: clock()
      ))
    }
  }

  /** The cached turn, if this endpoint holds it. A turn id is unique, so one cached under another endpoint came from the
      same desktop at an old address, or from a copy of its project. The connected desktop is serving it, so the old copy
      goes. Keeping it instead left the chat empty here, since a turn has one row. The other endpoint reads it again. */
  private fun ownTurn(turnId: String): TurnRow? {
    val existing = dao.turn(turnId) ?: return null
    if (existing.host == endpoint) return existing
    dao.deleteTurn(turnId)
    return null
  }

  private fun ensureTurn(turnId: String, conversationId: String, index: Int, outcome: String) {
    if (turnId.isEmpty() || ownTurn(turnId) != null) return
    dao.replaceTurn(TurnRow(turnId, conversationId, placedIndex(index, conversationId, outcome), "", "", "", 0L, outcome, 0,
      "", "", endpoint))
  }

  private fun saveTurn(row: TurnRow) {
    val existing = dao.turn(row.id)
    val index = placedIndex(row.index, row.conversationId, row.outcome)
    if (existing == null) {
      dao.replaceTurn(row.copy(index = index, host = endpoint))
    } else {
      dao.updateTurn(row.id, row.conversationId, index, row.etag, row.prompt, row.mode, row.createdAt, row.outcome,
        row.duration, row.errorText, row.clientCommandId)
    }
  }

  /** The screen places and keys stored turns by index. An older host sends -2 for the in-flight turn. The live row may
      keep it, since the screen puts a negative live turn last, but a finished turn without a place goes after the
      stored turns: by then the pages are read, and the row is not yet counted among them. */
  private fun placedIndex(index: Int, conversationId: String, outcome: String): Int = when {
    index >= 0 || outcome == LiveTurnOutcome -> index
    conversationId.isEmpty() -> 0
    else -> storedCount(conversationId)
  }

  private fun ensureConversation(id: String, title: String = "", etag: String? = null, turnCount: Int? = null) {
    if (id.isEmpty()) return
    ensureHost(dao.host(endpoint)?.lastEpoch ?: "", dao.host(endpoint)?.lastRev ?: 0L)
    val existing = dao.conversation(endpoint, id)
    if (existing == null) {
      dao.replaceConversation(ConversationRow(id, endpoint, title, etag.orEmpty(), turnCount ?: 0, false, clock()))
    } else {
      val nextTitle = title.ifEmpty { existing.title }
      val nextEtag = etag ?: existing.etag
      val nextCount = turnCount ?: existing.turnCount
      if (nextTitle != existing.title || nextEtag != existing.etag || nextCount != existing.turnCount) {
        dao.updateConversation(endpoint, id, nextTitle, nextEtag, nextCount)
      }
    }
  }

  private fun saveHost(epoch: String, rev: Long) {
    val existing = dao.host(endpoint)
    if (existing == null) dao.replaceHost(HostRow(endpoint, "", endpoint, epoch, rev))
    else if (existing.lastEpoch != epoch || existing.lastRev != rev) dao.updateHostCursor(endpoint, epoch, rev)
  }

  private fun ensureHost(epoch: String, rev: Long) {
    if (dao.host(endpoint) == null) dao.replaceHost(HostRow(endpoint, "", endpoint, epoch, rev))
  }

  private fun storedCount(conversationId: String): Int {
    return dao.countStoredTurns(endpoint, conversationId, LiveTurnOutcome)
  }

  private fun inTransaction(block: () -> Unit) {
    dao.write(block)
  }

  /** Empty unless the phone holds the turns the etag stands for. An earlier app stored the listed etag without them. */
  private fun storedPageEtag(conversationId: String): String {
    val row = dao.conversation(endpoint, conversationId) ?: return ""
    val stored = storedCount(conversationId)
    return if (stored > 0 && stored >= row.turnCount) row.etag else ""
  }

  private fun validatorFor(job: FetchJob): String {
    if (job.forceBody) return ""
    return when (job.kind) {
      FetchKind.TurnPage, FetchKind.History ->
        if (job.turnIndex == 0) storedPageEtag(job.conversationId) else ""
      FetchKind.ConversationList -> conversationsEtag
      FetchKind.Plan -> dao.plan(endpoint, job.planPath)?.etag.orEmpty()
      FetchKind.PlanDocument -> if (documentForEtag.isNotEmpty() && documentForEtag == job.planEtag) job.planEtag else ""
      else -> ""
    }
  }

  private fun httpGet(url: String, validator: String): HttpRead? {
    val builder = Request.Builder().url(url).get()
    if (token.isNotEmpty()) builder.header("Authorization", "Bearer $token")
    if (validator.isNotEmpty()) builder.header("If-None-Match", "\"$validator\"")
    return try {
      client.newCall(builder.build()).execute().use { response ->
        val body = if (response.isSuccessful) response.body?.string().orEmpty() else ""
        HttpRead(response.code, body)
      }
    } catch (error: Exception) {
      null
    }
  }

  private fun resource(vararg segments: String, query: List<Pair<String, String>> = emptyList()): String {
    val builder = baseUrl.newBuilder()
    for (segment in segments) builder.addPathSegment(segment)
    for ((key, value) in query) builder.addQueryParameter(key, value)
    return builder.build().toString()
  }
}

private class HttpRead(val code: Int, val body: String)

internal fun monitorHash(bytes: ByteArray, start: Int = 0, count: Int = bytes.size - start): String {
  var hash = 14695981039346656037uL
  val prime = 1099511628211uL
  val end = (start + count).coerceAtMost(bytes.size)
  var index = start.coerceAtLeast(0)
  while (index < end) {
    hash = hash xor bytes[index].toUByte().toULong()
    hash *= prime
    index += 1
  }
  return hash.toString(16).padStart(16, '0')
}

internal fun mergeTail(existing: String, start: Int, text: String): String {
  if (start <= 0) return text
  val bytes = existing.toByteArray(Charsets.UTF_8)
  if (start > bytes.size) return text
  var end = start
  while (end > 0 && end < bytes.size && (bytes[end].toInt() and 0xC0) == 0x80) end -= 1
  return bytes.copyOfRange(0, end).toString(Charsets.UTF_8) + text
}

/** A full replacement uses start 0. A tail must be the requested offset, or at most three bytes earlier for a UTF-8 boundary. */
internal fun bodyPositionMatches(requestedFrom: Int, returnedStart: Int): Boolean {
  if (returnedStart < 0) return false
  if (returnedStart == 0) return true
  if (requestedFrom <= 0 || returnedStart > requestedFrom) return false
  return requestedFrom - returnedStart <= 3
}

internal fun parseMonitorTime(text: String): Long {
  if (text.isEmpty()) return 0L
  return try {
    java.time.Instant.parse(text).toEpochMilli()
  } catch (error: Exception) {
    0L
  }
}

/** One `live.items` entry. [text] is null when the pulse left the body out. */
data class PulseItem(
  val id: String,
  val kind: String,
  val state: String,
  val title: String,
  val toolName: String,
  val revision: Long,
  val bytes: Long,
  val start: Int,
  val text: String?,
  val gap: Boolean,
  val more: Boolean
)

/** One pulse, parsed once on the pulse thread. The tail, the engine, the heartbeat and the projection all read this,
    not the JSON text. Not a data class: equality would compare whole bodies. */
class PulseView internal constructor(
  val epoch: String,
  val rev: Long,
  val conversationId: String,
  val conversationTitle: String,
  val conversationEtag: String,
  val turnCount: Int,
  val liveTurnId: String?,
  val liveTurnIndex: Int,
  val liveTurnRev: Long,
  val liveItemId: String?,
  val liveItemKind: String,
  val liveItemState: String,
  val liveItemRev: Long,
  val liveItemBytes: Long,
  val planPath: String,
  val planEtag: String,
  val listConversations: String,
  val listPlans: String,
  val listTasks: String,
  val approvalId: String?,
  /** True when the pulse has a `live` object, even one with no turn id. */
  val hasLive: Boolean,
  val closedTurn: String,
  val liveCommandId: String,
  val canSend: Boolean,
  val stopPending: Boolean,
  val sending: Boolean,
  val items: List<PulseItem>,
  /** The parsed document, for status, plan and approval fields this view does not name. */
  internal val root: JsonValue,
  /** The text it was parsed from, for the watch bridge and the saved pulse. Not parsed again. */
  val json: String,
  /** `server_time` in Unix milliseconds: the host clock when this answer was encoded. Zero when absent. */
  val serverTimeMs: Long = 0L,
  /** `published_ms`: the host clock when the encoded snapshot was published. Zero from an older host. */
  val publishedMs: Long = 0L,
  /** The phone clock when the body had been read, before it was parsed. */
  val receivedAtMs: Long = 0L,
  /** [System.nanoTime] at the same moment, for the apply time. Zero when unknown. */
  val receivedAtNanos: Long = 0L
) {
  fun item(id: String): PulseItem? = items.firstOrNull { it.id == id }
}

internal fun parsePulse(json: String): PulseView? = parseJson(json)?.let { root -> pulseViewOf(root, json) }

internal fun pulseViewOf(
  root: JsonValue, json: String, receivedAtMs: Long = System.currentTimeMillis(), receivedAtNanos: Long = 0L
): PulseView? {
  if (root !is JsonValue.Obj) return null
  val conversation = root.field("conversation")
  val liveObj = root.field("live") as? JsonValue.Obj
  val itemObj = liveObj?.field("item") as? JsonValue.Obj
  val plan = root.field("plan")
  val lists = root.field("lists")
  val approval = root.field("approval") as? JsonValue.Obj
  val status = root.field("status")
  val items = liveObj?.array("items").orEmpty().mapNotNull { value ->
    val item = value as? JsonValue.Obj ?: return@mapNotNull null
    val id = item.text("id")
    if (id.isEmpty()) return@mapNotNull null
    PulseItem(
      id = id,
      kind = item.text("kind"),
      state = item.text("state"),
      title = item.text("title"),
      toolName = item.text("tool_name"),
      revision = item.long("revision"),
      bytes = item.long("bytes"),
      start = item.int("start"),
      text = if (item.field("text") == null) null else item.text("text"),
      gap = item.bool("gap"),
      more = item.bool("more")
    )
  }
  return PulseView(
    epoch = root.text("epoch"),
    rev = root.long("rev"),
    conversationId = conversation?.text("id") ?: "",
    conversationTitle = conversation?.text("title") ?: "",
    conversationEtag = conversation?.text("etag") ?: "",
    turnCount = conversation?.int("turn_count") ?: 0,
    liveTurnId = liveObj?.text("turn_id")?.ifEmpty { null },
    liveTurnIndex = liveObj?.int("turn_index") ?: 0,
    liveTurnRev = liveObj?.long("rev") ?: 0L,
    liveItemId = itemObj?.text("id")?.ifEmpty { null },
    liveItemKind = itemObj?.text("kind") ?: "",
    liveItemState = itemObj?.text("state") ?: "",
    liveItemRev = itemObj?.long("rev") ?: 0L,
    liveItemBytes = itemObj?.long("bytes") ?: 0L,
    planPath = plan?.text("path") ?: "",
    planEtag = plan?.text("etag") ?: "",
    listConversations = lists?.text("conversations") ?: "",
    listPlans = lists?.text("plans") ?: "",
    listTasks = lists?.text("tasks") ?: "",
    approvalId = approval?.text("id")?.ifEmpty { null },
    hasLive = liveObj != null,
    closedTurn = root.text("closed_turn"),
    liveCommandId = liveObj?.text("client_command_id").orEmpty(),
    canSend = status?.bool("can_send") == true,
    stopPending = status?.bool("stop_pending") == true,
    sending = status?.bool("sending") == true,
    items = items,
    root = root,
    json = json,
    serverTimeMs = parseMonitorTime(root.text("server_time")),
    publishedMs = root.long("published_ms"),
    receivedAtMs = receivedAtMs,
    receivedAtNanos = receivedAtNanos
  )
}

internal data class ParsedImage(val id: String, val name: String)

internal data class ParsedItem(
  val id: String,
  val kind: String,
  val state: String,
  val title: String,
  val toolName: String,
  val revision: Long,
  val bytes: Long,
  val body: String?,
  val durationMs: Int = 0,
  val images: List<ParsedImage> = emptyList()
)

internal data class ParsedTurn(
  val id: String,
  val etag: String,
  val live: Boolean,
  val mode: String,
  val prompt: String,
  val createdAt: Long,
  val error: String,
  val clientCommandId: String,
  val items: List<ParsedItem>
)

internal data class ParsedTurnPage(
  val id: String,
  val etag: String,
  val from: Int,
  val turns: List<ParsedTurn>,
  val next: Int?
)

internal data class ParsedTail(
  val id: String,
  val rev: Long,
  val state: String,
  val totalBytes: Long,
  val start: Int,
  val text: String
)

internal fun parseTurn(json: String): ParsedTurn? {
  val root = parseJson(json) ?: return null
  return turnFrom(root)
}

internal fun parseTurnPage(json: String): ParsedTurnPage? {
  val root = parseJson(json) ?: return null
  val next = root.field("next")
  return ParsedTurnPage(
    id = root.text("id"),
    etag = root.text("etag"),
    from = root.int("from"),
    turns = root.array("turns").mapNotNull { value -> if (value is JsonValue.Obj) turnFrom(value) else null },
    next = if (next == null || next is JsonValue.Null) null else next.asLong(-1L).toInt().takeIf { it >= 0 }
  )
}

internal fun parseTail(json: String): ParsedTail? {
  val root = parseJson(json) ?: return null
  return ParsedTail(root.text("id"), root.long("rev"), root.text("state"), root.long("total_bytes"), root.int("start"), root.text("text"))
}

private fun turnFrom(root: JsonValue): ParsedTurn {
  return ParsedTurn(
    id = root.text("id"),
    etag = root.text("etag"),
    live = root.bool("live"),
    mode = root.text("mode"),
    prompt = root.text("prompt"),
    createdAt = parseMonitorTime(root.text("created_at")),
    error = root.text("error"),
    clientCommandId = root.text("client_command_id"),
    items = itemsOf(root)
  )
}

private fun itemsOf(root: JsonValue): List<ParsedItem> {
  val items = root.array("items").map { item ->
    ParsedItem(
      id = item.text("id"),
      kind = item.text("kind"),
      state = item.text("state"),
      title = item.text("title"),
      toolName = item.text("tool_name").ifEmpty { item.text("tool") },
      revision = item.long("rev"),
      bytes = item.long("bytes"),
      body = if (item.field("body") == null) null else item.text("body"),
      durationMs = item.int("duration_ms"),
      images = item.array("images").map { image -> ParsedImage(image.text("id"), image.text("name")) }.filter { it.id.isNotEmpty() }
    )
  }.toMutableList()
  val answer = root.text("answer").ifEmpty { root.text("response") }
  if (answer.isNotEmpty() && items.none { it.kind.equals("answer", ignoreCase = true) }) {
    val id = root.text("id").ifEmpty { "answer" } + "#answer"
    items += ParsedItem(id, "answer", "done", "", "", 0L, answer.toByteArray(Charsets.UTF_8).size.toLong(), answer)
  }
  val thinking = root.text("thinking")
  if (thinking.isNotEmpty() && items.none { it.kind.equals("thinking", ignoreCase = true) }) {
    val id = root.text("id").ifEmpty { "thinking" } + "#thinking"
    items += ParsedItem(id, "thinking", "done", "", "", 0L, thinking.toByteArray(Charsets.UTF_8).size.toLong(), thinking)
  }
  return items
}
