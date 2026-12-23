package com.sightbridge.ai

import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/** Tracks image expansion. It estimates time to contact, never metric distance or a safe path. */
internal class MonocularCollisionTracker {
    data class Frame(
        val luma: IntArray, val width: Int, val height: Int, val timeMs: Long,
        val geometry: String, val objects: List<LocatedObject>,
        val analysisId: Long, val analysisAgeMs: Long
    )
    data class Result(val alert: String? = null, val announce: Boolean = false)
    internal data class Motion(val scale: Double, val dx: Double, val dy: Double)
    private data class PointMatch(val x: Int, val y: Int, val nextX: Int, val nextY: Int)
    private data class Growth(val timeMs: Long, val logScale: Double)
    private data class Target(var box: ObjectBox, val label: String?, var analysisId: Long)

    private var previous: Frame? = null
    private var target: Target? = null
    private val growth = ArrayDeque<Growth>()
    private var consecutiveWarnings = 0
    private var alertUntilMs = 0L
    private var lastAnnouncementMs = Long.MIN_VALUE

    fun reset() {
        previous = null; target = null; growth.clear(); consecutiveWarnings = 0
        alertUntilMs = 0; lastAnnouncementMs = Long.MIN_VALUE
    }

    fun update(frame: Frame): Result {
        require(frame.width > 0 && frame.height > 0 && frame.luma.size == frame.width * frame.height)
        val old = previous
        if (old == null || old.geometry != frame.geometry || old.width != frame.width ||
            old.height != frame.height || frame.timeMs <= old.timeMs || frame.timeMs - old.timeMs > 300) {
            reset()
            previous = frame
            return Result()
        }
        val candidate = frame.objects.filter { it.box.valid && it.box.area >= 0.025f &&
            it.box.centerX in 0.32f..0.68f && it.box.bottom >= 0.42f }
            .maxByOrNull { it.box.area }
        if (candidate == null || frame.analysisAgeMs > 7_000) {
            previous = frame
            target = null; growth.clear(); consecutiveWarnings = 0; alertUntilMs = 0
            return Result()
        }
        val tracked = target
        if (tracked == null || tracked.analysisId != frame.analysisId) {
            if (tracked == null || !tracked.box.sameRegion(candidate.box) || tracked.label != candidate.label) {
                growth.clear(); consecutiveWarnings = 0; alertUntilMs = 0
            }
            target = Target(candidate.box, candidate.label, frame.analysisId)
            previous = frame
            return Result()
        }
        if (frame.timeMs - old.timeMs < 45) return currentAlert(frame.timeMs)
        previous = frame
        val motion = estimateMotion(old.luma, frame.luma, frame.width, frame.height, tracked.box)
        if (motion == null || motion.scale !in 0.985..1.14) {
            growth.clear(); consecutiveWarnings = 0
            return currentAlert(frame.timeMs)
        }
        val projected = project(tracked.box, motion, frame.width, frame.height)
        if (projected == null || projected.area > 0.9f) {
            growth.clear(); consecutiveWarnings = 0
            return currentAlert(frame.timeMs)
        }
        tracked.box = projected
        if (motion.scale < 0.995) growth.clear()
        else growth.addLast(Growth(frame.timeMs, ln(motion.scale)))
        while (growth.isNotEmpty() && frame.timeMs - growth.first().timeMs > 850) growth.removeFirst()
        val durationMs = if (growth.isEmpty()) 0 else frame.timeMs - growth.first().timeMs
        val expansion = exp(growth.sumOf { it.logScale }) - 1.0
        val timeToContact = if (expansion > 0) durationMs / 1000.0 / expansion else Double.POSITIVE_INFINITY
        val likely = growth.size >= 5 && durationMs >= 350 && expansion >= 0.12 &&
            timeToContact <= 2.0 && projected.centerX in 0.32f..0.68f && projected.bottom >= 0.5f
        consecutiveWarnings = if (likely) min(2, consecutiveWarnings + 1) else 0
        if (consecutiveWarnings >= 2) {
            alertUntilMs = frame.timeMs + 1_200
            val announce = lastAnnouncementMs == Long.MIN_VALUE || frame.timeMs - lastAnnouncementMs >= 5_000
            if (announce) lastAnnouncementMs = frame.timeMs
            return Result(message(tracked.label), announce)
        }
        return currentAlert(frame.timeMs)
    }

