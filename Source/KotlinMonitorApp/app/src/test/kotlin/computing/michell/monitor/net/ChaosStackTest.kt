package computing.michell.monitor.net

/* Faults across the real monitor host and the phone sync.
   (c) 2026 Michell Computing.

   The proxy drops connections, stalls reads, truncates responses and restarts
   the host mid-turn. After the script, Room must match the host. */

import computing.michell.monitor.data.OutboxPending
import computing.michell.monitor.data.OutboxSending
import computing.michell.monitor.data.openTestDatabase
import java.io.File
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.Random
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.SSLContext
import javax.net.ssl.X509TrustManager
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Protocol
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Test

private const val ConversationId = "11111111-1111-4111-8111-111111111111"

class ChaosStackTest {
  @Test
  fun fiftySeedsLeaveThePhoneMatchingTheHost() {
    val host = System.getenv("CHAOS_HOST").orEmpty()
    assumeTrue(host.isNotEmpty() && File(host).canExecute())
    val seeds = System.getenv("CHAOS_SEEDS")?.toIntOrNull() ?: 50
    val lines = ArrayList<String>()
    var failed = 0
    for (seed in 1..seeds) {
      val result = runSeed(host, seed.toLong())
      lines += result
      if (!result.startsWith("pass")) failed += 1
      println(result)
    }
    val report = File(repoRoot(), "Temporary/chaos-stack-results.txt")
    report.parentFile?.mkdirs()
    report.writeText(lines.joinToString("\n") + "\n")
    assertEquals(lines.joinToString("\n"), 0, failed)
  }
}

