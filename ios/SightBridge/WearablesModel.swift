import AVFoundation
import Foundation
import MWDATCamera
import MWDATCore
import MWDATMockDevice
import Observation
import UIKit

@Observable
@MainActor
final class WearablesModel {
    var registration = "Checking registration"
    var devices = "No glasses available"
    var sessionStatus = "Disconnected"
    var streamStatus = "Stopped"
    var frameCount = 0
    var framesPerSecond = 0
    var lastFrame = "Never"
    var logEntries: [String] = []
    var errorMessage: String?
    var mockEnabled = false
    var sonificationEnabled = false
    var stereoEnabled = false
    var stereoAvailable = PhoneCameraSource.stereoAvailable
    var previewLeft: UIImage?
    var previewRight: UIImage?
    var aiRunning = false
    var aiDescription = "AI stopped"
    var aiError: String?
    var aiProcessedFrames = 0
    var aiLastInference = "Never"
    var aiTrigger = "Waiting for first frame"
    var aiCollisionAlert: String?

    @ObservationIgnored private let wearables = Wearables.shared
    @ObservationIgnored private var session: DeviceSession?
    @ObservationIgnored private var camera: Camera?
    @ObservationIgnored private var phoneCamera: PhoneCameraSource?
    @ObservationIgnored private var phoneStarting = false
    @ObservationIgnored private var phoneGeneration = 0
    @ObservationIgnored private var cameraEnabled = true
    @ObservationIgnored private var appActive = true
    @ObservationIgnored private let sessionTokens = ListenerTokenBag()
    @ObservationIgnored private let streamTokens = ListenerTokenBag()
    @ObservationIgnored private var mockGlasses: MockGlasses?
    @ObservationIgnored private let sonifier = Sonifier()
    @ObservationIgnored private let aiWorker = OnDeviceAIWorker()
    @ObservationIgnored private let collisionWorker = AICollisionWorker()
    @ObservationIgnored private let aiSpeech = AISpeech()
    @ObservationIgnored private var aiObjects: [AILocatedObject] = []
    @ObservationIgnored private var aiAnalysisTime = 0.0
    @ObservationIgnored private var frameWindowStart = Date()
    @ObservationIgnored private var frameWindowCount = 0
    @ObservationIgnored private var lastSoundDate = Date.distantPast
    @ObservationIgnored private var lastPreviewDate = Date.distantPast
    @ObservationIgnored private var registrationTask: Task<Void, Never>?
    @ObservationIgnored private var devicesTask: Task<Void, Never>?

    init() {
        registration = String(describing: wearables.registrationState)
        registrationTask = Task { [weak self] in
            guard let self else { return }
            for await state in wearables.registrationStateStream() {
                registration = String(describing: state)
                log("Registration: \(registration)")
            }
        }
        devicesTask = Task { [weak self] in
            guard let self else { return }
            for await identifiers in wearables.devicesStream() {
                devices = identifiers.isEmpty ? "No glasses available" : "\(identifiers.count) glasses available"
                log("Devices: \(devices)")
            }
        }
        aiWorker.onUpdate = { [weak self] update in self?.receiveAIUpdate(update) }
        collisionWorker.onAlert = { [weak self] alert, announce in
            guard let self, self.aiRunning else { return }
            self.aiCollisionAlert = alert
            if announce, let alert { self.aiSpeech.sayUrgent(alert) }
        }
        startPhoneCameraIfNeeded()
    }

    isolated deinit {
        registrationTask?.cancel()
        devicesTask?.cancel()
    }

    var isConnected: Bool { session?.state == .started }
    var isStreaming: Bool { camera != nil || phoneCamera != nil || phoneStarting }

    func register() {
        Task {
            do {
                try await wearables.startRegistration()
                log("Registration started in Meta AI")
            } catch { fail("Registration failed", error) }
        }
    }

    func unregister() {
        endSession()
        Task {
            do {
                try await wearables.startUnregistration()
                log("Unregistered from Meta AI")
            } catch { fail("Unregistration failed", error) }
        }
    }

    func handleURL(_ url: URL) {
        guard URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.contains(where: { $0.name == "metaWearablesAction" }) == true else { return }
        Task {
            do {
                _ = try await wearables.handleUrl(url)
                log("Meta AI callback handled")
            } catch { fail("Meta AI callback failed", error) }
        }
    }

    func startSession() {
        guard session == nil else { return }
        do {
            let selector = AutoDeviceSelector(wearables: wearables)
            let newSession = try wearables.createSession(deviceSelector: selector)
            session = newSession
            newSession.statePublisher.listen { [weak self, weak newSession] state in
                Task { @MainActor [weak self, weak newSession] in
                    guard let newSession else { return }
                    self?.sessionChanged(state, from: newSession)
                }
            }.store(in: sessionTokens)
            newSession.errorPublisher.listen { [weak self] error in
                Task { @MainActor [weak self] in self?.fail("Session error", error) }
            }.store(in: sessionTokens)
            sessionStatus = "Connecting"
            try newSession.start()
            log("Session start requested")
        } catch {
            fail("Could not start session", error)
            sessionTokens.clear()
            session = nil
            sessionStatus = "Disconnected"
        }
    }