    private fun currentAlert(nowMs: Long) = if (nowMs <= alertUntilMs && target != null)
        Result(message(target?.label)) else Result()

    private fun message(label: String?) = if (label.isNullOrBlank()) "Caution. Possible collision ahead."
        else "Caution. Possible collision with $label ahead."

    private fun project(box: ObjectBox, motion: Motion, width: Int, height: Int): ObjectBox? {
        val cx = box.centerX * width
        val cy = box.centerY * height
        val result = ObjectBox(
            ((cx + (box.left * width - cx) * motion.scale + motion.dx) / width).toFloat(),
            ((cy + (box.top * height - cy) * motion.scale + motion.dy) / height).toFloat(),
            ((cx + (box.right * width - cx) * motion.scale + motion.dx) / width).toFloat(),
            ((cy + (box.bottom * height - cy) * motion.scale + motion.dy) / height).toFloat()
        )
        return result.takeIf { it.valid }
    }

    /** Sparse block matches, then separate horizontal and vertical expansion fits. */
    internal fun estimateMotion(before: IntArray, after: IntArray, width: Int, height: Int, box: ObjectBox): Motion? {
        if (!box.valid || before.size != width * height || after.size != before.size) return null
        val left = max(10, (box.left * width).toInt() + 4)
        val right = min(width - 11, (box.right * width).toInt() - 4)
        val top = max(10, (box.top * height).toInt() + 4)
        val bottom = min(height - 11, (box.bottom * height).toInt() - 4)
        if (right - left < 20 || bottom - top < 18) return null
        val matches = ArrayList<PointMatch>()
        for (row in 0 until 6) for (column in 0 until 8) {
            val x = left + (column + 1) * (right - left) / 9
            val y = top + (row + 1) * (bottom - top) / 7
            val horizontalEdge = abs(before[y * width + x - 2] - before[y * width + x + 2])
            val verticalEdge = abs(before[(y - 2) * width + x] - before[(y + 2) * width + x])
            if (horizontalEdge + verticalEdge < 30) continue
            var best = Int.MAX_VALUE
            var second = Int.MAX_VALUE
            var bestX = x
            var bestY = y
            for (dy in -7..7) for (dx in -7..7) {
                val nx = x + dx
                val ny = y + dy
                var error = 0
                for (py in -2..2) for (px in -2..2) {
                    error += abs(before[(y + py) * width + x + px] - after[(ny + py) * width + nx + px])
                }
                if (error < best) { second = best; best = error; bestX = nx; bestY = ny }
                else if (error < second) second = error
            }
            if (best <= 750 && second >= best * 1.08 + 10) matches.add(PointMatch(x, y, bestX, bestY))
        }
        if (matches.size < 10) return null
        val medianDx = matches.map { it.nextX - it.x }.sorted()[matches.size / 2]
        val medianDy = matches.map { it.nextY - it.y }.sorted()[matches.size / 2]
        val inliers = matches.filter { abs(it.nextX - it.x - medianDx) <= 4 &&
            abs(it.nextY - it.y - medianDy) <= 4 }
        if (inliers.size < 10 || inliers.maxOf { it.x } - inliers.minOf { it.x } < 16 ||
            inliers.maxOf { it.y } - inliers.minOf { it.y } < 12) return null
        val px = inliers.map { it.x }.average()
        val py = inliers.map { it.y }.average()
        val qx = inliers.map { it.nextX }.average()
        val qy = inliers.map { it.nextY }.average()
        val denomX = inliers.sumOf { (it.x - px) * (it.x - px) }
        val denomY = inliers.sumOf { (it.y - py) * (it.y - py) }
        if (denomX < 100 || denomY < 100) return null
        val sx = inliers.sumOf { (it.x - px) * (it.nextX - qx) } / denomX
        val sy = inliers.sumOf { (it.y - py) * (it.nextY - qy) } / denomY
        if (sx <= 0 || sy <= 0 || abs(sx - sy) > 0.045) return null
        return Motion(sqrt(sx * sy), qx - px, qy - py)
    }
}
