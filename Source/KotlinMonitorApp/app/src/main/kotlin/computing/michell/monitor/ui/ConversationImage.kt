package computing.michell.monitor.ui

/* Full-screen preview of a cached conversation image (c) 2026 Michell Computing.

   Rotation is handled by the activity, so the preview stays up. The dialog
   window is fitted to the new screen, and a dismiss during a configuration
   change is not a close. */

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.graphics.Bitmap
import android.view.WindowManager
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.material3.Button
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider

data class OpenImagePreview(val id: String, val name: String)

/** Screen frame the preview fits. A change means the window must be laid out again. */
data class PreviewFrame(val orientation: Int, val widthDp: Int, val heightDp: Int)

/** Long press opens the hosted preview. The default does nothing until the shell provides one. */
internal val LocalOpenImagePreview = staticCompositionLocalOf<(String, String) -> Unit> { { _, _ -> } }

/** A configuration change dismisses the dialog window. The preview stays and lays out again. */
fun imagePreviewSurvivesDismiss(changingConfigurations: Boolean): Boolean = changingConfigurations

@Composable
internal fun ConversationImage(bitmap: Bitmap, name: String, hostGeneration: Int, imageId: String) {
  val openPreview = LocalOpenImagePreview.current
  Image(
    bitmap.asImageBitmap(), contentDescription = name,
    modifier = Modifier.pointerInput(hostGeneration, imageId) {
      detectTapGestures(onLongPress = { openPreview(imageId, name) })
    }.semantics { onLongClick("Preview image") { openPreview(imageId, name); true } }
  )
}

@Composable
internal fun ConversationImagePreviewHost(preview: OpenImagePreview?, bitmap: Bitmap?, onDismiss: () -> Unit) {
  if (preview == null) return
  val context = LocalContext.current
  // Read the activity configuration. The dialog's own view may not be told it changed.
  val configuration = LocalConfiguration.current
  val frame = PreviewFrame(configuration.orientation, configuration.screenWidthDp, configuration.screenHeightDp)
  Dialog(
    onDismissRequest = {
      if (!imagePreviewSurvivesDismiss(activityChangingConfigurations(context))) onDismiss()
    },
    properties = DialogProperties(usePlatformDefaultWidth = false)
  ) {
    RefitPreviewWindow(frame)
    if (bitmap != null) ImagePreview(bitmap, preview.name, frame, onDismiss)
    else {
      Box(Modifier.fillMaxSize().background(Color.Black).safeDrawingPadding(), contentAlignment = Alignment.Center) {
        Button(onClick = onDismiss) { Text("Close") }
      }
    }
  }
}

@Composable
private fun RefitPreviewWindow(frame: PreviewFrame) {
  val view = LocalView.current
  LaunchedEffect(frame) {
    val window = ((view as? DialogWindowProvider) ?: (view.parent as? DialogWindowProvider))?.window ?: return@LaunchedEffect
    window.setLayout(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT)
    view.requestLayout()
  }
}

@Composable
private fun ImagePreview(bitmap: Bitmap, name: String, frame: PreviewFrame, onClose: () -> Unit) {
  // A new orientation changes the window. Fit again instead of keeping the old pan.
  var viewport by remember { mutableStateOf(IntSize.Zero) }
  var scale by remember(bitmap, viewport, frame) { mutableFloatStateOf(1f) }
  var offset by remember(bitmap, viewport, frame) { mutableStateOf(Offset.Zero) }

  fun transform(factor: Float, pan: Offset = Offset.Zero, focus: Offset = Offset.Zero) {
    val next = (scale * factor).coerceIn(1f, 8f)
    // Keep the point under the fingers stationary while scaling around the image centre.
    val position = (offset - focus) * (next / scale) + focus + pan
    val fit = minOf(viewport.width.toFloat() / bitmap.width, viewport.height.toFloat() / bitmap.height)
    val limitX = ((bitmap.width * fit * next - viewport.width) / 2).coerceAtLeast(0f)
    val limitY = ((bitmap.height * fit * next - viewport.height) / 2).coerceAtLeast(0f)
    offset = Offset(position.x.coerceIn(-limitX, limitX), position.y.coerceIn(-limitY, limitY))
    scale = next
  }

  Column(Modifier.fillMaxSize().background(Color.Black).safeDrawingPadding()) {
    Box(
      Modifier.weight(1f).fillMaxWidth().clipToBounds().onSizeChanged { viewport = it }
        .pointerInput(bitmap, viewport) {
          detectTransformGestures { centroid, pan, zoom, _ ->
            transform(zoom, pan, centroid - Offset(size.width / 2f, size.height / 2f))
          }
        }
    ) {
      Image(bitmap.asImageBitmap(), contentDescription = name, modifier = Modifier.fillMaxSize().graphicsLayer {
        scaleX = scale
        scaleY = scale
        translationX = offset.x
        translationY = offset.y
      })
    }
    Row(
      Modifier.fillMaxWidth().padding(8.dp),
      horizontalArrangement = Arrangement.SpaceEvenly,
      verticalAlignment = Alignment.CenterVertically
    ) {
      Button(onClick = { transform(0.8f) }, enabled = scale > 1f) { Text("−") }
      Button(onClick = { transform(1f / scale) }) { Text("Fit") }
      Button(onClick = { transform(1.25f) }, enabled = scale < 8f) { Text("+") }
      Button(onClick = onClose) { Text("Close") }
    }
  }
}

private fun activityChangingConfigurations(context: Context): Boolean {
  var current = context
  while (current is ContextWrapper) {
    if (current is Activity) return current.isChangingConfigurations
    current = current.baseContext
  }
  return false
}
