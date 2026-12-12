package computing.michell.monitor.net

/* Commands, the outbox, and offline prompts (c) 2026 Michell Computing.

   Every action is written down with one id, then sent. Stop, steer, stop
   plan and approval go straight to the network and fail visibly if the link
   is down. One drain owns prompt POSTs and retries uncertain replies with
   the original command id when the host is ready. */

import computing.michell.monitor.data.HostRow
import computing.michell.monitor.data.MonitorDatabase
import computing.michell.monitor.data.OutboxFailed
import computing.michell.monitor.data.OutboxPending
import computing.michell.monitor.data.OutboxRow
import computing.michell.monitor.data.OutboxSending
import computing.michell.monitor.data.OutboxSent
import computing.michell.monitor.protocol.jsonQuote
import computing.michell.monitor.protocol.monitorCommandRequest
import java.io.IOException
import java.util.UUID
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import okhttp3.HttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

private val PromptTypes = setOf("send", "run_task")
private val JsonMedia = "application/json; charset=utf-8".toMediaType()

data class CommandResult(
  val id: String,
  val type: String,
  val ok: Boolean,
  val state: String,
  val reason: String,
  val message: String,
  val turnId: String
)

data class SaveQuestion(val id: String, val type: String, val text: String)

class CommandSender(
  private val database: MonitorDatabase,
  private val client: OkHttpClient,
  private val baseUrl: HttpUrl,
  private val endpoint: String,
  private val token: String = "",
  private val clock: () -> Long = { System.currentTimeMillis() },
  private val newId: () -> String = { UUID.randomUUID().toString() },
  private val onSaveQuestion: (SaveQuestion) -> Unit = {},
  private val onResult: (CommandResult) -> Unit = {},
  private val dispatchDrain: (() -> Unit) -> Unit = { it() },
  private val retryClock: () -> Long = { TimeUnit.NANOSECONDS.toMillis(System.nanoTime()) }
) {
  @Volatile private var connected = true
  var linkUp: Boolean
    get() = connected
    set(up) = noteLink(up)

  private val dao = database.monitor()
  private val lock = ReentrantLock()
  private var canSend = false
  private var currentConversationId = ""
  private var pulseRequestedAt: Long? = null
  private var readyAfter: Long? = null
  private var promptSaveId: String? = null
  private val planSaveIds = mutableSetOf<String>()
  private var draining = false
  private var hasQueuedPrompts = true
  private var retryPromptId: String? = null
  private var retryFailures = 0
  private var retryDueAt = Long.MIN_VALUE
  private var ticks = 0L

  fun noteLink(up: Boolean) {
    val reconnected = lock.withLock {
      val changed = connected != up
      connected = up
      if (!up) canSend = false
      changed && up
    }
    if (reconnected) flushPrompts()
  }

  fun send(text: String, mode: String = ""): String = enqueue("send", textArgs(text, false, mode))

  fun runTask(taskId: String, note: String): String = enqueue("run_task", taskArgs(taskId, note, false))

  fun stop(): String = actNow("stop", "{}")

  fun steer(text: String): String = actNow("steer", """{"text":${jsonQuote(text)}}""")

  fun steerFailure(text: String): String? {
    val row = dao.outboxItem(steer(text))
    return if (row?.state == OutboxSent) null else row?.lastError?.ifEmpty { "Steering did not finish." } ?: "Steering did not finish."
  }

  fun stopPlan(): String = actNow("stop_plan", "{}")

  fun runPlan(): String = actNow("run_plan", planArgs(false), holdSave = true)

  fun workOnPlan(section: Int): String = actNow("work_on_plan", """{"section":$section}""")

  fun insertTask(taskId: String, note: String): String = actNow("insert_task", taskArgs(taskId, note, false))

  fun approval(toolId: String, decision: String): String {
    return actNow("approval", """{"tool_id":${jsonQuote(toolId)},"decision":${jsonQuote(decision)}}""")
  }

  fun approvalFailure(toolId: String, decision: String): String? {
    val row = dao.outboxItem(approval(toolId, decision))
    return if (row?.state == OutboxSent) null else row?.lastError?.ifEmpty { "The decision was not confirmed." }
      ?: "The decision was not confirmed."
  }

  fun setMode(mode: String): String = actNow("set_mode", """{"mode":${jsonQuote(mode)}}""")

  fun navigationFailure(type: String, value: String): String? {
    val args = when (type) {
      "select_conversation" -> """{"id":${jsonQuote(value)}}"""
      "select_plan" -> """{"path":${jsonQuote(value)}}"""
      else -> "{}"
    }
    val row = dao.outboxItem(actNow(type, args))
    return if (row?.state == OutboxSent) null
      else row?.lastError?.ifEmpty { "The desktop did not confirm the command." } ?: "The link is down."
  }

  fun editPrompt(id: String, text: String): Boolean = rewrite(id) { row ->
    val task = row.type == "run_task"
    val note = parseJson(row.argsJson)?.text("note").orEmpty()
    val taskId = parseJson(row.argsJson)?.text("task_id").orEmpty()
    if (task) taskArgs(taskId, note, saveFirst(row)) else textArgs(text, saveFirst(row), parseJson(row.argsJson)?.text("mode").orEmpty(), promptConversation(row))
  }

  fun deletePrompt(id: String): Boolean {
    return lock.withLock {
      val row = dao.outboxItem(id) ?: return false
      if (!PromptTypes.contains(row.type) || id == promptSaveId) return false
      if (row.state != OutboxPending && row.state != OutboxSent && row.state != OutboxFailed) return false
      dao.deleteOutbox(id)
      clearPromptRetry(id)
      true
    }
  }

  fun confirmSave(id: String) {
    val held = lock.withLock {
      if (promptSaveId != id && id !in planSaveIds) return
      val row = dao.outboxItem(id) ?: return
      val updated = row.copy(argsJson = savedArgs(row), state = OutboxPending, lastError = "")
      dao.replaceOutbox(updated)
      if (promptSaveId == id) promptSaveId = null else planSaveIds.remove(id)
      updated
    }
    if (held.type == "run_plan") resend(held) else flushPrompts()
  }

  fun declineSave(id: String) {
    val type = lock.withLock {
      if (promptSaveId != id && id !in planSaveIds) return
      val row = dao.outboxItem(id) ?: return
      dao.deleteOutbox(id)
      if (promptSaveId == id) promptSaveId = null else planSaveIds.remove(id)
      row.type
    }
    report(CommandResult(id, type, false, "declined", "unsaved_edits", "The prompt was not sent.", ""))
    flushPrompts()
  }

  fun onPulse(json: String, requestedAt: Long = System.nanoTime()) {
    onPulse(parsePulse(json) ?: return, requestedAt)
  }

  /** The heartbeat passes the view the pulse thread already parsed. */
  fun onPulse(pulse: PulseView, requestedAt: Long = System.nanoTime()) {
    val liveCommand = pulse.liveCommandId
    lock.withLock {
      pulseRequestedAt = requestedAt
      currentConversationId = pulse.conversationId
      canSend = pulse.canSend && pulse.liveTurnId == null
      acknowledgeLiveCommand(liveCommand)
    }
    flushPrompts()
  }

  /** The live turn's command id finishes the prompt. A projection must not. */
  private fun acknowledgeLiveCommand(commandId: String) {
    if (commandId.isEmpty()) return
    val row = dao.outboxItem(commandId) ?: return
    if (row.host != endpoint || row.type !in PromptTypes) return
    dao.deleteOutbox(commandId)
    clearPromptRetry(commandId)
    if (promptSaveId == commandId) promptSaveId = null
    planSaveIds.remove(commandId)
  }

  private fun enqueue(type: String, argsJson: String): String {
    val id = recordPrompt(type, argsJson)
    flushPrompts()
    return id
  }

  fun recordSend(text: String, mode: String, conversationId: String = ""): String =
    recordPrompt("send", textArgs(text, false, mode, conversationId))

  fun retryPrompt(id: String, conversationId: String): Boolean {
    lock.withLock {
      val row = dao.outboxItem(id) ?: return false
      val owner = promptConversation(row)
      if (row.host != endpoint || row.type != "send" || row.state != OutboxFailed ||
        (owner.isNotEmpty() && owner != conversationId)) return false
      clearPromptRetry(id)
      val args = if (owner.isEmpty() && conversationId.isNotEmpty()) {
        val parsed = parseJson(row.argsJson)
        textArgs(parsed?.text("text").orEmpty(), saveFirst(row), parsed?.text("mode").orEmpty(), conversationId)
      } else row.argsJson
      dao.replaceOutbox(row.copy(argsJson = args, state = OutboxPending, lastError = ""))
      hasQueuedPrompts = true
    }
    flushPrompts()
    return true
  }

  fun flushPrompts() {
    lock.withLock {
      if (draining || !hasQueuedPrompts || !readyToClaim()) return
      draining = true
    }
    dispatchDrain(::drain)
  }

  private fun readyToClaim(): Boolean {
    if (!linkUp || !canSend || promptSaveId != null || retryClock() < retryDueAt) return false
    val after = readyAfter ?: return true
    val requestedAt = pulseRequestedAt ?: return false
    return requestedAt - after > 0
  }

  private fun recordPrompt(type: String, argsJson: String): String {
    val id = newId()
    lock.withLock {
      ensureHost()
      val tail = dao.outboxForAssistant(endpoint).lastOrNull {
        it.type in PromptTypes && (it.state == OutboxPending || it.state == OutboxSending)
      }
      // Preserve FIFO across sender recreation and wall-clock corrections.
      val createdAt = tail?.let { maxOf(now(), it.createdAt + 1) } ?: now()
      dao.replaceOutbox(OutboxRow(id, endpoint, type, argsJson, createdAt, OutboxPending, ""))
      hasQueuedPrompts = true
    }
    return id
  }

  private fun actNow(type: String, argsJson: String, holdSave: Boolean = false): String {
    val id = newId()
    val row = lock.withLock {
      ensureHost()
      val written = OutboxRow(id, endpoint, type, argsJson, now(), OutboxPending, "")
      dao.replaceOutbox(written)
      written
    }
    if (!linkUp) {
      fail(row, "The link is down.")
      return id
    }
    val answer = post(row, retryReset = false)
    if (answer != null) applyAnswer(row, answer, queued = false, holdSave = holdSave)
    return id
  }

  private fun resend(row: OutboxRow) {
    if (!linkUp) {
      fail(row, "The link is down.")
      return
    }
    val answer = post(row, retryReset = false)
    if (answer != null) applyAnswer(row, answer, queued = false, holdSave = true)
  }

  private fun drain() {
    while (true) {
      val row = lock.withLock {
        if (!readyToClaim()) {
          draining = false
          return
        }
        val next = dao.outboxForAssistant(endpoint).firstOrNull {
          it.type in PromptTypes && (it.state == OutboxPending || it.state == OutboxSending)
        }
        hasQueuedPrompts = next != null
        val owner = next?.let(::promptConversation).orEmpty()
        if (next == null || (owner.isNotEmpty() && owner != currentConversationId)) {
          draining = false
          return
        }
        dao.replaceOutbox(next.copy(state = OutboxSending))
        next
      }
      try {
        postPrompt(row)
      } catch (error: Exception) {
        lock.withLock {
          deferPrompt(row.commandId)
          dao.outboxItem(row.commandId)?.let {
            dao.replaceOutbox(it.copy(lastError = error.message ?: "The send did not finish."))
          }
        }
      }
    }
  }

  private fun postPrompt(row: OutboxRow) {
    val mode = parseJson(row.argsJson)?.text("mode").orEmpty()
    if (row.type == "send" && mode.isNotEmpty()) {
      val modeAnswer = postMode(row, mode)
      if (modeAnswer == null) return
      if (modeAnswer.code !in 200..299) {
        applyAnswer(row, modeAnswer, queued = true, holdSave = false)
        return
      }
    }
    if (!linkUp) return
    val answer = post(row, retryReset = true)
    if (answer != null) applyAnswer(row, answer, queued = true, holdSave = false)
  }

  // A pulse already in flight could still describe the desktop before this POST.
  private fun waitForFreshReadiness() {
    readyAfter = System.nanoTime()
  }

  private fun deferPrompt(id: String) {
    waitForFreshReadiness()
    if (retryPromptId != id) retryFailures = 0
    retryPromptId = id
    retryDueAt = retryClock() + pulseRetryDelayMs(retryFailures, 999)
    retryFailures = (retryFailures + 1).coerceAtMost(4)
  }

  private fun clearPromptRetry(id: String) {
    if (retryPromptId != id) return
    retryPromptId = null
    retryFailures = 0
    retryDueAt = Long.MIN_VALUE
  }

  /** Mode is recorded on the prompt. A failed change does not send that prompt. */
  private fun postMode(sendRow: OutboxRow, mode: String): HttpAnswer? {
    val modeRow = OutboxRow(sendRow.commandId + ":mode", endpoint, "set_mode", """{"mode":${jsonQuote(mode)}}""", 0, OutboxPending, "")
    var attempt = 0
    var http = client
    while (true) {
      try {
        return execute(modeRow, http)
      } catch (error: Exception) {
        attempt += 1
        http = client.newBuilder().connectionPool(okhttp3.ConnectionPool()).build()
        if (attempt >= 2) {
          lock.withLock {
            deferPrompt(sendRow.commandId)
            dao.outboxItem(sendRow.commandId)?.let {
              dao.replaceOutbox(it.copy(lastError = error.message ?: "The link reset."))
            }
          }
          return null
        }
      }
    }
  }

  private fun post(row: OutboxRow, retryReset: Boolean): HttpAnswer? {
    var http = client
    var attempt = 0
    var last = "The link reset."
    while (true) {
      try {
        return execute(row, http)
      } catch (error: Exception) {
        last = error.javaClass.simpleName + ": " + (error.message ?: "")
        attempt += 1
        http = client.newBuilder().connectionPool(okhttp3.ConnectionPool()).build()
        // The host records approval replies by UUID, so a lost reply can be replayed.
        val retryApproval = row.type == "approval" && error is IOException && linkUp
        if ((!retryReset && !retryApproval) || attempt >= 2) {
          if (retryReset) {
            lock.withLock {
              deferPrompt(row.commandId)
              dao.outboxItem(row.commandId)?.let { dao.replaceOutbox(it.copy(lastError = last)) }
            }
          } else {
            fail(row, "The link is down.")
          }
          return null
        }
      }
    }
  }

  private fun execute(row: OutboxRow, http: OkHttpClient): HttpAnswer {
    val args = if (row.type == "send" && promptConversation(row).isNotEmpty()) {
      val parsed = parseJson(row.argsJson)
      textArgs(parsed?.text("text").orEmpty(), saveFirst(row), parsed?.text("mode").orEmpty())
    } else row.argsJson
    val body = monitorCommandRequest(row.commandId, row.type, args)
    val builder = Request.Builder().url(baseUrl.newBuilder().addPathSegments("v4/commands").build())
      .header("Connection", "close").post(body.toRequestBody(JsonMedia))
    if (token.isNotEmpty()) builder.header("Authorization", "Bearer $token")
    http.newCall(builder.build()).execute().use { response ->
      val text = response.body?.string().orEmpty()
      val parsed = parseJson(text)
      if (parsed?.text("state").isNullOrEmpty() && parsed?.text("reason").isNullOrEmpty()) throw IOException("The link reset.")
      return HttpAnswer(response.code, text)
    }
  }

  private fun applyAnswer(row: OutboxRow, answer: HttpAnswer, queued: Boolean, holdSave: Boolean) {
    val parsed = parseJson(answer.body)
    val reason = parsed?.text("reason").orEmpty()
    val state = parsed?.text("state").orEmpty()
    val turnId = parsed?.text("turn_id").orEmpty()
    val message = parsed?.text("message").orEmpty()
    if (answer.code == 409 && reason == "unsaved_edits" && (queued || holdSave)) {
      lock.withLock {
        if (queued) {
          clearPromptRetry(row.commandId)
          promptSaveId = row.commandId
        } else planSaveIds.add(row.commandId)
        dao.outboxItem(row.commandId)?.let { dao.replaceOutbox(it.copy(state = OutboxPending, lastError = reason)) }
      }
      onSaveQuestion(SaveQuestion(row.commandId, row.type, parseJson(row.argsJson)?.text("text").orEmpty()))
      return
    }
    if (queued && ((answer.code == 409 && reason == "busy") || answer.code == 503)) {
      lock.withLock {
        deferPrompt(row.commandId)
        dao.outboxItem(row.commandId)?.let { dao.replaceOutbox(it.copy(state = OutboxPending, lastError = reason)) }
      }
      return
    }
    if (answer.code !in 200..299) {
      if (queued) {
        lock.withLock {
          clearPromptRetry(row.commandId)
          dao.outboxItem(row.commandId)?.let {
            dao.replaceOutbox(it.copy(state = OutboxFailed, lastError = reason.ifEmpty { answer.code.toString() }))
          }
        }
        report(CommandResult(row.commandId, row.type, false, "failed", reason, message, ""))
      } else {
        fail(row, message.ifEmpty { reason.ifEmpty { "The command was refused." } })
      }
      return
    }
    if (row.type == "approval" && state != "done") {
      fail(row, "The decision was not confirmed.")
      return
    }
    lock.withLock {
      if (queued) {
        // Replay provisional replies with the same UUID. The host finds the live
        // or stored turn by its client_command_id.
        if (state != "done" && turnId.isEmpty()) {
          deferPrompt(row.commandId)
          dao.outboxItem(row.commandId)?.let {
            dao.replaceOutbox(it.copy(lastError = "Awaiting desktop confirmation"))
          }
          return
        }
        clearPromptRetry(row.commandId)
        waitForFreshReadiness()
      }
      dao.outboxItem(row.commandId)?.let {
        dao.replaceOutbox(it.copy(state = OutboxSent, argsJson = argsWithTurnId(it.argsJson, turnId), lastError = ""))
      }
    }
    report(CommandResult(row.commandId, row.type, true, state.ifEmpty { "done" }, "", message, turnId))
  }

  private fun fail(row: OutboxRow, message: String) {
    lock.withLock {
      dao.outboxItem(row.commandId)?.let { dao.replaceOutbox(it.copy(state = OutboxFailed, lastError = message)) }
    }
    report(CommandResult(row.commandId, row.type, false, "failed", "link", message, ""))
  }

  private fun rewrite(id: String, args: (OutboxRow) -> String): Boolean {
    return lock.withLock {
      val row = dao.outboxItem(id) ?: return false
      if (row.host != endpoint || !PromptTypes.contains(row.type) || row.state != OutboxPending || id == promptSaveId) return false
      dao.replaceOutbox(row.copy(argsJson = args(row)))
      true
    }
  }

  private fun saveFirst(row: OutboxRow): Boolean = parseJson(row.argsJson)?.bool("save_first") ?: false

  private fun report(result: CommandResult) {
    onResult(result)
  }

  private fun ensureHost() {
    if (dao.host(endpoint) == null) dao.replaceHost(HostRow(endpoint, "", endpoint, "", 0))
  }

  private fun now(): Long {
    ticks += 1
    return clock() + ticks
  }
}

