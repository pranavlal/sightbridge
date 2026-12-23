package com.sightbridge.ai

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import android.graphics.Bitmap
import android.graphics.Color
import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.nio.FloatBuffer

/** Measures the bundled model on the actual handset before enabling depth cues. */
@RunWith(AndroidJUnit4::class)
class DepthRuntimeSmokeTest {
    @Test fun metricEstimatorHandlesAnUprightImageAndConfirmedBox() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val image = Bitmap.createBitmap(336, 252, Bitmap.Config.ARGB_8888)
        image.eraseColor(Color.rgb(140, 130, 120))
        try {
            MetricDepthEstimator(context).use { estimator ->
                val result = estimator.estimate(image, listOf(LocatedObject(
                    "chair", ObjectBox(0.25f, 0.2f, 0.75f, 0.9f))))
                assertTrue(result.size == 1 && result[0].label == "chair")
                assertTrue(result[0].estimatedDistanceMeters?.let { it.isFinite() && it in 0.3f..10f } == true)
            }
        } finally { image.recycle() }
    }

    @Test fun depthModelRunsOnDevice() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val environment = OrtEnvironment.getEnvironment()
        OrtSession.SessionOptions().use { options ->
            options.setIntraOpNumThreads(2)
            options.setInterOpNumThreads(1)
            environment.createSession(context.assets.open("depth_anything_v2_metric_indoor_252.onnx").use { it.readBytes() }, options).use { session ->
                OnnxTensor.createTensor(environment, FloatBuffer.wrap(FloatArray(3 * 252 * 252)),
                    longArrayOf(1, 3, 252, 252)).use { input ->
                    val times = LongArray(4)
                    for (i in times.indices) {
                        val start = System.nanoTime()
                        session.run(mapOf(session.inputNames.first() to input)).use { result ->
                            val output = result[0] as OnnxTensor
                            assertTrue(output.floatBuffer.get(0).let { it.isFinite() && it in 0f..20f })
                        }
                        times[i] = (System.nanoTime() - start) / 1_000_000
                    }
                    android.util.Log.i("SightBridgeDepthBenchmark", "warmup=${times[0]} ms measured=${times.drop(1)} ms")
                    assertTrue("Depth inference too slow: ${times.drop(1)} ms", times.drop(1).max() < 5_000)
                }
            }
        }
    }
}
