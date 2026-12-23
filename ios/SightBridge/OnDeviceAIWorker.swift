import Foundation
import MediaPipeTasksVision
import UIKit

struct AIAnalysisUpdate {
    let description: String
    let objects: [AILocatedObject]
    let trigger: String
    let analysisSeconds: TimeInterval
    let error: String?
}

/// A single queued inference worker; incoming frames are discarded while it is busy.
final class OnDeviceAIWorker {
    private let queue = DispatchQueue(label: "com.sightbridge.ai-inference", qos: .userInitiated)
    private let lock = NSLock()
    private var generation = 0
    private var running = false
    private var inFlight: Int?
    private var lastOffer = 0.0
    private var detector: ObjectDetector?
    private let sceneGate = AISceneGate()
    private let fusion = AIRecognitionFusion()
    private let stains = AIStainDetector()
    private var confirmationNeeded = false
    private var confirmationChecksRemaining = 0

    var onUpdate: (@MainActor (AIAnalysisUpdate) -> Void)?

    func start() {
        lock.lock()
        generation += 1
        running = true
        inFlight = nil
        lastOffer = 0
        let token = generation
        lock.unlock()
        queue.async { [self] in
            guard isCurrent(token) else { return }
            sceneGate.reset()
            fusion.reset()
            stains.reset()
            confirmationNeeded = false
            confirmationChecksRemaining = 0
        }
    }

    func stop() {
        lock.lock()
        generation += 1
        running = false
        inFlight = nil
        lock.unlock()
    }

    func offer(_ image: UIImage, source: String) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        guard running, inFlight == nil, now - lastOffer >= 0.25 else {
            lock.unlock()
            return
        }
        lastOffer = now
        let token = generation
        inFlight = token
        lock.unlock()
        queue.async { [self] in
            defer { finish(token) }
            guard isCurrent(token) else { return }
            do {
                if let update = try process(image, source: source, time: now), isCurrent(token) {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.isCurrent(token) else { return }
                        self.onUpdate?(update)
                    }
                }
            } catch {
                let update = AIAnalysisUpdate(description: "AI stopped", objects: [], trigger: "Error",
                                              analysisSeconds: 0, error: "On-device AI failed: \(error.localizedDescription)")
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isCurrent(token) else { return }
                    self.onUpdate?(update)
                    self.stop()
                }
            }
        }
    }

    private func process(_ image: UIImage, source: String, time: TimeInterval) throws -> AIAnalysisUpdate? {
        let start = ProcessInfo.processInfo.systemUptime
        let upright = AIImageSamples.upright(image)
        guard let cgImage = upright.cgImage,
              let thumbnail = AIImageSamples.gray(upright, width: 64, height: 48) else { return nil }
        let geometry = "\(source):\(cgImage.width)x\(cgImage.height)"
        let decision = sceneGate.evaluate(thumbnail, geometry: geometry, time: time,
                                          confirmationNeeded: confirmationNeeded && confirmationChecksRemaining > 0)
        if decision == .rateLimited || decision == .unchanged { return nil }
        if detector == nil {
            guard let path = Bundle.main.path(forResource: "efficientdet_lite2", ofType: "tflite") else {
                throw AIError.modelMissing
            }
            var options = ObjectDetectorOptions()
            options.baseOptions.modelAssetPath = path
            options.runningMode = .image
            options.scoreThreshold = 0.5
            options.maxResults = 15
            detector = try ObjectDetector(options: options)
        }
        guard let detector else { throw AIError.modelMissing }
        let result = try detector.detect(image: MPImage(uiImage: upright))
        let width = CGFloat(cgImage.width), height = CGFloat(cgImage.height)
        let observations = result.detections.compactMap { detection -> AIObservation? in
            guard let category = detection.categories.max(by: { $0.score < $1.score }),
                  let label = category.categoryName else { return nil }
            let rectangle = detection.boundingBox
            let box = AIBox(left: max(0, rectangle.minX / width),
                            top: max(0, rectangle.minY / height),
                            right: min(1, rectangle.maxX / width),
                            bottom: min(1, rectangle.maxY / height))
            return box.isValid ? AIObservation(label: label, score: category.score, box: box) : nil
        }
        var visualBoxes: [AIBox] = []
        var localizationError: String?
        do { visualBoxes = try AIForegroundRegions.detect(upright) }
        catch { localizationError = "Position-only detection unavailable. Named recognition is still running." }
        let fused = fusion.update(observations: observations, visualBoxes: visualBoxes,
                                  time: time, geometry: geometry)
        let stainResult = stains.analyze(upright, objects: fused.objects, time: time, geometry: geometry)
        confirmationNeeded = fused.needsConfirmation || stainResult.pending
        confirmationChecksRemaining = decision == .confirmation ? max(0, confirmationChecksRemaining - 1) : 2
        sceneGate.markAnalyzed(thumbnail, geometry: geometry, time: time)
        let checking = fused.objects.isEmpty && fused.needsConfirmation && confirmationChecksRemaining > 0
        let description = checking ? "Checking objects" :
            AIDescription.describe(fused.objects, stained: stainResult.stained)
        let trigger: String
        switch decision {
        case .initial: trigger = "First frame"
        case .changed: trigger = "Scene changed"
        case .refresh: trigger = "Periodic refresh"
        case .confirmation: trigger = "Confirming objects"
        default: trigger = ""
        }
        return AIAnalysisUpdate(description: description, objects: fused.objects, trigger: trigger,
                                analysisSeconds: ProcessInfo.processInfo.systemUptime - start,
                                error: localizationError)
    }

    private func isCurrent(_ token: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running && token == generation
    }

    private func finish(_ token: Int) {
        lock.lock()
        if inFlight == token { inFlight = nil }
        lock.unlock()
    }

    private enum AIError: LocalizedError {
        case modelMissing
        var errorDescription: String? { "Bundled EfficientDet-Lite2 model is missing." }
    }
}
