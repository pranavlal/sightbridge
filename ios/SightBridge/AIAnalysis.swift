import CoreGraphics
import CoreVideo
import Foundation
import UIKit
import Vision

/// All boxes use upright image coordinates with the origin at the upper left.
struct AIBox: Equatable {
    let left: CGFloat
    let top: CGFloat
    let right: CGFloat
    let bottom: CGFloat

    var width: CGFloat { right - left }
    var height: CGFloat { bottom - top }
    var area: CGFloat { width * height }
    var centerX: CGFloat { (left + right) / 2 }
    var centerY: CGFloat { (top + bottom) / 2 }
    var isValid: Bool {
        [left, top, right, bottom].allSatisfy { $0.isFinite && (0...1).contains($0) } &&
            right > left && bottom > top
    }

    func intersection(_ other: AIBox) -> CGFloat {
        max(0, min(right, other.right) - max(left, other.left)) *
            max(0, min(bottom, other.bottom) - max(top, other.top))
    }

    func overlap(_ other: AIBox) -> CGFloat {
        let shared = intersection(other)
        return shared / max(0.000001, area + other.area - shared)
    }

    func sameRegion(as other: AIBox) -> Bool {
        let smaller = max(0.000001, min(area, other.area))
        return overlap(other) >= 0.45 ||
            (intersection(other) / smaller >= 0.8 && max(area, other.area) / smaller <= 2.5)
    }
}

struct AIObservation {
    let label: String
    let score: Float
    let box: AIBox
}

struct AILocatedObject {
    let label: String?
    let box: AIBox
    let isVisualRegion: Bool
    var estimatedDistanceMeters: Float? = nil
}

struct AIFusionResult {
    let objects: [AILocatedObject]
    let needsConfirmation: Bool
}

/// Matches Android's conservative score and consecutive-observation rules.
final class AIRecognitionFusion {
    private struct NameTrack { let observation: AIObservation; let count: Int }
    private struct RegionTrack { let box: AIBox; let visual: Bool; let count: Int }
    private var names: [NameTrack] = []
    private var regions: [RegionTrack] = []
    private var geometry = ""
    private var lastTime = 0.0

    func reset() {
        names.removeAll()
        regions.removeAll()
        geometry = ""
        lastTime = 0
    }

    func update(observations: [AIObservation], visualBoxes: [AIBox],
                time: TimeInterval, geometry newGeometry: String) -> AIFusionResult {
        if geometry != newGeometry || (lastTime > 0 && (time < lastTime || time - lastTime > 8)) { reset() }
        geometry = newGeometry
        lastTime = time

        let candidates = observations.filter {
            $0.box.isValid && !$0.label.isEmpty && $0.label != "???" &&
                $0.score.isFinite && $0.score >= ($0.label == "toilet" ? 0.9 : 0.75) && $0.score <= 1
        }.sorted { $0.score > $1.score }
        var oldNames = names
        var newNames: [NameTrack] = []
        for candidate in candidates {
            if newNames.contains(where: { $0.observation.box.overlap(candidate.box) >= 0.6 }) { continue }
            let priorIndex = oldNames.indices
                .filter { oldNames[$0].observation.label == candidate.label &&
                    oldNames[$0].observation.box.overlap(candidate.box) >= 0.35 }
                .max { oldNames[$0].observation.box.overlap(candidate.box) <
                    oldNames[$1].observation.box.overlap(candidate.box) }
            let count = priorIndex.map { oldNames.remove(at: $0).count } ?? 0
            newNames.append(NameTrack(observation: candidate, count: min(count + 1, candidate.label == "toilet" ? 3 : 2)))
        }
        names = newNames

        var oldRegions = regions
        var newRegions: [RegionTrack] = []
        for box in visualBoxes where box.isValid && (0.005...0.95).contains(box.area) {
            if newRegions.contains(where: { $0.box.sameRegion(as: box) }) { continue }
            let priorIndex = oldRegions.indices.filter { oldRegions[$0].box.overlap(box) >= 0.35 }
                .max { oldRegions[$0].box.overlap(box) < oldRegions[$1].box.overlap(box) }
            let count = priorIndex.map { oldRegions.remove(at: $0).count } ?? 0
            newRegions.append(RegionTrack(box: box, visual: true, count: min(count + 1, 2)))
        }
        regions = newRegions

        let recognized = names.filter { $0.count >= ($0.observation.label == "toilet" ? 3 : 2) }
            .map { AILocatedObject(label: $0.observation.label, box: $0.observation.box, isVisualRegion: false) }
        let unknown = regions.filter { track in
            track.count >= 2 && !recognized.contains { $0.box.sameRegion(as: track.box) }
        }.map { AILocatedObject(label: nil, box: $0.box, isVisualRegion: true) }
        let selectedNames = Array(recognized.prefix(unknown.isEmpty ? 3 : 2))
        let selectedUnknown = Array(unknown.prefix(3 - selectedNames.count))
        let pending = names.contains { $0.count < ($0.observation.label == "toilet" ? 3 : 2) } ||
            regions.contains { $0.count < 2 }
        return AIFusionResult(objects: selectedNames + selectedUnknown, needsConfirmation: pending)
    }
}