    private func sessionChanged(_ state: DeviceSessionState, from changedSession: DeviceSession) {
        guard session === changedSession else { return }
        sessionStatus = String(describing: state)
        log("Session: \(sessionStatus)")
        if state == .started {
            resetAIForCameraChange()
            stopPhoneCamera()
            streamStatus = "Glasses connected. Start camera stream."
        } else if state == .stopped {
            resetAIForCameraChange()
            stopGlassesStream()
            sessionTokens.clear()
            session = nil
            startPhoneCameraIfNeeded()
        }
    }

    func endSession() {
        stopGlassesStream()
        guard let session else {
            startPhoneCameraIfNeeded()
            return
        }
        session.stop()
        sessionStatus = "Disconnecting"
        log("Session stop requested")
    }

    func startStream() {
        cameraEnabled = true
        guard isConnected else {
            startPhoneCameraIfNeeded()
            return
        }
        guard let session, session.state == .started, camera == nil else { return }
        Task {
            do {
                let permission = try await wearables.checkPermissionStatus(.camera)
                if permission != .granted {
                    log("Requesting camera permission in Meta AI")
                    guard try await wearables.requestPermission(.camera) == .granted else {
                        errorMessage = "Allow glasses camera access in Meta AI, then retry."
                        return
                    }
                }
                guard cameraEnabled, appActive, self.session === session, session.state == .started else { return }
                let config = StreamConfiguration(videoCodec: .raw, resolution: .low, frameRate: 15)
                guard let newCamera = try session.addCamera(config: config) else {
                    errorMessage = "The camera is unavailable. Check glasses connection and permission."
                    return
                }
                camera = newCamera
                let stream = newCamera.stream
                stream.statePublisher.listen { [weak self] state in
                    Task { @MainActor [weak self] in self?.streamChanged(state) }
                }.store(in: streamTokens)
                stream.errorPublisher.listen { [weak self] error in
                    Task { @MainActor [weak self] in self?.fail("Camera stream error", error) }
                }.store(in: streamTokens)
                stream.videoFramePublisher.listen { [weak self] frame in
                    let image = frame.makeUIImage()
                    Task { @MainActor [weak self] in self?.receiveFrame(image) }
                }.store(in: streamTokens)
                streamStatus = "Starting"
                stream.start()
                log("Camera stream start requested")
            } catch { fail("Could not start camera", error) }
        }
    }

    private func streamChanged(_ state: StreamState) {
        streamStatus = String(describing: state)
        log("Camera stream: \(streamStatus)")
        if state == .stopped { clearGlassesStream() }
    }

    func stopStream() {
        stopAI()
        cameraEnabled = false
        stopGlassesStream()
        stopPhoneCamera()
        streamStatus = "Stopped"
        sonifier.stop()
    }

    private func stopGlassesStream() {
        camera?.stop()
        clearGlassesStream()
    }

    private func clearGlassesStream() {
        streamTokens.clear()
        camera = nil
        streamStatus = "Stopped"
        sonifier.stop()
    }

