package computing.michell.monitor

/* The screen-off watch starts, updates, and stops from pulses.
   (c) 2026 Michell Computing. */

import android.app.Notification
import android.app.NotificationManager
import android.os.Looper
import computing.michell.monitor.net.PulseFetch
import computing.michell.monitor.net.PulseIntervalDefaultMs
import computing.michell.monitor.net.PulseLoop
import computing.michell.monitor.net.PulseSource
import computing.michell.monitor.net.parseMonitorTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28])
class MonitorWatchServiceTest {
  @Test
  fun aPlanRunStartsUpdatesAndStopsTheWatch() {
    val since = "2026-07-16T11:52:00Z"
    val firstNow = parseMonitorTime(since)
    val secondNow = firstNow + 12 * 60_000L + 4_000L
    val loop = PulseLoop(PulseSource { PulseFetch.TimedOut })
    WatchBridge.attach(loop)
    val controller = Robolectric.buildService(
      MonitorWatchService::class.java,
      android.content.Intent(org.robolectric.RuntimeEnvironment.getApplication(), MonitorWatchService::class.java)
        .putExtra(MonitorWatchService.ExtraPulse, planPulse(true, "Thinking", since))
        .putExtra(MonitorWatchService.ExtraNow, firstNow)
    ).create()
    try {
      controller.startCommand(0, 0)
      val service = controller.get()
      assertEquals(WatchIntervalMs, loop.intervalMs)
      shadowOf(Looper.getMainLooper()).idle()
      assertTrue(noticeText(service, 56122).contains("Plan 3.2"))
      assertTrue(noticeText(service, 56122).contains("Thinking"))
      service.applyPulse(planPulse(true, "Running build", since), secondNow)
      shadowOf(Looper.getMainLooper()).idle()
      assertEquals("Plan 3.2 · Running build · 12:04", noticeText(service, 56122))
      service.applyPulse(planPulse(false, "", since), secondNow)
      shadowOf(Looper.getMainLooper()).idle()
      assertTrue(shadowOf(service).isStoppedBySelf)
      assertEquals("Plan finished", noticeText(service, 56123))
      assertFalse(WatchBridge.active)
      assertEquals(PulseIntervalDefaultMs, loop.intervalMs)
    } finally {
      WatchBridge.detach(loop)
      loop.close()
      controller.destroy()
    }
  }

  @Test
  fun anApprovalInTheBackgroundPostsAHeadsUpThatOpensTheSheetAndClears() {
    val since = "2026-07-16T11:52:00Z"
    val now = parseMonitorTime(since)
    val loop = PulseLoop(PulseSource { PulseFetch.TimedOut })
    WatchBridge.attach(loop)
    val controller = Robolectric.buildService(
      MonitorWatchService::class.java,
      android.content.Intent(org.robolectric.RuntimeEnvironment.getApplication(), MonitorWatchService::class.java)
        .putExtra(MonitorWatchService.ExtraPulse, planPulse(true, "Thinking", since))
        .putExtra(MonitorWatchService.ExtraNow, now)
    ).create()
    try {
      controller.startCommand(0, 0)
      val service = controller.get()
      val manager = service.getSystemService(NotificationManager::class.java)
      assertFalse(manager.activeNotifications.any { it.id == MonitorWatchService.ApprovalId })
      service.applyPulse(approvalPulse("tool-7", "Edit", "Replace the header comment", since), now)
      val posted = manager.activeNotifications.first { it.id == MonitorWatchService.ApprovalId }
      assertEquals("Edit · Replace the header comment", noticeText(service, MonitorWatchService.ApprovalId))
      assertEquals("monitor-approval", posted.notification.channelId)
      assertEquals(NotificationManager.IMPORTANCE_HIGH, manager.getNotificationChannel("monitor-approval").importance)
      val tap = posted.notification.contentIntent
      assertNotNull(tap)
      val opened = shadowOf(tap).savedIntent
      assertEquals(MainActivity::class.java.name, opened.component?.className)
      assertTrue(opened.getBooleanExtra(MonitorWatchService.ExtraOpenApproval, false))
      // The approval is answered: the next pulse no longer carries it, so the heads-up goes.
      service.applyPulse(planPulse(true, "Running build", since), now)
      assertFalse(manager.activeNotifications.any { it.id == MonitorWatchService.ApprovalId })
      // A second approval posts again, and the end of the run clears it.
      service.applyPulse(approvalPulse("tool-8", "Bash", "", since), now)
      assertEquals("Bash", noticeText(service, MonitorWatchService.ApprovalId))
      service.applyPulse(planPulse(false, "", since), now)
      assertFalse(manager.activeNotifications.any { it.id == MonitorWatchService.ApprovalId })
    } finally {
      WatchBridge.detach(loop)
      loop.close()
      controller.destroy()
    }
  }

  @Test
  fun returningToTheAppClearsTheApprovalHeadsUp() {
    val since = "2026-07-16T11:52:00Z"
    val app = org.robolectric.RuntimeEnvironment.getApplication()
    val controller = Robolectric.buildService(
      MonitorWatchService::class.java,
      android.content.Intent(app, MonitorWatchService::class.java)
        .putExtra(MonitorWatchService.ExtraPulse, approvalPulse("tool-9", "Write", "New unit", since))
        .putExtra(MonitorWatchService.ExtraNow, parseMonitorTime(since))
    ).create()
    try {
      controller.startCommand(0, 0)
      val manager = app.getSystemService(NotificationManager::class.java)
      assertTrue(manager.activeNotifications.any { it.id == MonitorWatchService.ApprovalId })
      MonitorWatchService.stop(app)
      assertFalse(manager.activeNotifications.any { it.id == MonitorWatchService.ApprovalId })
    } finally {
      controller.destroy()
    }
  }
}

private fun noticeText(service: MonitorWatchService, id: Int): String {
  val manager = service.getSystemService(NotificationManager::class.java)
  val status = manager.activeNotifications.first { it.id == id }
  return status.notification.extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty()
}

private fun planPulse(running: Boolean, activity: String, since: String): String {
  return """{"status":{"sending":false,"plan_running":$running,"activity":"$activity","activity_since":"$since"},"plan":{"item":"3.2","running":$running}}"""
}

private fun approvalPulse(id: String, tool: String, summary: String, since: String): String {
  return """{"status":{"sending":true,"plan_running":true,"activity":"Waiting","activity_since":"$since","remote_approval":true},""" +
    """"plan":{"item":"3.2","running":true},"approval":{"id":"$id","tool_name":"$tool","summary":"$summary"}}"""
}
