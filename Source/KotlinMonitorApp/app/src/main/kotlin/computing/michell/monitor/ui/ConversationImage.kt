package computing.michell.monitor.ui

/* Full-screen preview of a cached conversation image (c) 2026 Michell Computing. */

import android.graphics.Bitmap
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
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties

@Composable
internal fun ConversationImage(bitmap: Bitmap, name: String, hostGeneration: Int, imageId: String) {
  var open by remember(hostGeneration, imageId) { mutableStateOf(false) }
  Image(
    bitmap.asImageBitmap(), contentDescription = name,
    modifier = Modifier.pointerInput(hostGeneration, imageId) {
      detectTapGestures(onLongPress = { open = true })
    }.semantics { onLongClick("Preview image") { open = true; true } }
  )
  if (open) {
    Dialog(onDismissRequest = { open = false }, properties = DialogProperties(usePlatformDefaultWidth = false)) {
      ImagePreview(bitmap, name) { open = false }
    }
  }
}

@Composable
private fun ImagePreview(bitmap: Bitmap, name: String, onClose: () -> Unit) {
  var viewport by remember { mutableStateOf(IntSize.Zero) }
  var scale by remember(bitmap, viewport) { mutableFloatStateOf(1f) }
  var offset by remember(bitmap, viewport) { mutableStateOf(Offset.Zero) }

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
