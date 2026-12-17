package computing.michell.monitor.ui

/* Image preview stays open across a configuration change (c) 2026 Michell Computing. */

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ConversationImageTest {
  @Test
  fun rotationDismissIsNotAClose() {
    assertTrue(imagePreviewSurvivesDismiss(true))
    assertFalse(imagePreviewSurvivesDismiss(false))
  }
}
