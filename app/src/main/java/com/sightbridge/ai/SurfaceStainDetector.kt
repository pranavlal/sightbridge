package com.sightbridge.ai

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** A color cue for staining on mostly light, neutral objects; it cannot establish cleanliness. */
internal class SurfaceStainDetector {
    private data class Candidate(val box: ObjectBox, val label: String?, val count: Int)
    private var previous = emptyList<Candidate>()
    private var geometry: String? = null
    private var lastMs: Long? = null

    data class Result(val stained: List<LocatedObject>, val needsConfirmation: Boolean)

    fun reset() { previous = emptyList(); geometry = null; lastMs = null }

    fun analyze(pixels: IntArray, width: Int, height: Int, objects: List<LocatedObject>,
                nowMs: Long, geometryKey: String): Result {
        require(width > 0 && height > 0 && pixels.size == width * height)
        if (geometry != geometryKey || lastMs?.let { nowMs < it || nowMs - it > 8_000 } == true) reset()
        geometry = geometryKey
        lastMs = nowMs
        val next = objects.filter { it.box.valid && !it.visualRegion && it.label != "person" &&
            looksStained(pixels, width, height, it.box) }.map { objectInFrame ->
            val prior = previous.filter { it.box.sameRegion(objectInFrame.box) && it.label == objectInFrame.label }
                .maxByOrNull { it.box.iou(objectInFrame.box) }
            Candidate(objectInFrame.box, objectInFrame.label, min(2, (prior?.count ?: 0) + 1))
        }
        previous = next
        return Result(next.filter { it.count >= 2 }.map { LocatedObject(it.label, it.box) },
            next.any { it.count < 2 })
    }

    companion object {
        /** Require both a neutral light base and a sizable warm-colored patch inside the box. */
        internal fun looksStained(pixels: IntArray, width: Int, height: Int, box: ObjectBox): Boolean {
            if (!box.valid || box.area < 0.005f) return false
            val insetX = (box.right - box.left) * 0.1f
            val insetY = (box.bottom - box.top) * 0.1f
            val left = ((box.left + insetX) * width).toInt().coerceIn(0, width - 1)
            val right = ((box.right - insetX) * width).toInt().coerceIn(left + 1, width)
            val top = ((box.top + insetY) * height).toInt().coerceIn(0, height - 1)
            val bottom = ((box.bottom - insetY) * height).toInt().coerceIn(top + 1, height)
            var lightNeutral = 0
            var warmPatch = 0
            val total = (right - left) * (bottom - top)
            if (total < 64) return false
            for (y in top until bottom) for (x in left until right) {
                val pixel = pixels[y * width + x]
                val r = pixel ushr 16 and 255
                val g = pixel ushr 8 and 255
                val b = pixel and 255
                val high = max(r, max(g, b))
                val low = min(r, min(g, b))
                if (low >= 170 && high - low <= 35) lightNeutral++
                val red = r >= 110 && r >= g + 40 && r >= b + 45
                val yellow = r >= 145 && g >= 110 && b <= min(r, g) - 55 && abs(r - g) <= 75
                val brown = r in 70..180 && g in 35..140 && r >= g + 25 && b <= g - 15
                if (red || yellow || brown) warmPatch++
            }
            return lightNeutral >= total * 0.4 && warmPatch >= max(16, (total * 0.05).toInt())
        }
    }
}
