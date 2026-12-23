package com.sightbridge.output.voicestream

import android.graphics.Bitmap
import com.sightbridge.core.health.HealthLevel
import com.sightbridge.core.model.CameraFrame
import com.sightbridge.core.model.CameraSourceType
import com.sightbridge.core.model.PixelFormat
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test
import org.mockito.Mockito
import java.util.concurrent.atomic.AtomicInteger

class VoiceStreamAdapterTest {

    @Test
    fun testAdapterLifecycleAndHealth() = runTest {
        val adapter = HttpMjpegVoiceStreamAdapter(jpegEncoder = { _, _ -> byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xD9.toByte()) })
        val config = VoiceStreamConfig(port = 8888)

        adapter.initialise(config)
        assertEquals(VoiceStreamState.STOPPED, adapter.state.value)

        adapter.start()
        assertEquals(VoiceStreamState.STREAMING, adapter.state.value)

        val health = adapter.healthCheck()
        assertEquals("VoiceStreamAdapter", health.component)
        assertEquals(HealthLevel.HEALTHY, health.status)

        adapter.stop()
        assertEquals(VoiceStreamState.STOPPED, adapter.state.value)
    }

    @Test fun fastCameraFramesDoNotRaiseMjpegAboveOneFramePerSecond() = runBlocking {
        val encoded = AtomicInteger()
        val adapter = HttpMjpegVoiceStreamAdapter(jpegEncoder = { _, _ ->
            encoded.incrementAndGet()
            byteArrayOf(0xff.toByte(), 0xd8.toByte(), 0xff.toByte(), 0xd9.toByte())
        })
        fun frame(id: Long): CameraFrame {
            val now = System.nanoTime()
            return CameraFrame(id, CameraSourceType.PHONE_CAMERA, now, now, 16, 16, 0,
                PixelFormat.RGBA_8888, Mockito.mock(Bitmap::class.java))
        }
        suspend fun awaitCount(expected: Int) {
            repeat(100) {
                if (encoded.get() >= expected) return
                delay(20)
            }
            fail("Only ${encoded.get()} frames were encoded; expected $expected")
        }
        try {
            adapter.initialise(VoiceStreamConfig(port = 8893)).getOrThrow()
            adapter.start().getOrThrow()
            adapter.submitFrame(frame(1)).getOrThrow()
            val skipped = (2L..11L).map { frame(it) }
            skipped.forEach { adapter.submitFrame(it).getOrThrow() }
            skipped.forEach { Mockito.verify(it.bitmap).recycle() }
            awaitCount(1)
            assertEquals(1, encoded.get())
            delay(1_050)
            adapter.submitFrame(frame(12)).getOrThrow()
            awaitCount(2)
            assertEquals(2, encoded.get())
        } finally {
            adapter.release()
        }
    }
}
