package computing.michell.monitor.net

/* Pairing code settings. An empty code is the claim when the desktop option is off.
   (c) 2026 Michell Computing. */

import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PairingSettingsTest {
  @Test
  fun eachFailureReasonIsDistinctThenAFreshCodeReachesAPulse() = runBlocking {
    val messages = ArrayList<String>()
    val server = MockWebServer()
    server.start()
    val client = OkHttpClient()
    try {
      for (reason in listOf("pair_wrong", "pair_expired", "pair_used", "pair_locked")) {
        server.enqueue(MockResponse().setResponseCode(401).setBody("""{"reason":"$reason","message":"$reason"}"""))
        val failure = runCatching { requestPairing(client, server.url("/"), "CODE123456", "phone", { Pin }) }
        messages += failure.exceptionOrNull()?.message.orEmpty()
        assertTrue(server.takeRequest().body.readUtf8().contains("CODE123456"))
      }
      assertEquals(messages.size, messages.toSet().size)
      server.enqueue(MockResponse().setBody("""{"token":"$Token","fingerprint":"$Pin","host_name":"desktop"}"""))
      server.enqueue(MockResponse().setResponseCode(200).setBody("""{"epoch":"e","rev":1,"capabilities":["send"]}"""))
      server.enqueue(MockResponse().setBody(ValidPulse))
      val paired = requestPairing(client, server.url("/"), "FRESHCODE1", "phone", { Pin })
      assertEquals(Token, paired.token)
      assertTrue(server.takeRequest().body.readUtf8().contains("FRESHCODE1"))
      assertEquals(HelloStatus.Accepted, requestMonitorHello(client, server.url("/"), paired.token).status)
      server.takeRequest()
      val pulse = client.newCall(
        Request.Builder().url(server.url("/").newBuilder().addPathSegments("v4/pulse").build())
          .header("Authorization", "Bearer $Token").build()
      ).execute()
      val pulseBody = pulse.use { it.body?.string().orEmpty() }
      assertTrue(pulseBody.contains("\"rev\":1"))
      server.takeRequest()
      server.enqueue(MockResponse().setBody("""{"token":"$Token","fingerprint":"$Pin","host_name":"desktop"}"""))
      requestPairing(client, server.url("/"), "", "phone", { Pin })
      assertTrue(server.takeRequest().body.readUtf8().contains("\"code\":\"\""))
    } finally {
      server.shutdown()
      client.dispatcher.executorService.shutdown()
    }
  }
}

private val Pin = "ab".repeat(32)
private val Token = "cd".repeat(32)
private const val ValidPulse =
  """{"epoch":"e","rev":1,"server_time":"2026-11-24T10:15:02.120Z","status":{"busy":false},"conversation":null,"live":null,"plan":{"path":"","etag":"","running":false,"item":""},"lists":{"conversations":"","plans":"","tasks":""},"approval":null}"""