private data class HttpAnswer(val code: Int, val body: String)

internal fun promptConversation(row: OutboxRow): String =
  parseJson(row.argsJson)?.text("phone_conversation_id").orEmpty()

private fun textArgs(text: String, saveFirst: Boolean, mode: String = "", conversationId: String = ""): String {
  val modeJson = if (mode.isEmpty()) "" else ""","mode":${jsonQuote(mode)}"""
  val conversationJson = if (conversationId.isEmpty()) "" else ""","phone_conversation_id":${jsonQuote(conversationId)}"""
  return """{"text":${jsonQuote(text)},"save_first":$saveFirst$modeJson$conversationJson}"""
}

private fun taskArgs(taskId: String, note: String, saveFirst: Boolean): String {
  return """{"task_id":${jsonQuote(taskId)},"note":${jsonQuote(note)},"save_first":$saveFirst}"""
}

private fun planArgs(saveFirst: Boolean): String = """{"save_first":$saveFirst}"""

private fun savedArgs(row: OutboxRow): String {
  val parsed = parseJson(row.argsJson)
  return when (row.type) {
    "run_task" -> taskArgs(parsed?.text("task_id").orEmpty(), parsed?.text("note").orEmpty(), true)
    "run_plan" -> planArgs(true)
    else -> textArgs(parsed?.text("text").orEmpty(), true, parsed?.text("mode").orEmpty(), promptConversation(row))
  }
}

/** Remember the turn a send started, so a later pulse can tell that send has finished. */
internal fun argsWithTurnId(argsJson: String, turnId: String): String {
  if (turnId.isEmpty() || argsJson.contains("\"turn_id\"")) return argsJson
  val trimmed = argsJson.trimEnd()
  if (!trimmed.endsWith("}")) return argsJson
  return trimmed.dropLast(1) + ""","turn_id":${jsonQuote(turnId)}}"""
}
