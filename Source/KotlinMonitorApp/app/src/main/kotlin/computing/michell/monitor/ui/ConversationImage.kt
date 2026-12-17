package computing.michell.monitor.ui

/* Full-screen preview of a stored conversation image (c) 2026 Michell Computing.

   The preview decodes the stored file. The conversation column sample is only
   a thumbnail, and in portrait that sample is what zoom used to enlarge.
   Rotation is handled by the activity, so the preview stays up. The dialog
   window is fitted to the screen, and a dismiss during a configuration
   change is not a close. */

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.graphics.Bitmap
import android.view.View
import android.view.Window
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
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider

data class OpenImagePreview(val id: String, val name: String)

/** Screen frame the preview fits. A change means the window must be laid out again. */
data class PreviewFrame(val orientation: Int, val widthDp: Int, val heightDp: Int)

const val PreviewMinScale = 0.25f
const val PreviewMaxScale = 8f
const val PreviewZoomOutFactor = 0.8f
const val PreviewZoomInFactor = 1.25f

/** Long press opens the hosted preview. The default does nothing until the shell provides one. */
internal val LocalOpenImagePreview = staticCompositionLocalOf<(String, String) -> Unit> { { _, _ -> } }

/** A configuration change dismisses the dialog window. The preview stays and lays out again. */
fun imagePreviewSurvivesDismiss(changingConfigurations: Boolean): Boolean = changingConfigurations

/** Fit is scale 1. Zoom out may continue through fractions down to [PreviewMinScale]. */
fun previewScale(scale: Float, factor: Float): Float {
  val current = if (scale.isFinite() && scale > 0f) scale else 1f
  val step = if (factor.isFinite() && factor > 0f) factor else 1f
  return (current * step).coerceIn(PreviewMinScale, PreviewMaxScale)
}

fun previewZoomOutEnabled(scale: Float): Boolean = scale > PreviewMinScale + 0.001f

fun previewZoomInEnabled(scale: Float): Boolean = scale < PreviewMaxScale - 0.001f

/** The dialog content view is not always the window provider on the first frame. */
internal fun dialogWindowOf(view: View): Window? {
  if (view is DialogWindowProvider) return view.window
  var parent = view.parent
  var hops = 0
  while (parent != null && hops < 12) {
    if (parent is DialogWindowProvider) return parent.window
    parent = parent.parent
    hops += 1
  }
  return null
}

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
    properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)
  ) {
    RefitPreviewWindow(frame)
    if (bitmap != null) ImagePreview(bitmap, preview.name, preview.id, frame, onDismiss)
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
  val fitted = remember(view, frame) { mutableStateOf(false) }
  fun fit() {
    if (fitted.value) return
    val window = dialogWindowOf(view) ?: return
    window.setLayout(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT)
    fitted.value = true
    view.requestLayout()
  }
  // The first frame can run before the dialog view is attached. Fit again when it is.
  SideEffect { fit() }
  DisposableEffect(view, frame) {
    val listener = object : View.OnAttachStateChangeListener {
      override fun onViewAttachedToWindow(attached: View) { fit() }
      override fun onViewDetachedFromWindow(detached: View) {}
    }
    view.addOnAttachStateChangeListener(listener)
    fit()
    onDispose { view.removeOnAttachStateChangeListener(listener) }
  }
}

@Composable
private fun ImagePreview(bitmap: Bitmap, name: String, imageId: String, frame: PreviewFrame, onClose: () -> Unit) {
  // A new orientation changes the window. Fit again instead of keeping the old pan.
  var viewport by remember { mutableStateOf(IntSize.Zero) }
  var scale by remember(imageId, viewport, frame) { mutableFloatStateOf(1f) }
  var offset by remember(imageId, viewport, frame) { mutableStateOf(Offset.Zero) }

  fun transform(factor: Float, pan: Offset = Offset.Zero, focus: Offset = Offset.Zero) {
    val next = previewScale(scale, factor)
    val ratio = if (scale == 0f) 1f else next / scale
    val position = (offset - focus) * ratio + focus + pan
    val fit = if (bitmap.width < 1 || bitmap.height < 1 || viewport.width < 1 || viewport.height < 1) 1f
      else minOf(viewport.width.toFloat() / bitmap.width, viewport.height.toFloat() / bitmap.height)
    val limitX = ((bitmap.width * fit * next - viewport.width) / 2f).coerceAtLeast(0f)
    val limitY = ((bitmap.height * fit * next - viewport.height) / 2f).coerceAtLeast(0f)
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
      Image(
        bitmap.asImageBitmap(),
        contentDescription = name,
        contentScale = ContentScale.Fit,
        modifier = Modifier.fillMaxSize().graphicsLayer {
          scaleX = scale
          scaleY = scale
          translationX = offset.x
          translationY = offset.y
        }
      )
    }
    Row(
      Modifier.fillMaxWidth().padding(8.dp),
      horizontalArrangement = Arrangement.spacedBy(4.dp),
      verticalAlignment = Alignment.CenterVertically
    ) {
      // Equal weights. SpaceEvenly pushed the minus control off a narrow portrait row.
      PreviewControl("−", previewZoomOutEnabled(scale)) { transform(PreviewZoomOutFactor) }
      PreviewControl("Fit", true) { transform(if (scale > 0f) 1f / scale else 1f) }
      PreviewControl("+", previewZoomInEnabled(scale)) { transform(PreviewZoomInFactor) }
      PreviewControl("Close", true, onClose)
    }
  }
}

@Composable
private fun RowScope.PreviewControl(label: String, enabled: Boolean, onClick: () -> Unit) {
  Button(
    onClick = onClick,
    enabled = enabled,
    modifier = Modifier.weight(1f),
    contentPadding = PaddingValues(horizontal = 2.dp, vertical = 8.dp)
  ) {
    Text(label, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis)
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
