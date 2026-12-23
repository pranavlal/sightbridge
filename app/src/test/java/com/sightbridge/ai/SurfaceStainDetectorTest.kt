package com.sightbridge.ai

import org.junit.Assert.*
import org.junit.Test

class SurfaceStainDetectorTest {
    private val box = ObjectBox(0f, 0f, 1f, 1f)
    private val objectInFrame = LocatedObject("cup", box)
    private fun image(base: Int = 0xffffffff.toInt(), patch: Int? = null): IntArray = IntArray(100 * 100) { i ->
        val x = i % 100
        val y = i / 100
        if (patch != null && x in 30..59 && y in 30..59) patch else base
    }

    @Test fun requiresTwoMatchingObservationsBeforeAlerting() {
        val detector = SurfaceStainDetector()
        val stained = image(patch = 0xffa03c23.toInt())
        val first = detector.analyze(stained, 100, 100, listOf(objectInFrame), 1_000, "camera")
        assertTrue(first.stained.isEmpty())
        assertTrue(first.needsConfirmation)
        val second = detector.analyze(stained, 100, 100, listOf(objectInFrame), 2_000, "camera")
        assertEquals(listOf(objectInFrame), second.stained)
        assertFalse(second.needsConfirmation)
        assertTrue(detector.analyze(image(), 100, 100, listOf(objectInFrame), 3_000, "camera").stained.isEmpty())
    }

    @Test fun declinesColoredObjectsAndUnconfirmedRegions() {
        val detector = SurfaceStainDetector()
        val redObject = image(base = 0xffa03c23.toInt())
        assertFalse(SurfaceStainDetector.looksStained(redObject, 100, 100, box))
        assertTrue(detector.analyze(image(patch = 0xfff0d028.toInt()), 100, 100,
            listOf(objectInFrame.copy(visualRegion = true)), 1_000, "camera").stained.isEmpty())
    }

    @Test fun geometryChangeAndLongGapRequireNewConfirmation() {
        val detector = SurfaceStainDetector()
        val stained = image(patch = 0xffb42b29.toInt())
        detector.analyze(stained, 100, 100, listOf(objectInFrame), 1_000, "camera")
        assertTrue(detector.analyze(stained, 100, 100, listOf(objectInFrame), 2_000, "rotated").stained.isEmpty())
        assertTrue(detector.analyze(stained, 100, 100, listOf(objectInFrame), 12_000, "rotated").stained.isEmpty())
    }
}
