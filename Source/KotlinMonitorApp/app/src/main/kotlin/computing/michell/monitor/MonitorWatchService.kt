package computing.michell.monitor

/* Foreground hold while a desktop run continues and the screen is off.
   (c) 2026 Michell Computing.

   PulseLoop stays the only connection. This service slows that loop to five
   seconds and shows the activity. A pulse that clears the run, or a disconnect,
   stops the service. Only a finished run posts the completion notice.

   A pulse that first carries an approval posts a heads-up notice, because an
   unseen remote approval stalls the whole turn. Tapping it opens the app on the
   approval sheet. A pulse without the approval, the end of the run, or the app
   coming back to the foreground clears it. A disconnect leaves it: the desktop
   may still be waiting, and the tap reconnects. */

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

class MonitorWatchService : Service() {
  private var wasPlan = false
  private var completionPosted = false
  private var approvalPosted = ""
  private val onPulse: (String) -> Unit = { json -> applyPulse(json, System.currentTimeMillis()) }

  override fun onBind(intent: Intent?): IBinder? = null

  override fun onCreate() {
    super.onCreate()
    running = true
    WatchBridge.setWatching(true)
    WatchBridge.listen(onPulse)
  }

  override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
    val json = intent?.getStringExtra(ExtraPulse).orEmpty()
    val now = intent?.getLongExtra(ExtraNow, System.currentTimeMillis()) ?: System.currentTimeMillis()
    val snapshot = watchSnapshotOf(json)
    val text = if (snapshot != null && snapshot.watching) watchNotificationText(snapshot, now) else getString(R.string.monitor_hold_text)
    if (snapshot?.planRunning == true) wasPlan = true
    try {
      val notice = ongoing(text)
      if (Build.VERSION.SDK_INT >= 29) {
        startForeground(ForegroundId, notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
      } else {
        startForeground(ForegroundId, notice)
      }
    } catch (error: Exception) {
      stopWatch(completion = false)
      return START_NOT_STICKY
    }
    if (json.isNotEmpty()) applyPulse(json, now)
    return START_NOT_STICKY
  }

  override fun onDestroy() {
    running = false
    WatchBridge.unlisten(onPulse)
    WatchBridge.setWatching(false)
    super.onDestroy()
  }

  /** WatchBridge calls this from a background collector, and onStartCommand from the main thread. */
  @Synchronized
  internal fun applyPulse(json: String, nowMs: Long) {
    if (json.isEmpty()) {
      stopWatch(completion = false)
      return
    }
    val snapshot = watchSnapshotOf(json) ?: return
    noteApproval(snapshot)
    if (snapshot.watching) {
      if (snapshot.planRunning) wasPlan = true
      show(watchNotificationText(snapshot, nowMs))
      return
    }
    stopWatch(completion = true)
  }

  /** One heads-up per approval id. The same id again does not alert, and a pulse without one clears it. */
  private fun noteApproval(snapshot: WatchSnapshot) {
    if (snapshot.approvalId == approvalPosted) return
    val manager = getSystemService(NotificationManager::class.java) ?: return
    approvalPosted = snapshot.approvalId
    if (snapshot.approvalId.isEmpty()) {
      manager.cancel(ApprovalId)
      return
    }
    ensureApprovalChannel(manager)
    manager.notify(ApprovalId, approvalNotice(watchApprovalText(snapshot)))
  }

  private fun show(text: String) {
    val manager = getSystemService(NotificationManager::class.java) ?: return
    ensureChannel(manager)
    manager.notify(ForegroundId, ongoing(text))
  }

  private fun stopWatch(completion: Boolean) {
    WatchBridge.setWatching(false)
    if (completion && !completionPosted) {
      completionPosted = true
      val manager = getSystemService(NotificationManager::class.java)
      if (manager != null) {
        // A finished run has no approval left to answer.
        manager.cancel(ApprovalId)
        approvalPosted = ""
        ensureChannel(manager)
        manager.notify(CompletionId, completionNotice(watchCompletionText(wasPlan)))
      }
    }
    try {
      stopForeground(STOP_FOREGROUND_REMOVE)
    } catch (error: Exception) {
      // Foreground was never entered.
    }
    stopSelf()
  }

  private fun ongoing(text: String): Notification {
    ensureChannel(getSystemService(NotificationManager::class.java))
    return Notification.Builder(this, ChannelId)
      .setSmallIcon(R.drawable.ic_launcher_foreground)
      .setContentTitle(getString(R.string.monitor_hold_title))
      .setContentText(text)
      .setOngoing(true)
      .setOnlyAlertOnce(true)
      .build()
  }

  private fun completionNotice(text: String): Notification {
    return Notification.Builder(this, ChannelId)
      .setSmallIcon(R.drawable.ic_launcher_foreground)
      .setContentTitle(getString(R.string.monitor_hold_title))
      .setContentText(text)
      .setAutoCancel(true)
      .build()
  }

  private fun approvalNotice(text: String): Notification {
    val open = Intent(this, MainActivity::class.java)
      .putExtra(ExtraOpenApproval, true)
      .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
    val tap = PendingIntent.getActivity(this, ApprovalId, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    return Notification.Builder(this, ApprovalChannelId)
      .setSmallIcon(R.drawable.ic_launcher_foreground)
      .setContentTitle(getString(R.string.monitor_approval_needed))
      .setContentText(text)
      .setStyle(Notification.BigTextStyle().bigText(text))
      .setCategory(Notification.CATEGORY_REMINDER)
      .setContentIntent(tap)
      .setAutoCancel(true)
      .build()
  }

  private fun ensureChannel(manager: NotificationManager?) {
    if (Build.VERSION.SDK_INT < 26 || manager == null) return
    if (manager.getNotificationChannel(ChannelId) != null) return
    manager.createNotificationChannel(
      NotificationChannel(ChannelId, getString(R.string.monitor_watch_channel), NotificationManager.IMPORTANCE_LOW)
    )
  }

  /** High importance, so the notice peeks over other apps as a heads-up. */
  private fun ensureApprovalChannel(manager: NotificationManager) {
    if (manager.getNotificationChannel(ApprovalChannelId) != null) return
    manager.createNotificationChannel(
      NotificationChannel(ApprovalChannelId, getString(R.string.monitor_approvals), NotificationManager.IMPORTANCE_HIGH)
    )
  }

  companion object {
    const val ExtraPulse = "pulse"
    const val ExtraNow = "now"
    const val ExtraOpenApproval = "open_approval"
    private const val ForegroundId = 56122
    private const val CompletionId = 56123
    internal const val ApprovalId = 56124
    private const val ChannelId = "monitor-watch"
    private const val ApprovalChannelId = "monitor-approval"

    @Volatile var running: Boolean = false
      private set

    fun start(context: Context, pulseJson: String, nowMs: Long) {
      val intent = Intent(context, MonitorWatchService::class.java)
        .putExtra(ExtraPulse, pulseJson)
        .putExtra(ExtraNow, nowMs)
      try {
        context.startForegroundService(intent)
      } catch (error: Exception) {
        // A refused start leaves the existing loop at its normal interval.
      }
    }

    /** The app is in front again and shows its own approval sheet, so the heads-up goes too. */
    fun stop(context: Context) {
      context.getSystemService(NotificationManager::class.java)?.cancel(ApprovalId)
      try {
        context.stopService(Intent(context, MonitorWatchService::class.java))
      } catch (error: Exception) {
        // Already stopped.
      }
    }
  }
}