private fun runSeed(host: String, seed: Long): String {
  val port = freePort()
  val dir = File(repoRoot(), "Temporary/chaos-seed-$seed")
  dir.deleteRecursively()
  dir.mkdirs()
  val ready = File(dir, "ready.json")
  val command = File(dir, "command.txt")
  val state = File(dir, "state.json")
  val live = File(dir, "live.json")
  val process = ProcessBuilder(
    host, "--host", "--port", port.toString(), "--dir", dir.absolutePath,
    "--ready", ready.absolutePath, "--command", command.absolutePath, "--state", state.absolutePath
  ).redirectOutput(File(dir, "host.out")).redirectError(File(dir, "host.err")).start()
  var commandSeq = 0
  fun tell(verb: String) {
    commandSeq += 1
    command.writeText("$commandSeq $verb\n")
  }
  try {
    if (!waitFor(ready, 8_000)) {
      return "fail seed=$seed host did not start ${File(dir, "host.err").readText().take(400)}"
    }
    val readyText = ready.readText()
    val token = Regex(""""token":"([^"]+)"""").find(readyText)?.groupValues?.get(1).orEmpty()
    val firstEpoch = Regex(""""epoch":"([^"]+)"""").find(readyText)?.groupValues?.get(1).orEmpty()
    if (token.isEmpty()) return "fail seed=$seed no token"
    val proxy = ChaosProxy(port, seed) { tell("restart") }
    proxy.start()
    val database = openTestDatabase()
    val client = trustClient(1, 2)
    val reads = trustClient(1, 2)
    val base = "https://127.0.0.1:${proxy.listenPort}/".toHttpUrl()
    val engine = SyncEngine(database, reads, base, "chaos", token)
    var issued = 0
    var stopOk = false
    var stopSentAt = 0L
    val sender = CommandSender(database, client, base, "chaos", token, newId = { "cmd-$seed-${issued++}" }, onResult = { result ->
      if (result.type == "stop" && result.ok) stopOk = true
    })
    try {
      sender.noteLink(true)
      sender.send("first prompt")
      sender.send("second prompt")
      val scriptEnd = System.currentTimeMillis() + 20_000
      var epochChanged = false
      while (System.currentTimeMillis() < scriptEnd) {
        val view = readLive(live)
        if (view != null && view.text("epoch").isNotEmpty() && view.text("epoch") != firstEpoch) epochChanged = true
        if (!stopOk && view?.text("liveId")?.startsWith("turn-") == true) {
          stopSentAt = System.currentTimeMillis()
          sender.stop()
          if (System.currentTimeMillis() - stopSentAt >= 1_000) stopOk = false
        }
        pull(engine, sender, client, base, token)
        val done = view != null && view.int("stored") >= 5 && view.int("prompts") == 2 && !view.bool("sending") &&
          view.int("planStep") >= 5
        if (done && epochChanged && (stopOk || view?.bool("stoppedPrompt") == true)) break
      }
      if (!epochChanged) return "fail seed=$seed epoch did not change ${readText(File(dir, "host.err"))}"
      proxy.calm = true
      engine.close()
      database.monitor().outbox().filter { it.state == OutboxSending }.forEach { row ->
        database.monitor().replaceOutbox(row.copy(state = OutboxPending, lastError = ""))
      }
      val direct = "https://127.0.0.1:$port/".toHttpUrl()
      val directClient = trustClient(4, 8)
      val directReads = trustClient(4, 8)
      val settled = SyncEngine(database, directReads, direct, "chaos", token)
      val settleSender = CommandSender(database, directClient, direct, "chaos", token, newId = { "settle-$seed-${issued++}" })
      var settlePulses = 0
      var settleTurnCount = -1
      try {
        val deadline = System.currentTimeMillis() + 15_000
        while (System.currentTimeMillis() < deadline) {
          val body = fetchPulse(directClient, direct, token)
          if (body.isNotEmpty()) {
            settlePulses += 1
            settleTurnCount = parsePulse(body)?.turnCount ?: -2
            settled.onPulse(body)
            settleSender.noteLink(true)
            settleSender.onPulse(body)
            settled.awaitIdle(2_000)
          }
          val view = readLive(live)
          val room = database.monitor().turns(ConversationId)
          val planDone = planComplete(database.monitor().plan("chaos", "Documents/Plan.md")?.rowsJson.orEmpty())
          if (view != null && view.int("planStep") >= 5 && view.int("prompts") == 2 && !view.bool("sending") && planDone &&
            room.none { it.outcome == LiveTurnOutcome } && room.size >= view.int("stored")) break
          Thread.sleep(80)
        }
      } finally {
        settled.close()
      }
      if (database.monitor().turns(ConversationId).size < 5) {
        val page = fetchPath(directClient, direct, token, "v4/conversations/$ConversationId/turns")
        val body = page.substringAfter(':', missingDelimiterValue = page)
        val parsed = parseTurnPage(body)
        return "fail seed=$seed pulses=$settlePulses pulseCount=$settleTurnCount parsed=${parsed?.turns?.size} ids=${parsed?.turns?.map { it.id }} len=${body.length}"
      }
      if (stopOk) {
        val waitUntil = System.currentTimeMillis() + 1_000
        var applied = 0L
        while (applied <= 0 && System.currentTimeMillis() < waitUntil) {
          applied = readLive(live)?.long("stopAppliedMs") ?: 0L
          if (applied <= 0) Thread.sleep(20)
        }
        val gap = applied - stopSentAt
        if (applied <= 0 || gap >= 1_000 || gap < -200) {
          return "fail seed=$seed stop gap=$gap applied=$applied sent=$stopSentAt"
        }
      }
      if (state.exists()) state.delete()
      tell("dump")
      if (!waitFor(state, 3_000)) return "fail seed=$seed host did not dump"
      val dumped = parseJson(state.readText()) ?: return "fail seed=$seed dump did not parse"
      val prompts = dumped.int("prompts")
      val mismatch = mismatch(database, dumped)
      if (prompts == 2 && mismatch == null) {
        val connected = if (stopOk) "true" else "false"
        val stopMs = if (stopOk) (readLive(live)?.long("stopAppliedMs") ?: 0L) - stopSentAt else -1L
        val turns = database.monitor().turns(ConversationId).size
        return "pass seed=$seed prompts=$prompts stopMs=$stopMs connected=$connected turns=$turns epoch=changed"
      }
      return "fail seed=$seed prompts=$prompts connected=$stopOk ${mismatch ?: "unknown"}"
    } finally {
      sender.closeIfNeeded()
      engine.close()
      database.close()
      proxy.close()
    }
  } finally {
    tell("quit")
    if (!process.waitFor(4, java.util.concurrent.TimeUnit.SECONDS)) process.destroyForcibly()
  }
}

private fun CommandSender.closeIfNeeded() {
  // CommandSender has no close. The outbox stays in the database.
}

private fun planComplete(rowsJson: String): Boolean {
  val rows = parseJson(rowsJson) as? JsonValue.Arr ?: return false
  val pairs = rows.values.map { it.text("title") to it.text("status") }
  return pairs.size == 5 && pairs.all { it.second == "complete" }
}

private fun mismatch(database: computing.michell.monitor.data.MonitorDatabase, dumped: JsonValue): String? {
  val hostTurns = dumped.array("turns")
  val roomTurns = database.monitor().turns(ConversationId)
  if (roomTurns.any { it.outcome == LiveTurnOutcome }) return "live rows remain ${roomTurns.map { it.id + ":" + it.outcome }}"
  if (roomTurns.size != hostTurns.size) return "turns room=${roomTurns.map { it.id }} host=${hostTurns.map { it.text("id") }}"
  hostTurns.forEachIndexed { index, host ->
    val room = roomTurns[index]
    if (room.id != host.text("id") || room.prompt != host.text("prompt")) {
      return "turn $index room=${room.id}/${room.prompt} host=${host.text("id")}/${host.text("prompt")}"
    }
    val hostItems = host.array("items")
    val roomItems = database.monitor().items(room.id)
    if (roomItems.size != hostItems.size) return "items ${room.id} room=${roomItems.map { it.id }} host=${hostItems.map { it.text("id") }}"
    hostItems.forEachIndexed { itemIndex, hostItem ->
      val roomItem = roomItems[itemIndex]
      if (roomItem.id != hostItem.text("id") || roomItem.kind != hostItem.text("kind") ||
        roomItem.state != hostItem.text("state") || roomItem.body != hostItem.text("body")) {
        return "item ${hostItem.text("id")} kind=${roomItem.kind}/${hostItem.text("kind")} body=${roomItem.body.length}/${hostItem.text("body").length}"
      }
      if (host.text("id").startsWith("stream-") && hostItem.text("kind") == "tool" && hostItem.text("body").length < 800) {
        return "stream ${host.text("id")} is not long"
      }
    }
  }
  val hostPlan = dumped.array("plan").map { it.text("title") to it.text("status") }
  val roomPlan = parseJson(database.monitor().plan("chaos", "Documents/Plan.md")?.rowsJson.orEmpty())
  val roomPairs = (roomPlan as? JsonValue.Arr)?.values?.map { it.text("title") to it.text("status") } ?: emptyList()
  if (hostPlan != roomPairs) return "plan room=$roomPairs host=$hostPlan"
  if (hostPlan.size != 5 || hostPlan.any { it.second != "complete" }) return "plan did not finish $hostPlan"
  return null
}

private fun pull(engine: SyncEngine, sender: CommandSender, client: OkHttpClient, base: HttpUrl, token: String) {
  val body = fetchPulse(client, base, token)
  if (body.isEmpty()) return
  engine.onPulse(body)
  sender.onPulse(body)
  engine.awaitIdle(400)
}

private fun fetchPulse(client: OkHttpClient, base: HttpUrl, token: String): String {
  val url = base.newBuilder().addPathSegments("v4/pulse").addQueryParameter("after", "0")
    .addQueryParameter("interval", "150").build()
  val request = okhttp3.Request.Builder().url(url).header("Authorization", "Bearer $token").build()
  return try {
    client.newCall(request).execute().use { response -> if (response.isSuccessful) response.body?.string().orEmpty() else "" }
  } catch (error: Exception) {
    ""
  }
}

private fun fetchPath(client: OkHttpClient, base: HttpUrl, token: String, path: String): String {
  val request = okhttp3.Request.Builder().url(base.newBuilder().addPathSegments(path).build())
    .header("Authorization", "Bearer $token").build()
  return try {
    client.newCall(request).execute().use { response -> "${response.code}:${response.body?.string().orEmpty()}" }
  } catch (error: Exception) {
    error.javaClass.simpleName + ":" + (error.message ?: "")
  }
}

private fun readLive(file: File): JsonValue? {
  return try {
    if (!file.isFile) null else parseJson(file.readText())
  } catch (error: Exception) {
    null
  }
}

private fun readText(file: File): String {
  return try {
    file.readText().take(400)
  } catch (error: Exception) {
    ""
  }
}

private fun waitFor(file: File, timeoutMs: Long): Boolean {
  val start = System.currentTimeMillis()
  while (System.currentTimeMillis() - start < timeoutMs) {
    if (file.isFile && file.length() > 0) return true
    Thread.sleep(40)
  }
  return file.isFile && file.length() > 0
}

private fun freePort(): Int {
  ServerSocket(0).use { return it.localPort }
}

private fun repoRoot(): File {
  var dir: File? = File(".").absoluteFile
  while (dir != null && !File(dir, "Tests/AssistantMonitorChaosTest.lpr").exists()) dir = dir.parentFile
  return dir ?: File(".").absoluteFile
}

private fun trustClient(readSeconds: Long, callSeconds: Long): OkHttpClient {
  val trust = object : X509TrustManager {
    override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) {}
    override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) {}
    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
  }
  val context = SSLContext.getInstance("TLS")
  context.init(null, arrayOf(trust), SecureRandom())
  return OkHttpClient.Builder()
    .sslSocketFactory(context.socketFactory, trust)
    .hostnameVerifier { _, _ -> true }
    .protocols(listOf(Protocol.HTTP_1_1))
    .retryOnConnectionFailure(false)
    .connectTimeout(1, java.util.concurrent.TimeUnit.SECONDS)
    .readTimeout(readSeconds, java.util.concurrent.TimeUnit.SECONDS)
    .callTimeout(callSeconds, java.util.concurrent.TimeUnit.SECONDS)
    .build()
}

