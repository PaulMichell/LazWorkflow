package computing.michell.monitor.ui

/* Image preview stays open across a configuration change (c) 2026 Michell Computing. */

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ConversationImageTest {
  @Test
  fun rotationDismissIsNotAClose() {
    assertTrue(imagePreviewSurvivesDismiss(true))
    assertFalse(imagePreviewSurvivesDismiss(false))
  }

  @Test
  fun zoomOutFromFitIsFractional() {
    val next = previewScale(1f, PreviewZoomOutFactor)
    assertTrue(next < 1f)
    assertTrue(next >= PreviewMinScale)
    assertTrue(previewZoomOutEnabled(1f))
    assertEquals(PreviewMinScale, previewScale(PreviewMinScale, PreviewZoomOutFactor), 0.0001f)
    assertFalse(previewZoomOutEnabled(PreviewMinScale))
  }
}