enum AISceneDecision {
    case initial, changed, refresh, confirmation, unchanged, rateLimited
}

/// Compares camera thumbnails against the last image that completed inference.
final class AISceneGate {
    private var baseline: [UInt8]?
    private var geometry = ""
    private var lastAnalysis = 0.0

    func reset() { baseline = nil; geometry = ""; lastAnalysis = 0 }

    func evaluate(_ pixels: [UInt8], geometry newGeometry: String,
                  time: TimeInterval, confirmationNeeded: Bool) -> AISceneDecision {
        guard pixels.count == 64 * 48 else { return .unchanged }
        guard let baseline else { return .initial }
        if time - lastAnalysis < 1 { return .rateLimited }
        if geometry != newGeometry { return .changed }
        if time - lastAnalysis >= 5 { return .refresh }
        let exposure = Double(pixels.indices.reduce(0) { $0 + Int(pixels[$1]) - Int(baseline[$1]) }) / Double(pixels.count)
        if abs(exposure) >= 20 { return .changed }
        let differences = pixels.indices.map { abs(Double(pixels[$0]) - Double(baseline[$0]) - exposure) }
        if differences.reduce(0, +) / Double(differences.count) >= 8 { return .changed }
        for tileY in stride(from: 0, to: 48, by: 8) {
            for tileX in stride(from: 0, to: 64, by: 8) {
                var total = 0.0
                var changed = 0
                for y in tileY..<(tileY + 8) {
                    for x in tileX..<(tileX + 8) {
                        let difference = differences[y * 64 + x]
                        total += difference
                        if difference >= 12 { changed += 1 }
                    }
                }
                if total / 64 >= 18 && changed >= 16 { return .changed }
            }
        }
        return confirmationNeeded ? .confirmation : .unchanged
    }

    func markAnalyzed(_ pixels: [UInt8], geometry: String, time: TimeInterval) {
        baseline = pixels
        self.geometry = geometry
        lastAnalysis = time
    }
}