private class ChaosProxy(
  private val targetPort: Int,
  seed: Long,
  private val restart: () -> Unit
) : AutoCloseable {
  private val random = Random(seed)
  private val server = ServerSocket(0)
  val listenPort = server.localPort
  @Volatile var calm = false
  @Volatile private var open = true
  private val restarted = AtomicBoolean(false)

  fun start() {
    Thread({
      while (open) {
        val incoming = try {
          server.accept()
        } catch (error: Exception) {
          break
        }
        Thread { forward(incoming) }.start()
      }
    }, "chaos-accept").start()
    Thread({
      Thread.sleep(400)
      if (restarted.compareAndSet(false, true)) restart()
    }, "chaos-restart").start()
  }

  private fun forward(incoming: Socket) {
    val outgoing = Socket()
    try {
      val roll = if (calm) 100 else random.nextInt(100)
      if (roll < 8) {
        incoming.close()
        return
      }
      outgoing.connect(InetSocketAddress("127.0.0.1", targetPort), 2_000)
      if (roll in 8..19) Thread.sleep(random.nextInt(250).toLong())
      if (roll in 20..27) {
        pump(incoming, outgoing, 80)
        return
      }
      val up = Thread { pump(incoming, outgoing, Int.MAX_VALUE) }
      val down = Thread { pump(outgoing, incoming, Int.MAX_VALUE) }
      up.start()
      down.start()
      up.join(2_000)
      down.join(2_000)
    } catch (error: Exception) {
      // A drop, stall or truncate is the fault.
    } finally {
      try { incoming.close() } catch (error: Exception) {}
      try { outgoing.close() } catch (error: Exception) {}
    }
  }

  private fun pump(from: Socket, to: Socket, limit: Int) {
    val input = from.getInputStream()
    val output = to.getOutputStream()
    val buffer = ByteArray(1024)
    var moved = 0
    while (moved < limit) {
      val count = input.read(buffer)
      if (count < 0) break
      val write = minOf(count, limit - moved)
      output.write(buffer, 0, write)
      output.flush()
      moved += write
      if (write < count) break
    }
  }

  override fun close() {
    open = false
    try { server.close() } catch (error: Exception) {}
  }
}
