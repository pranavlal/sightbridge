import Foundation
import UIKit

/// Tracks expansion in a confirmed object box. It does not measure distance.
final class AICollisionTracker {
    struct Frame {
        let pixels: [UInt8]
        let width: Int
        let height: Int
        let time: TimeInterval
        let geometry: String
        let objects: [AILocatedObject]
        let analysisID: Int
        let analysisAge: TimeInterval
    }

    struct Result { let alert: String?; let announce: Bool }
    private struct Match { let x: Int; let y: Int; let nextX: Int; let nextY: Int }
    private struct Motion { let scale: Double; let dx: Double; let dy: Double }
    private struct Growth { let time: TimeInterval; let logScale: Double }
    private struct Target { var box: AIBox; let label: String?; var analysisID: Int }

    private var previous: Frame?
    private var target: Target?
    private var growth: [Growth] = []
    private var consecutiveWarnings = 0
    private var alertUntil = 0.0
    private var lastAnnouncement = -Double.infinity

    func reset() {
        previous = nil
        target = nil
        growth = []
        consecutiveWarnings = 0
        alertUntil = 0
        lastAnnouncement = -Double.infinity
    }

    func update(_ frame: Frame) -> Result {
        guard let old = previous, old.geometry == frame.geometry,
              old.width == frame.width, old.height == frame.height,
              frame.time > old.time, frame.time - old.time <= 0.3 else {
            reset()
            previous = frame
            return Result(alert: nil, announce: false)
        }
        let candidate = frame.objects.filter {
            $0.box.isValid && $0.box.area >= 0.025 &&
                (0.32...0.68).contains($0.box.centerX) && $0.box.bottom >= 0.42
        }.max { $0.box.area < $1.box.area }
        guard let candidate, frame.analysisAge <= 7 else {
            previous = frame
            target = nil
            growth = []
            consecutiveWarnings = 0
            alertUntil = 0
            return Result(alert: nil, announce: false)
        }
        if target == nil || target?.analysisID != frame.analysisID {
            if target == nil || target?.box.sameRegion(as: candidate.box) != true || target?.label != candidate.label {
                growth = []
                consecutiveWarnings = 0
                alertUntil = 0
            }
            target = Target(box: candidate.box, label: candidate.label, analysisID: frame.analysisID)
            previous = frame
            return Result(alert: nil, announce: false)
        }
        if frame.time - old.time < 0.045 { return currentAlert(at: frame.time) }
        previous = frame
        guard let tracked = target,
              let motion = Self.estimateMotion(old.pixels, frame.pixels,
                                               width: frame.width, height: frame.height, box: tracked.box),
              (0.985...1.14).contains(motion.scale),
              let projected = Self.project(tracked.box, motion: motion,
                                           width: frame.width, height: frame.height),
              projected.area <= 0.9 else {
            growth = []
            consecutiveWarnings = 0
            return currentAlert(at: frame.time)
        }
        target?.box = projected
        if motion.scale < 0.995 { growth = [] }
        else { growth.append(Growth(time: frame.time, logScale: log(motion.scale))) }
        growth.removeAll { frame.time - $0.time > 0.85 }
        let duration = growth.isEmpty ? 0 : frame.time - growth[0].time
        let expansion = exp(growth.reduce(0) { $0 + $1.logScale }) - 1
        let timeToContact = expansion > 0 ? duration / expansion : Double.infinity
        let likely = growth.count >= 5 && duration >= 0.35 && expansion >= 0.12 &&
            timeToContact <= 2 && (0.32...0.68).contains(projected.centerX) && projected.bottom >= 0.5
        consecutiveWarnings = likely ? min(2, consecutiveWarnings + 1) : 0
        if consecutiveWarnings >= 2 {
            alertUntil = frame.time + 1.2
            let announce = frame.time - lastAnnouncement >= 5
            if announce { lastAnnouncement = frame.time }
            return Result(alert: Self.message(tracked.label), announce: announce)
        }
        return currentAlert(at: frame.time)
    }

    private func currentAlert(at time: TimeInterval) -> Result {
        guard time <= alertUntil, let target else { return Result(alert: nil, announce: false) }
        return Result(alert: Self.message(target.label), announce: false)
    }

    private static func message(_ label: String?) -> String {
        guard let label, !label.isEmpty else { return "Caution. Possible collision ahead." }
        return "Caution. Possible collision with \(label) ahead."
    }

    private static func project(_ box: AIBox, motion: Motion, width: Int, height: Int) -> AIBox? {
        let w = CGFloat(width), h = CGFloat(height)
        let cx = box.centerX * w, cy = box.centerY * h
        let scale = CGFloat(motion.scale), dx = CGFloat(motion.dx), dy = CGFloat(motion.dy)
        let result = AIBox(left: (cx + (box.left * w - cx) * scale + dx) / w,
                           top: (cy + (box.top * h - cy) * scale + dy) / h,
                           right: (cx + (box.right * w - cx) * scale + dx) / w,
                           bottom: (cy + (box.bottom * h - cy) * scale + dy) / h)
        return result.isValid ? result : nil
    }

