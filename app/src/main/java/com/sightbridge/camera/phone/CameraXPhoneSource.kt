package com.sightbridge.camera.phone

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.util.Range
import android.util.Size
import androidx.camera.camera2.interop.Camera2Interop
import androidx.camera.camera2.interop.ExperimentalCamera2Interop
import androidx.camera.core.*
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import com.sightbridge.camera.api.CameraSource
import com.sightbridge.camera.api.PermissionResult
import com.sightbridge.camera.api.StreamConfig
import com.sightbridge.core.model.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong
import kotlin.coroutines.resume

/**
 * Full CameraX Phone Camera Fallback implementation per Section 9 of specification.
 */
class CameraXPhoneSource(
    private val context: Context
) : CameraSource {

    private val _state = MutableStateFlow(CameraSourceState.UNINITIALISED)
    override val state: StateFlow<CameraSourceState> = _state.asStateFlow()

    private val _frames = MutableSharedFlow<CameraFrame>(extraBufferCapacity = 1)
    override val frames: SharedFlow<CameraFrame> = _frames.asSharedFlow()

    private val availableFpsRanges: List<Range<Int>> by lazy {
        runCatching {
            val manager = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
            val backCamera = manager.cameraIdList.firstOrNull { id ->
                manager.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING) ==
                    CameraCharacteristics.LENS_FACING_BACK
            } ?: return@runCatching emptyList()
            manager.getCameraCharacteristics(backCamera)
                .get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)?.toList().orEmpty()
        }.getOrDefault(emptyList())
    }

    override val capabilities: CameraCapabilities get() = CameraCapabilities(
        supportedResolutions = listOf(Pair(1280, 720), Pair(1920, 1080)),
        supportedFrameRates = availableFpsRanges.map { it.upper }.filter { it in 1..60 }
            .distinct().ifEmpty { listOf(30) },
        supportsHardwareAcceleration = true,
        isSimulated = false
    )

    private val cameraExecutor = Executors.newSingleThreadExecutor()
    private var cameraProvider: ProcessCameraProvider? = null
    private var activeLifecycleOwner: LifecycleOwner? = null
    private val frameIdCounter = AtomicLong(0)

    fun setLifecycleOwner(lifecycleOwner: LifecycleOwner) {
        this.activeLifecycleOwner = lifecycleOwner
    }

    override suspend fun initialise(): Result<Unit> = suspendCancellableCoroutine { continuation ->
        val providerFuture = ProcessCameraProvider.getInstance(context)
        providerFuture.addListener({
            if (!continuation.isActive) return@addListener
            try {
                cameraProvider = providerFuture.get()
                _state.value = CameraSourceState.READY
                continuation.resume(Result.success(Unit))
            } catch (e: Exception) {
                _state.value = CameraSourceState.FAILED
                continuation.resume(Result.failure(e))
            }
        }, ContextCompat.getMainExecutor(context))
    }

    override suspend fun requestPermissions(): PermissionResult {
        val granted = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.CAMERA
        ) == PackageManager.PERMISSION_GRANTED

        return PermissionResult(
            granted = granted,
            deniedPermissions = if (granted) emptyList() else listOf(Manifest.permission.CAMERA)
        )
    }

    override suspend fun connect(): Result<Unit> {
        val perm = requestPermissions()
        if (!perm.granted) {
            _state.value = CameraSourceState.PERMISSION_REQUIRED
            return Result.failure(SecurityException("CAMERA permission not granted"))
        }
        _state.value = CameraSourceState.CONNECTED
        return Result.success(Unit)
    }

    @ExperimentalCamera2Interop
    fun bindCameraToLifecycle(lifecycleOwner: LifecycleOwner, config: StreamConfig = StreamConfig()): Result<Unit> {
        this.activeLifecycleOwner = lifecycleOwner
        val provider = cameraProvider ?: return Result.failure(IllegalStateException("CameraProvider not initialised"))
        provider.unbindAll()

        val cameraSelector = CameraSelector.DEFAULT_BACK_CAMERA
        val analysisBuilder = ImageAnalysis.Builder()
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .setResolutionSelector(
                ResolutionSelector.Builder()
                    .setResolutionStrategy(
                        ResolutionStrategy(
                            Size(config.width, config.height),
                            ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER
                        )
                    )
                    .build()
            )
        availableFpsRanges.filter { config.targetFps in it.lower..it.upper }
            .minWithOrNull(compareBy<Range<Int>> { it.upper - it.lower }.thenBy { it.upper })
            ?.let { Camera2Interop.Extender(analysisBuilder)
                .setCaptureRequestOption(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, it) }
        val imageAnalysis = analysisBuilder.build()

        imageAnalysis.setAnalyzer(cameraExecutor) { imageProxy ->
            try {
                val acqNanos = System.nanoTime()
                val bitmap = imageProxy.toBitmap()
                val frameId = frameIdCounter.incrementAndGet()
                val cameraFrame = CameraFrame(
                    frameId = frameId,
                    source = CameraSourceType.PHONE_CAMERA,
                    acquisitionTimestampNanos = acqNanos,
                    receivedTimestampNanos = System.nanoTime(),
                    width = imageProxy.width,
                    height = imageProxy.height,
                    rotationDegrees = imageProxy.imageInfo.rotationDegrees,
                    pixelFormat = PixelFormat.RGBA_8888,
                    bitmap = bitmap
                )
                if (_frames.subscriptionCount.value == 0 || !_frames.tryEmit(cameraFrame)) bitmap.recycle()
            } finally {
                imageProxy.close()
            }
        }

        return try {
            provider.bindToLifecycle(lifecycleOwner, cameraSelector, imageAnalysis)
            _state.value = CameraSourceState.STREAMING
            Result.success(Unit)
        } catch (e: Exception) {
            _state.value = CameraSourceState.FAILED
            Result.failure(e)
        }
    }

    override suspend fun startStreaming(config: StreamConfig): Result<Unit> {
        val owner = activeLifecycleOwner
        return if (owner != null) {
            withContext(Dispatchers.Main) { bindCameraToLifecycle(owner, config) }
        } else {
            Result.failure(IllegalStateException("Lifecycle owner not set"))
        }
    }

    override suspend fun stopStreaming(): Result<Unit> {
        withContext(Dispatchers.Main) { cameraProvider?.unbindAll() }
        _state.value = CameraSourceState.CONNECTED
        return Result.success(Unit)
    }

    override suspend fun disconnect(): Result<Unit> {
        stopStreaming()
        _state.value = CameraSourceState.DISCONNECTED
        return Result.success(Unit)
    }

    override suspend fun release() {
        disconnect()
        cameraExecutor.shutdown()
        _state.value = CameraSourceState.RELEASED
    }
}
