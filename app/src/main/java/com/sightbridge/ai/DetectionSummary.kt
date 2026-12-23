package com.sightbridge.ai

import kotlin.math.roundToInt

object DetectionSummary {
    fun describe(objects: List<LocatedObject>, stained: List<LocatedObject> = emptyList()): String {
        val descriptions = objects.filter { it.box.valid }.map {
            val horizontal = when {
                it.box.centerX < 1f / 3 -> "left"
                it.box.centerX > 2f / 3 -> "right"
                else -> "center"
            }
            val position = when {
                it.box.centerY < 1f / 3 -> "in the upper $horizontal"
                it.box.centerY > 2f / 3 -> "in the lower $horizontal"
                horizontal == "center" -> "in the center"
                else -> "on the $horizontal"
            }
            val label = it.label ?: if (it.visualRegion) "Unidentified region" else "Unrecognized object"
            val distance = it.estimatedDistanceMeters?.takeIf { metres -> metres.isFinite() && metres in 0.3f..10f }
                ?.let { metres -> ", estimated about ${formatDistance(metres)} metres away" } ?: ""
            "$label $position$distance"
        }.distinct().take(3)
        val scene = if (descriptions.isEmpty()) "No reliable detections in this frame" else descriptions.joinToString("; ")
        if (stained.isEmpty()) return scene
        val objectName = stained.first().label ?: "an object"
        return "Possible stain on $objectName. Check whether it needs cleaning; $scene"
    }

    private fun formatDistance(metres: Float): String = when {
        metres < 2f -> String.format(java.util.Locale.US, "%.1f", metres)
        else -> metres.roundToInt().toString()
    }
}