    /// Sparse block matching, followed by separate horizontal and vertical scale fits.
    private static func estimateMotion(_ before: [UInt8], _ after: [UInt8],
                                       width: Int, height: Int, box: AIBox) -> Motion? {
        guard box.isValid, before.count == width * height, after.count == before.count else { return nil }
        let left = max(10, Int(box.left * CGFloat(width)) + 4)
        let right = min(width - 11, Int(box.right * CGFloat(width)) - 4)
        let top = max(10, Int(box.top * CGFloat(height)) + 4)
        let bottom = min(height - 11, Int(box.bottom * CGFloat(height)) - 4)
        guard right - left >= 20, bottom - top >= 18 else { return nil }
        var matches: [Match] = []
        for row in 0..<6 {
            for column in 0..<8 {
                let x = left + (column + 1) * (right - left) / 9
                let y = top + (row + 1) * (bottom - top) / 7
                let horizontal = abs(Int(before[y * width + x - 2]) - Int(before[y * width + x + 2]))
                let vertical = abs(Int(before[(y - 2) * width + x]) - Int(before[(y + 2) * width + x]))
                if horizontal + vertical < 30 { continue }
                var best = Int.max, second = Int.max
                var bestX = x, bestY = y
                for dy in -7...7 {
                    for dx in -7...7 {
                        let nx = x + dx, ny = y + dy
                        var error = 0
                        for py in -2...2 {
                            for px in -2...2 {
                                error += abs(Int(before[(y + py) * width + x + px]) -
                                    Int(after[(ny + py) * width + nx + px]))
                            }
                        }
                        if error < best { second = best; best = error; bestX = nx; bestY = ny }
                        else if error < second { second = error }
                    }
                }
                if best <= 750 && Double(second) >= Double(best) * 1.08 + 10 {
                    matches.append(Match(x: x, y: y, nextX: bestX, nextY: bestY))
                }
            }
        }
        guard matches.count >= 10 else { return nil }
        let sortedDx = matches.map { $0.nextX - $0.x }.sorted()
        let sortedDy = matches.map { $0.nextY - $0.y }.sorted()
        let medianDx = sortedDx[matches.count / 2], medianDy = sortedDy[matches.count / 2]
        let inliers = matches.filter {
            abs($0.nextX - $0.x - medianDx) <= 4 && abs($0.nextY - $0.y - medianDy) <= 4
        }
        guard inliers.count >= 10,
              (inliers.map(\.x).max() ?? 0) - (inliers.map(\.x).min() ?? 0) >= 16,
              (inliers.map(\.y).max() ?? 0) - (inliers.map(\.y).min() ?? 0) >= 12 else { return nil }
        let count = Double(inliers.count)
        let px = inliers.reduce(0.0) { $0 + Double($1.x) } / count
        let py = inliers.reduce(0.0) { $0 + Double($1.y) } / count
        let qx = inliers.reduce(0.0) { $0 + Double($1.nextX) } / count
        let qy = inliers.reduce(0.0) { $0 + Double($1.nextY) } / count
        let denomX = inliers.reduce(0.0) { $0 + pow(Double($1.x) - px, 2) }
        let denomY = inliers.reduce(0.0) { $0 + pow(Double($1.y) - py, 2) }
        guard denomX >= 100, denomY >= 100 else { return nil }
        let sx = inliers.reduce(0.0) { $0 + (Double($1.x) - px) * (Double($1.nextX) - qx) } / denomX
        let sy = inliers.reduce(0.0) { $0 + (Double($1.y) - py) * (Double($1.nextY) - qy) } / denomY
        guard sx > 0, sy > 0, abs(sx - sy) <= 0.045 else { return nil }
        return Motion(scale: sqrt(sx * sy), dx: qx - px, dy: qy - py)
    }
}

final class AICollisionWorker {
    private let queue = DispatchQueue(label: "com.sightbridge.ai-motion", qos: .userInitiated)
    private let lock = NSLock()
    private let tracker = AICollisionTracker()
    private var generation = 0
    private var running = false
    private var busy = false
    private var lastOffer = 0.0
    private var lastAlert: String?
    var onAlert: (@MainActor (String?, Bool) -> Void)?

    func start() {
        lock.lock()
        generation += 1
        running = true
        busy = false
        lastOffer = 0
        let token = generation
        lock.unlock()
        queue.async { [self] in
            guard isCurrent(token) else { return }
            tracker.reset()
            lastAlert = nil
        }
    }

    func stop() {
        lock.lock()
        generation += 1
        running = false
        busy = false
        lock.unlock()
    }

    func offer(_ image: UIImage, objects: [AILocatedObject], analysisID: Int,
               analysisAge: TimeInterval, source: String, simulated: Bool) {
        guard !simulated else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        guard running, !busy, now - lastOffer >= 0.05 else { lock.unlock(); return }
        lastOffer = now
        busy = true
        let token = generation
        lock.unlock()
        queue.async { [self] in
            defer { finish(token) }
            guard isCurrent(token) else { return }
            let upright = AIImageSamples.upright(image)
            guard let pixels = AIImageSamples.gray(upright, width: 160, height: 120) else { return }
            let geometry = "\(source):\(upright.cgImage?.width ?? 0)x\(upright.cgImage?.height ?? 0)"
            let frame = AICollisionTracker.Frame(pixels: pixels, width: 160, height: 120, time: now,
                                                 geometry: geometry, objects: objects, analysisID: analysisID,
                                                 analysisAge: analysisAge)
            let result = tracker.update(frame)
            guard result.alert != lastAlert || result.announce else { return }
            lastAlert = result.alert
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isCurrent(token) else { return }
                self.onAlert?(result.alert, result.announce)
            }
        }
    }

    private func isCurrent(_ token: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running && generation == token
    }

    private func finish(_ token: Int) {
        lock.lock()
        if generation == token { busy = false }
        lock.unlock()
    }
}
