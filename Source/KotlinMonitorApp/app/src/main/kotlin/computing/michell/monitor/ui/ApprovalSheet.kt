package computing.michell.monitor.ui

/* Approval sheet. ChatGPT and Claude approvals use this same card (c) 2026 Michell Computing. */

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import computing.michell.monitor.ui.model.ApprovalNotice
import computing.michell.monitor.ui.model.ApprovalSubmission
import computing.michell.monitor.ui.model.MonitorUi

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ApprovalSheet(
  notice: ApprovalNotice, submission: ApprovalSubmission?, onAllow: () -> Unit, onDeny: () -> Unit, onDismiss: () -> Unit
) {
  ModalBottomSheet(onDismissRequest = onDismiss) {
    Column(modifier = Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
      Text(notice.toolName)
      Text(summaryText(notice.summary))
      if (!notice.decisionsAccepted) {
        Text("The decision is on the desktop.")
      } else {
        val enabled = submission == null || submission.failure != null
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
          Button(onClick = onAllow, enabled = enabled) { Text("Allow") }
          Button(onClick = onDeny, enabled = enabled) { Text("Deny") }
        }
        if (submission != null) {
          Text(submission.failure ?: if (submission.sending) "Sending decision…" else "Decision sent.")
        }
      }
    }
  }
}

internal fun MonitorUi.beginApprovalSubmission(decision: String): ApprovalSubmission? {
  val notice = approval?.takeIf { it.decisionsAccepted } ?: return null
  val blockedId = approvalSubmission?.takeIf { it.failure == null }?.toolId.orEmpty()
  if (approvalDelivery(notice.toolId, blockedId, notice.toolId, decision) == null) return null
  return ApprovalSubmission(notice.toolId)
}

internal fun MonitorUi.finishApprovalSubmission(request: ApprovalSubmission, failure: String?): MonitorUi {
  if (approvalSubmission !== request || approval?.toolId != request.toolId) return this
  return copy(approvalSubmission = request.copy(sending = false, failure = failure))
}

fun summaryText(summary: String): String {
  if (summary.length <= 240) return summary
  return summary.take(240) + "…"
}
