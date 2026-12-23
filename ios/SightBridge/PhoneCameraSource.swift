import AVFoundation
import CoreImage
import UIKit

/// Captures a physical rear camera, or a supported pair of rear cameras.
final class PhoneCameraSource: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let queue = DispatchQueue(label: "com.sightbridge.phone-camera")
    private let context = CIContext()
    private var session: AVCaptureSession?
    private var outputs: [AVCaptureVideoDataOutput] = []
    private var pending: [Int: (image: UIImage, time: CMTime)] = [:]
    private var running = false

    var onFrame: (@MainActor (UIImage, UIImage?) -> Void)?
    var onStatus: (@MainActor (String) -> Void)?

    static var rearCameras: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera],
            mediaType: .video,
            position: .back
        ).devices.sorted { $0.activeFormat.videoFieldOfView > $1.activeFormat.videoFieldOfView }
    }

    static var stereoAvailable: Bool {
        guard AVCaptureMultiCamSession.isMultiCamSupported else { return false }
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera],
            mediaType: .video,
            position: .back
        )
        return discovery.supportedMultiCamDeviceSets.contains { set in
            set.filter { $0.position == .back && rearCameras.contains($0) }.count >= 2
        }
    }

    func start(stereo: Bool) {
        queue.async { [self] in
            guard !running else { return }
            let cameras = Self.rearCameras
            guard let widest = cameras.first else {
                report("No rear camera available")
                return
            }
            let pair = stereo && Self.stereoAvailable ? compatiblePair(in: cameras) : nil
            var usingStereo = pair.map(configureStereo) ?? false
            if !usingStereo && !configureSingle(widest) {
                report("Could not start phone camera")
                return
            }
            running = true
            session?.startRunning()
            if usingStereo && session?.isRunning != true {
                clearCapture()
                usingStereo = false
                if configureSingle(widest) {
                    running = true
                    session?.startRunning()
                }
            }
            guard session?.isRunning == true else {
                clearCapture()
                report("Could not start phone camera")
                return
            }
            if usingStereo, let pair {
                report("Phone stereo: \(pair[0].localizedName) and \(pair[1].localizedName)")
            } else {
                report("Phone camera: \(widest.localizedName)" + (stereo ? " (stereo unavailable)" : ""))
            }
        }
    }

    func stop() {
        queue.async { [self] in
            session?.stopRunning()
            clearCapture()
        }
    }

    private func clearCapture() {
        running = false
        outputs.forEach { $0.setSampleBufferDelegate(nil, queue: nil) }
        outputs.removeAll()
        pending.removeAll()
        session = nil
    }

    private func compatiblePair(in cameras: [AVCaptureDevice]) -> [AVCaptureDevice]? {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera],
            mediaType: .video,
            position: .back
        )
        return discovery.supportedMultiCamDeviceSets
            .compactMap { set -> [AVCaptureDevice]? in
                let pair = cameras.filter { set.contains($0) }
                return pair.count >= 2 ? Array(pair.prefix(2)) : nil
            }
            .max { left, right in
                left.reduce(0) { $0 + $1.activeFormat.videoFieldOfView } <
                    right.reduce(0) { $0 + $1.activeFormat.videoFieldOfView }
            }
    }

    private func configureSingle(_ device: AVCaptureDevice) -> Bool {
        let capture = AVCaptureSession()
        capture.beginConfiguration()
        capture.sessionPreset = .vga640x480
        guard let input = try? AVCaptureDeviceInput(device: device), capture.canAddInput(input) else {
            capture.commitConfiguration()
            return false
        }
        capture.addInput(input)
        let output = makeOutput()
        guard capture.canAddOutput(output) else {
            capture.commitConfiguration()
            return false
        }
        capture.addOutput(output)
        if let connection = output.connection(with: .video), connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }
        capture.commitConfiguration()
        outputs = [output]
        session = capture
        return true
    }

    private func configureStereo(_ devices: [AVCaptureDevice]) -> Bool {
        let capture = AVCaptureMultiCamSession()
        capture.beginConfiguration()
        var configuredOutputs: [AVCaptureVideoDataOutput] = []
        for device in devices {
            guard let format = device.formats
                .filter({ format in
                    format.isMultiCamSupported && format.videoSupportedFrameRateRanges.contains {
                        $0.minFrameRate <= 15 && $0.maxFrameRate >= 15
                    }
                })
                .sorted(by: { pixelCount($0) < pixelCount($1) })
                .first(where: { pixelCount($0) >= 640 * 480 }) else {
                capture.commitConfiguration()
                return false
            }
            do {
                try device.lockForConfiguration()
                device.activeFormat = format
                device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 15)
                device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 15)
                device.unlockForConfiguration()
                let input = try AVCaptureDeviceInput(device: device)
                guard capture.canAddInput(input) else { throw CameraError.unsupportedPair }
                capture.addInputWithNoConnections(input)
                let output = makeOutput()
                guard capture.canAddOutput(output) else { throw CameraError.unsupportedPair }
                capture.addOutputWithNoConnections(output)
                let ports = input.ports.filter { $0.mediaType == .video }
                let connection = AVCaptureConnection(inputPorts: ports, output: output)
                guard capture.canAddConnection(connection) else { throw CameraError.unsupportedPair }
                capture.addConnection(connection)
                if connection.isVideoOrientationSupported { connection.videoOrientation = .portrait }
                configuredOutputs.append(output)
            } catch {
                capture.commitConfiguration()
                return false
            }
        }
        capture.commitConfiguration()
        guard capture.hardwareCost <= 1, capture.systemPressureCost <= 1 else { return false }
        outputs = configuredOutputs
        session = capture
        return true
    }

    private func makeOutput() -> AVCaptureVideoDataOutput {
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: queue)
        return output
    }

    private func pixelCount(_ format: AVCaptureDevice.Format) -> Int {
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        return Int(dimensions.width) * Int(dimensions.height)
    }

    private func report(_ status: String) {
        DispatchQueue.main.async { [weak self] in self?.onStatus?(status) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard running,
              let index = outputs.firstIndex(where: { $0 === output }),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let cgImage = context.createCGImage(CIImage(cvPixelBuffer: pixelBuffer),
                                                  from: CGRect(x: 0, y: 0,
                                                               width: CVPixelBufferGetWidth(pixelBuffer),
                                                               height: CVPixelBufferGetHeight(pixelBuffer))) else { return }
        let image = UIImage(cgImage: cgImage)
        if outputs.count == 1 {
            DispatchQueue.main.async { [weak self] in self?.onFrame?(image, nil) }
            return
        }
        pending[index] = (image, CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        guard let first = pending[0], let second = pending[1] else { return }
        let difference = abs(CMTimeGetSeconds(CMTimeSubtract(first.time, second.time)))
        if difference <= 0.1 {
            pending.removeAll()
            DispatchQueue.main.async { [weak self] in self?.onFrame?(first.image, second.image) }
        } else {
            pending.removeValue(forKey: first.time < second.time ? 0 : 1)
        }
    }

    private enum CameraError: Error { case unsupportedPair }
}