enum AIImageSamples {
    static func upright(_ image: UIImage) -> UIImage {
        guard image.imageOrientation != .up else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: image.size)) }
    }

    static func gray(_ image: UIImage, width: Int, height: Int) -> [UInt8]? {
        guard let cgImage = image.cgImage else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        let success = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let base = bytes.baseAddress,
                  let context = CGContext(data: base, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return success ? pixels : nil
    }

    static func rgba(_ image: UIImage, width: Int, height: Int) -> [UInt8]? {
        guard let cgImage = image.cgImage else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let success = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let base = bytes.baseAddress,
                  let context = CGContext(data: base, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                              CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return success ? pixels : nil
    }
}

/// iOS Vision's local foreground instances replace Android's ML Kit/U2Netp region proposals.
enum AIForegroundRegions {
    static func detect(_ image: UIImage) throws -> [AIBox] {
        guard let cgImage = image.cgImage else { return [] }
        let request = VNGenerateForegroundInstanceMaskRequest()
        try VNImageRequestHandler(cgImage: cgImage).perform([request])
        guard let observation = request.results?.first else { return [] }
        let buffer = observation.instanceMask
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent8 else { return [] }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var extents: [UInt8: (minX: Int, minY: Int, maxX: Int, maxY: Int, count: Int)] = [:]
        for y in 0..<height {
            for x in 0..<width {
                let value = bytes[y * stride + x]
                if value == 0 { continue }
                let old = extents[value] ?? (x, y, x, y, 0)
                extents[value] = (min(old.minX, x), min(old.minY, y),
                                  max(old.maxX, x), max(old.maxY, y), old.count + 1)
            }
        }
        return extents.values.sorted { $0.count > $1.count }.compactMap { item in
            let box = AIBox(left: CGFloat(item.minX) / CGFloat(width),
                            top: CGFloat(item.minY) / CGFloat(height),
                            right: CGFloat(item.maxX + 1) / CGFloat(width),
                            bottom: CGFloat(item.maxY + 1) / CGFloat(height))
            return item.count >= width * height / 200 && box.area <= 0.95 && box.isValid ? box : nil
        }.prefix(3).map { $0 }
    }
}

final class AIStainDetector {
    private struct Candidate { let box: AIBox; let label: String?; let count: Int }
    private var previous: [Candidate] = []
    private var geometry = ""
    private var lastTime = 0.0

    func reset() { previous = []; geometry = ""; lastTime = 0 }

    func analyze(_ image: UIImage, objects: [AILocatedObject],
                 time: TimeInterval, geometry newGeometry: String) -> (stained: [AILocatedObject], pending: Bool) {
        if geometry != newGeometry || (lastTime > 0 && (time < lastTime || time - lastTime > 8)) { reset() }
        geometry = newGeometry
        lastTime = time
        guard let pixels = AIImageSamples.rgba(image, width: 160, height: 120) else { return ([], false) }
        let old = previous
        let next: [Candidate] = objects.compactMap { object in
            guard object.box.isValid, !object.isVisualRegion, object.label != "person",
                  Self.looksStained(pixels, width: 160, height: 120, box: object.box) else { return nil }
            let prior = old.filter { $0.label == object.label && $0.box.sameRegion(as: object.box) }
                .max { $0.box.overlap(object.box) < $1.box.overlap(object.box) }
            return Candidate(box: object.box, label: object.label, count: min(2, (prior?.count ?? 0) + 1))
        }
        previous = next
        let stained = next.filter { $0.count >= 2 }
            .map { AILocatedObject(label: $0.label, box: $0.box, isVisualRegion: false) }
        return (stained, next.contains { $0.count < 2 })
    }

    static func looksStained(_ pixels: [UInt8], width: Int, height: Int, box: AIBox) -> Bool {
        guard box.isValid, box.area >= 0.005 else { return false }
        let insetX = box.width * 0.1
        let insetY = box.height * 0.1
        let left = max(0, min(width - 1, Int((box.left + insetX) * CGFloat(width))))
        let right = max(left + 1, min(width, Int((box.right - insetX) * CGFloat(width))))
        let top = max(0, min(height - 1, Int((box.top + insetY) * CGFloat(height))))
        let bottom = max(top + 1, min(height, Int((box.bottom - insetY) * CGFloat(height))))
        let total = (right - left) * (bottom - top)
        guard total >= 64 else { return false }
        var light = 0
        var warm = 0
        for y in top..<bottom {
            for x in left..<right {
                let index = (y * width + x) * 4
                let r = Int(pixels[index]), g = Int(pixels[index + 1]), b = Int(pixels[index + 2])
                let highest = max(r, max(g, b))
                let lowest = min(r, min(g, b))
                if lowest >= 170 && highest - lowest <= 35 { light += 1 }
                let red = r >= 110 && r >= g + 40 && r >= b + 45
                let yellow = r >= 145 && g >= 110 && b <= min(r, g) - 55 && abs(r - g) <= 75
                let brown = (70...180).contains(r) && (35...140).contains(g) && r >= g + 25 && b <= g - 15
                if red || yellow || brown { warm += 1 }
            }
        }
        return Double(light) >= Double(total) * 0.4 && warm >= max(16, Int(Double(total) * 0.05))
    }
}

enum AIDescription {
    static func describe(_ objects: [AILocatedObject], stained: [AILocatedObject]) -> String {
        let descriptions = objects.filter { $0.box.isValid }.map { object -> String in
            let horizontal = object.box.centerX < 1.0 / 3 ? "left" :
                object.box.centerX > 2.0 / 3 ? "right" : "center"
            let position: String
            if object.box.centerY < 1.0 / 3 { position = "in the upper \(horizontal)" }
            else if object.box.centerY > 2.0 / 3 { position = "in the lower \(horizontal)" }
            else if horizontal == "center" { position = "in the center" }
            else { position = "on the \(horizontal)" }
            let label = object.label ?? (object.isVisualRegion ? "Unidentified region" : "Unrecognized object")
            let distance: String
            if let meters = object.estimatedDistanceMeters, meters.isFinite, (0.3...10).contains(meters) {
                let value = meters < 2 ? String(format: "%.1f", meters) : String(Int(meters.rounded()))
                distance = ", estimated about \(value) metres away"
            } else { distance = "" }
            return "\(label) \(position)\(distance)"
        }
        var unique: [String] = []
        for description in descriptions where !unique.contains(description) { unique.append(description) }
        let scene = unique.isEmpty ? "No reliable detections in this frame" : unique.prefix(3).joined(separator: "; ")
        guard let first = stained.first else { return scene }
        return "Possible stain on \(first.label ?? "an object"). Check whether it needs cleaning; \(scene)"
    }
}
