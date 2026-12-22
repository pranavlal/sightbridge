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

    @ObservationIgnored private let wearables = Wearables.shared
    @ObservationIgnored private var session: DeviceSession?
    @ObservationIgnored private var camera: Camera?
    @ObservationIgnored private let sessionTokens = ListenerTokenBag()
    @ObservationIgnored private let streamTokens = ListenerTokenBag()
    @ObservationIgnored private var mockGlasses: MockGlasses?
    @ObservationIgnored private let sonifier = Sonifier()
    @ObservationIgnored private var frameWindowStart = Date()
    @ObservationIgnored private var frameWindowCount = 0
    @ObservationIgnored private var lastSoundDate = Date.distantPast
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
    }

    isolated deinit {
        registrationTask?.cancel()
        devicesTask?.cancel()
    }

    var isConnected: Bool { session?.state == .started }
    var isStreaming: Bool { camera != nil }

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
            newSession.statePublisher.listen { [weak self] state in
                Task { @MainActor [weak self] in self?.sessionChanged(state) }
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

    private func sessionChanged(_ state: DeviceSessionState) {
        sessionStatus = String(describing: state)
        log("Session: \(sessionStatus)")
        if state == .stopped {
            stopStream()
            sessionTokens.clear()
            session = nil
        }
    }

    func endSession() {
        stopStream()
        session?.stop()
        sessionStatus = "Disconnecting"
        log("Session stop requested")
    }

    func startStream() {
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
                guard self.session === session, session.state == .started else { return }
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
        if state == .stopped { clearStream() }
    }

    func stopStream() {
        camera?.stop()
        clearStream()
    }

    private func clearStream() {
        streamTokens.clear()
        camera = nil
        streamStatus = "Stopped"
        sonifier.stop()
    }

    private func receiveFrame(_ image: UIImage?) {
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
        if sonificationEnabled, let image, now.timeIntervalSince(lastSoundDate) >= 1 {
            lastSoundDate = now
            sonifier.play(image: image)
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
