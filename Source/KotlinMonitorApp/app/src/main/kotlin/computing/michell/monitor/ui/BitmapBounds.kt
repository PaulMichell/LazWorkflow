package computing.michell.monitor.ui

/* Bitmap bounds before any pixel allocation (c) 2026 Michell Computing. */

import android.graphics.Bitmap
import android.graphics.BitmapFactory

const val MaxDecodedLongEdge = 2048
const val DecodedBytesPerPixel = 4

/** ARGB_8888 size of a square at the long-edge cap. This is an app limit, not a wire limit. */
const val MaxDecodedBytes = MaxDecodedLongEdge.toLong() * MaxDecodedLongEdge * DecodedBytesPerPixel

data class BitmapBoundsPlan(
  val allocate: Boolean,
  val sampleSize: Int
)

/**
 * Decides whether a bounds pair may be decoded.
 * A non-positive edge is refused. viewWidth, when known, may sample smaller. It must not raise these caps.
 * viewWidth of 0 does not limit the width. sampleSize is a power of two and is meaningful only when allocate is true.
 */
fun bitmapBoundsPlan(width: Int, height: Int, viewWidth: Int = 0): BitmapBoundsPlan {
  if (width <= 0 || height <= 0) return BitmapBoundsPlan(false, 0)
  val widthLimit = if (viewWidth > 0) viewWidth else Int.MAX_VALUE
  var sample = 1
  while (true) {
    val sampledWidth = width / sample
    val sampledHeight = height / sample
    if (sampledWidth <= 0 || sampledHeight <= 0) return BitmapBoundsPlan(false, 0)
    val bytes = decodedBytes(sampledWidth, sampledHeight)
    if (bytes != null) {
      val longEdge = if (sampledWidth >= sampledHeight) sampledWidth else sampledHeight
      if (longEdge <= MaxDecodedLongEdge && bytes <= MaxDecodedBytes && sampledWidth <= widthLimit) {
        return BitmapBoundsPlan(true, sample)
      }
    }
    if (sample > Int.MAX_VALUE / 2) return BitmapBoundsPlan(false, 0)
    sample *= 2
  }
}

/** Preview ignores the conversation column. A portrait column must not become the zoom source. */
fun previewBitmapPlan(width: Int, height: Int): BitmapBoundsPlan = bitmapBoundsPlan(width, height)

internal fun decodeCachedBitmap(path: String, viewWidth: Int): Bitmap? {
  val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
  BitmapFactory.decodeFile(path, bounds)
  return decodePlannedBitmap(path, bitmapBoundsPlan(bounds.outWidth, bounds.outHeight, viewWidth), scaleToDensity = true)
}

internal fun decodePreviewBitmap(path: String): Bitmap? {
  val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
  BitmapFactory.decodeFile(path, bounds)
  // Density scaling would turn the stored file back into a screen thumbnail.
  return decodePlannedBitmap(path, previewBitmapPlan(bounds.outWidth, bounds.outHeight), scaleToDensity = false)
}

private fun decodePlannedBitmap(path: String, plan: BitmapBoundsPlan, scaleToDensity: Boolean): Bitmap? {
  if (!plan.allocate) return null
  return BitmapFactory.decodeFile(path, BitmapFactory.Options().apply {
    inSampleSize = plan.sampleSize
    inScaled = scaleToDensity
  })
}

/** Four bytes per pixel. Returns null when the multiply would overflow. */
fun decodedBytes(width: Int, height: Int): Long? {
  if (width <= 0 || height <= 0) return null
  val area = width.toLong() * height.toLong()
  if (area > Long.MAX_VALUE / DecodedBytesPerPixel) return null
  return area * DecodedBytesPerPixel
}
