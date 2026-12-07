package computing.michell.monitor.net

/* The phone backs off while another client holds the slot. (c) 2026 Michell Computing. */

import org.junit.Assert.assertEquals
import org.junit.Test

class SlotSessionTest {
  private class FakeHost : SlotHost {
    var helloStatus = 401
    var pairStatus = 409
    override fun hello(token: String) = helloStatus
    override fun pair() = pairStatus
  }

  @Test
  fun occupiedWaitsOnTheExistingBackoffAndDoesNotSpin() {
    val host = FakeHost()
    var time = 1_000L
    val session = SlotSession(host) { time }
    session.token = "saved-token"
    session.recover()
    assertEquals("", session.token)
    assertEquals(1, session.pairCalls)
    assertEquals(OccupiedMessage, session.message)
    assertEquals(1_000L + pulseRetryDelayMs(0, 999), session.retryAt)
    session.recover()
    assertEquals(1, session.pairCalls)
    time = session.retryAt
    host.pairStatus = 200
    session.recover()
    assertEquals(2, session.pairCalls)
    assertEquals("fresh-token", session.token)
    assertEquals(0L, session.retryAt)
  }

  @Test
  fun aLiveHelloDoesNotPairAgain() {
    val host = FakeHost()
    host.helloStatus = 200
    val session = SlotSession(host) { 0L }
    session.token = "saved-token"
    session.recover()
    assertEquals(0, session.pairCalls)
    assertEquals("saved-token", session.token)
  }
}