    private func startPhoneCameraIfNeeded() {
        guard cameraEnabled, appActive, !isConnected, phoneCamera == nil, !phoneStarting else { return }
        phoneStarting = true
        let generation = phoneGeneration
        streamStatus = "Checking phone camera permission"
        Task {
            let permission: Bool
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                permission = true
            case .notDetermined:
                permission = await AVCaptureDevice.requestAccess(for: .video)
            default:
                permission = false
            }
            guard generation == phoneGeneration else { return }
            phoneStarting = false
            guard cameraEnabled, appActive, !isConnected else { return }
            guard permission else {
                streamStatus = "Phone camera permission denied"
                errorMessage = "Allow camera access for SightBridge in iPhone Settings."
                return
            }
            let source = PhoneCameraSource()
            phoneCamera = source
            source.onFrame = { [weak self, weak source] left, right in
                guard let self, let source, self.phoneCamera === source else { return }
                self.receiveFrame(left, right: right)
            }
            source.onStatus = { [weak self, weak source] status in
                guard let self, let source, self.phoneCamera === source else { return }
                self.streamStatus = status
                self.log(status)
                if status == "No rear camera available" || status == "Could not start phone camera" {
                    self.phoneCamera = nil
                    self.errorMessage = status
                }
            }
            source.start(stereo: stereoEnabled)
        }
    }

    private func stopPhoneCamera() {
        phoneGeneration += 1
        phoneStarting = false
        phoneCamera?.stop()
        phoneCamera = nil
        previewLeft = nil
        previewRight = nil
        sonifier.stop()
    }

    private func receiveFrame(_ image: UIImage?) {
        guard camera != nil, let image else { return }
        receiveFrame(image, right: nil)
    }

    private func receiveFrame(_ image: UIImage, right: UIImage?) {
        frameCount += 1
        frameWindowCount += 1
        let now = Date()
        if now.timeIntervalSince(frameWindowStart) >= 1 {
            framesPerSecond = Int(Double(frameWindowCount) / now.timeIntervalSince(frameWindowStart))
            frameWindowCount = 0
            frameWindowStart = now
            lastFrame = now.formatted(date: .omitted, time: .standard)
            log("Frames: \(frameCount), rate: \(framesPerSecond) per second")
        }
        if now.timeIntervalSince(lastPreviewDate) >= 0.2 {
            lastPreviewDate = now
            previewLeft = image
            previewRight = right
        }
        if aiRunning {
            aiWorker.offer(image, source: isConnected ? "glasses" : "phone")
            collisionWorker.offer(image, objects: aiObjects, analysisID: aiProcessedFrames,
                                  analysisAge: ProcessInfo.processInfo.systemUptime - aiAnalysisTime,
                                  source: isConnected ? "glasses" : "phone",
                                  simulated: mockEnabled && isConnected)
        }
        if sonificationEnabled, now.timeIntervalSince(lastSoundDate) >= 1 {
            lastSoundDate = now
            sonifier.play(image: image, right: right)
        }
    }

    func startAI() {
        guard !aiRunning else { return }
        aiRunning = true
        aiDescription = "AI started. Waiting for camera frames"
        aiError = nil
        aiProcessedFrames = 0
        aiLastInference = "Never"
        aiTrigger = "Waiting for first frame"
        aiCollisionAlert = nil
        aiObjects = []
        aiAnalysisTime = 0
        aiSpeech.reset()
        aiWorker.start()
        collisionWorker.start()
        if !isStreaming { startStream() }
        log("On-device AI started")
    }

    func stopAI() {
        guard aiRunning else { return }
        aiRunning = false
        aiWorker.stop()
        collisionWorker.stop()
        aiSpeech.reset()
        aiDescription = "AI stopped"
        aiTrigger = "Stopped"
        aiCollisionAlert = nil
        aiObjects = []
        log("On-device AI stopped")
    }

    private func receiveAIUpdate(_ update: AIAnalysisUpdate) {
        guard aiRunning else { return }
        if let error = update.error, update.description == "AI stopped" {
            aiError = error
            stopAI()
            return
        }
        aiProcessedFrames += 1
        aiObjects = update.objects
        aiAnalysisTime = ProcessInfo.processInfo.systemUptime
        aiDescription = update.description
        aiError = update.error
        aiTrigger = update.trigger
        aiLastInference = String(format: "%.0f ms", update.analysisSeconds * 1_000)
        aiSpeech.say(update.description, priority: update.description.hasPrefix("Possible stain"))
    }

    func setStereo(_ enabled: Bool) {
        stereoEnabled = enabled
        log("Phone stereo vision \(enabled ? "on" : "off")")
        guard !isConnected else { return }
        resetAIForCameraChange()
        stopPhoneCamera()
        startPhoneCameraIfNeeded()
    }

    private func resetAIForCameraChange() {
        if aiRunning {
            aiWorker.start()
            collisionWorker.start()
            aiObjects = []
            aiAnalysisTime = 0
            aiCollisionAlert = nil
            aiDescription = "Checking new camera view"
            aiTrigger = "Waiting for first frame"
        }
    }

    func setSceneActive(_ active: Bool) {
        appActive = active
        if active {
            startPhoneCameraIfNeeded()
        } else {
            stopAI()
            stopPhoneCamera()
            endSession()
        }
    }

    func setSonification(_ enabled: Bool) {
        sonificationEnabled = enabled
        if !enabled { sonifier.stop() }
        log("Sonification \(enabled ? "on" : "off")")
    }

    func enableMock() {
        guard !mockEnabled else { return }
        MockDeviceKit.shared.enable()
        mockEnabled = true
        log("Mock Device Kit enabled")
    }

    func pairMock() {
        enableMock()
        do {
            let glasses = try MockDeviceKit.shared.pairGlasses(model: .rayBanMeta)
            glasses.services.camera.setCameraFeed(cameraFacing: .back)
            glasses.powerOn()
            glasses.unfold()
            glasses.don()
            mockGlasses = glasses
            log("Mock glasses paired, powered on, and using phone camera feed")
        } catch { fail("Could not pair mock glasses", error) }
    }

    func disableMock() {
        endSession()
        MockDeviceKit.shared.disable()
        mockGlasses = nil
        mockEnabled = false
        log("Mock Device Kit disabled")
    }

    private func fail(_ context: String, _ error: Error) {
        let message = "\(context): \(error.localizedDescription)"
        errorMessage = message
        log(message)
    }

    private func log(_ message: String) {
        NSLog("[SightBridge] \(message)")
        logEntries.insert("\(Date().formatted(date: .omitted, time: .standard))  \(message)", at: 0)
        if logEntries.count > 100 { logEntries.removeLast() }
    }
}
