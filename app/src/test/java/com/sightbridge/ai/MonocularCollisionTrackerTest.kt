package com.sightbridge.ai

import org.junit.Assert.*
import org.junit.Test
import java.util.Random
import kotlin.math.roundToInt

class MonocularCollisionTrackerTest {
    private val width = 160
    private val height = 90
    private val box = ObjectBox(.2f, .18f, .8f, .82f)
    private val objectInFrame = LocatedObject("chair", box)
    private val texture = IntArray(width * height).also { pixels ->
        val random = Random(21)
        val noise = IntArray(pixels.size) { random.nextInt(256) }
        for (y in 0 until height) for (x in 0 until width) {
            var sum = 0
            var count = 0
            for (dy in -1..1) for (dx in -1..1) {
                val nx = x + dx
                val ny = y + dy
                if (nx in 0 until width && ny in 0 until height) { sum += noise[ny * width + nx]; count++ }
            }
            pixels[y * width + x] = sum / count
        }
    }

    private fun scene(scale: Double = 1.0, shiftX: Double = 0.0): IntArray = IntArray(width * height) { index ->
        val x = index % width
        val y = index / width
        val sx = (width / 2.0 + (x - width / 2.0 - shiftX) / scale).roundToInt()
        val sy = (height / 2.0 + (y - height / 2.0) / scale).roundToInt()
        if (sx in 0 until width && sy in 0 until height) texture[sy * width + sx] else 128
    }

    private fun frame(pixels: IntArray, timeMs: Long, ageMs: Long = 100) =
        MonocularCollisionTracker.Frame(pixels, width, height, timeMs, "camera", listOf(objectInFrame), 1, ageMs)

    @Test fun warnsOnSustainedExpansionInTheForwardRegion() {
        val tracker = MonocularCollisionTracker()
        val announcements = mutableListOf<String>()
        for (i in 0..12) {
            val result = tracker.update(frame(scene(Math.pow(1.045, i.toDouble())), i * 100L))
            if (result.announce) announcements.add(result.alert.orEmpty())
        }
        assertEquals(listOf("Caution. Possible collision with chair ahead."), announcements)
    }

    @Test fun translationAndStationaryFramesDoNotProduceCollisionAlert() {
        for (moving in listOf(false, true)) {
            val tracker = MonocularCollisionTracker()
            for (i in 0..12) {
                val image = scene(shiftX = if (moving) (i * 1.2) else 0.0)
                val result = tracker.update(frame(image, i * 100L))
                assertNull(result.alert)
                assertFalse(result.announce)
            }
        }
    }

    @Test fun slowExpansionStaysBelowTheWarningThreshold() {
        val tracker = MonocularCollisionTracker()
        for (i in 0..12) {
            val result = tracker.update(frame(scene(Math.pow(1.005, i.toDouble())), i * 100L))
            assertNull(result.alert)
        }
    }

    @Test fun oldDetectionsAndFrameGapsClearTheTrack() {
        val tracker = MonocularCollisionTracker()
        tracker.update(frame(scene(), 100))
        assertNull(tracker.update(frame(scene(1.05), 200, ageMs = 8_000)).alert)
        assertNull(tracker.update(frame(scene(1.1), 1_000)).alert)
    }

    @Test fun expandingObjectOffTheForwardPathDoesNotAlert() {
        val tracker = MonocularCollisionTracker()
        val sideObject = objectInFrame.copy(box = ObjectBox(0f, .18f, .28f, .82f))
        for (i in 0..12) {
            val frame = frame(scene(Math.pow(1.045, i.toDouble())), i * 100L)
                .copy(objects = listOf(sideObject))
            assertNull(tracker.update(frame).alert)
        }
    }
}
