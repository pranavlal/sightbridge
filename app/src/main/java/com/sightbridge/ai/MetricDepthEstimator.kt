package com.sightbridge.ai

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import java.nio.FloatBuffer
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Depth Anything V2 Small metric indoor model. Values are estimates, not measurements. */
class MetricDepthEstimator(context: Context) : AutoCloseable {
    private val environment = OrtEnvironment.getEnvironment()
    private val session = OrtSession.SessionOptions().use { options ->
        options.setIntraOpNumThreads(2)
        options.setInterOpNumThreads(1)
        environment.createSession(context.assets.open(ASSET).use { it.readBytes() }, options)
    }
    private val inputName = session.inputNames.first()

    fun estimate(upright: Bitmap, objects: List<LocatedObject>): List<LocatedObject> {
        if (objects.isEmpty()) return objects
        val scale = min(SIZE.toFloat() / upright.width, SIZE.toFloat() / upright.height)
        val drawWidth = upright.width * scale
        val drawHeight = upright.height * scale
        val offsetX = (SIZE - drawWidth) / 2f
        val offsetY = (SIZE - drawHeight) / 2f
        val letterboxed = Bitmap.createBitmap(SIZE, SIZE, Bitmap.Config.ARGB_8888)
        try {
            val canvas = Canvas(letterboxed)
            canvas.drawColor(Color.rgb(124, 116, 104)) // ImageNet mean: zero after normalization.
            canvas.drawBitmap(upright, null, RectF(offsetX, offsetY, offsetX + drawWidth, offsetY + drawHeight),
                Paint(Paint.FILTER_BITMAP_FLAG))
            val pixels = IntArray(SIZE * SIZE)
            letterboxed.getPixels(pixels, 0, SIZE, 0, 0, SIZE, SIZE)
            val input = FloatArray(3 * pixels.size)
            for (i in pixels.indices) {
                val pixel = pixels[i]
                input[i] = (((pixel ushr 16) and 255) / 255f - 0.485f) / 0.229f
                input[pixels.size + i] = (((pixel ushr 8) and 255) / 255f - 0.456f) / 0.224f
                input[2 * pixels.size + i] = ((pixel and 255) / 255f - 0.406f) / 0.225f
            }
            val depth = FloatArray(SIZE * SIZE)
            OnnxTensor.createTensor(environment, FloatBuffer.wrap(input), longArrayOf(1, 3, SIZE.toLong(), SIZE.toLong())).use { tensor ->
                session.run(mapOf(inputName to tensor)).use { result ->
                    (result[0] as OnnxTensor).floatBuffer.get(depth)
                }
            }
            return objects.map { item ->
                if (item.visualRegion) item else item.copy(estimatedDistanceMeters = sampleObjectDepth(depth, item.box,
                    offsetX / SIZE, offsetY / SIZE, drawWidth / SIZE, drawHeight / SIZE))
            }
        } finally {
            letterboxed.recycle()
        }
    }

    override fun close() { session.close() }

    companion object {
        private const val SIZE = 252
        private const val ASSET = "depth_anything_v2_metric_indoor_252.onnx"

        /** Samples the middle of a confirmed region to avoid its background and floor edges. */
        internal fun sampleObjectDepth(depth: FloatArray, box: ObjectBox,
                                       offsetX: Float = 0f, offsetY: Float = 0f,
                                       width: Float = 1f, height: Float = 1f): Float? {
            if (!box.valid || depth.size != SIZE * SIZE) return null
            val x0 = ((offsetX + width * (box.left * 0.7f + box.right * 0.3f)) * SIZE).roundToInt().coerceIn(0, SIZE - 1)
            val x1 = ((offsetX + width * (box.left * 0.3f + box.right * 0.7f)) * SIZE).roundToInt().coerceIn(0, SIZE - 1)
            val y0 = ((offsetY + height * (box.top * 0.7f + box.bottom * 0.3f)) * SIZE).roundToInt().coerceIn(0, SIZE - 1)
            val y1 = ((offsetY + height * (box.top * 0.3f + box.bottom * 0.7f)) * SIZE).roundToInt().coerceIn(0, SIZE - 1)
            val values = ArrayList<Float>()
            for (y in y0..max(y0, y1) step 2) for (x in x0..max(x0, x1) step 2) {
                val value = depth[y * SIZE + x]
                if (value.isFinite() && value in 0.3f..10f) values.add(value)
            }
            if (values.size < 9) return null
            values.sort()
            val median = values[values.size / 2]
            val spread = values[values.size * 3 / 4] - values[values.size / 4]
            if (spread > max(0.75f, median * 0.6f)) return null
            return median
        }
    }
}
