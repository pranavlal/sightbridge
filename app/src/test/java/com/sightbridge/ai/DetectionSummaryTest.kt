package com.sightbridge.ai

import org.junit.Assert.*
import org.junit.Test

class DetectionSummaryTest {
    private fun box(x: Float, y: Float = .5f) = ObjectBox(x - .05f, y - .05f, x + .05f, y + .05f)

    @Test fun reportsNamedAndUnknownPositionsWithoutDistanceClaims() {
        assertEquals("chair on the left; Unrecognized object in the lower right",
            DetectionSummary.describe(listOf(LocatedObject("chair", box(.1f)), LocatedObject(null, box(.9f, .9f)))))
    }

    @Test fun deduplicatesBeforeLimitingSpeechAndFiltersInvalidBoxes() {
        assertEquals("person in the center; chair on the right", DetectionSummary.describe(listOf(
            LocatedObject("person", box(.5f)), LocatedObject("person", box(.5f)),
            LocatedObject("person", box(.5f)), LocatedObject("chair", box(.9f)),
            LocatedObject(null, ObjectBox(Float.NaN, 0f, 1f, 1f)))))
    }

    @Test fun emptyResultsDoNotClaimAnEmptyOrSafeScene() {
        assertEquals("No reliable detections in this frame", DetectionSummary.describe(emptyList()))
    }

    @Test fun stainAlertIsQualifiedAndPrecedesSceneDescription() {
        val cup = LocatedObject("cup", box(.5f))
        assertEquals("Possible stain on cup. Check whether it needs cleaning; cup in the center",
            DetectionSummary.describe(listOf(cup), listOf(cup)))
    }

    @Test fun qualifiesEstimatedDistanceAndOmitsUnavailableValues() {
        assertEquals("chair in the center, estimated about 1.4 metres away; Unrecognized object on the right",
            DetectionSummary.describe(listOf(
                LocatedObject("chair", box(.5f), estimatedDistanceMeters = 1.37f),
                LocatedObject(null, box(.9f), estimatedDistanceMeters = Float.NaN))))
    }
}
