package computing.michell.monitor.net

/* One recovery step for the exclusive monitor slot (c) 2026 Michell Computing.

   A 401 drops the saved token and allows one pair. A 409 waits on the pulse
   backoff and does not pair again until that time. */

const val OccupiedMessage = "Another client holds the link."

interface SlotHost {
  fun hello(token: String): Int
  fun pair(): Int
}

class SlotSession(private val host: SlotHost, private val now: () -> Long) {
  var token: String = ""
  var retryAt: Long = 0L
  var failureIndex: Int = 0
  var message: String = ""
  var pairCalls: Int = 0
    private set

  /** One step. A backoff still in the future does not call the host. */
  fun recover() {
    val time = now()
    if (retryAt > time) {
      message = OccupiedMessage
      return
    }
    if (token.isNotEmpty() && host.hello(token) == 200) {
      message = ""
      return
    }
    token = ""
    pairCalls += 1
    when (host.pair()) {
      200 -> {
        token = "fresh-token"
        retryAt = 0L
        failureIndex = 0
        message = ""
      }
      409 -> {
        val delay = pulseRetryDelayMs(failureIndex, 999)
        failureIndex += 1
        retryAt = time + delay
        message = OccupiedMessage
      }
      else -> message = "The desktop did not accept the connection."
    }
  }
}
