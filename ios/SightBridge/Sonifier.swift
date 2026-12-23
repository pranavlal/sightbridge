import AVFoundation
import CoreGraphics
import UIKit

/// Short stereo brightness sweep inspired by the publicly documented image-to-sound
/// approach used by raspivoice. This is an independent Swift implementation.
@MainActor
final class Sonifier {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let sampleRate = 44_100.0
    private var ready = false

    func play(image: UIImage, right: UIImage? = nil) {
        guard let pixels = Self.luminance(image) else { return }
        let rightPixels = right.flatMap(Self.luminance)
        do {
            if !ready {
                let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
                engine.attach(player)
                engine.connect(player, to: engine.mainMixerNode, format: format)
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try AVAudioSession.sharedInstance().setActive(true)
                try engine.start()
                ready = true
            }
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050),
                  let channels = buffer.floatChannelData else { return }
            buffer.frameLength = 22_050
            let width = 32, height = 24
            let samplesPerColumn = Int(buffer.frameLength) / width
            // Sweep columns left to right. Height maps exponentially to pitch.
            // Stereo balance follows horizontal position. Soft edges avoid clicks.
            for sample in 0..<Int(buffer.frameLength) {
                let column = min(width - 1, sample / samplesPerColumn)
                let time = Double(sample) / sampleRate
                let phaseInColumn = Double(sample % samplesPerColumn) / Double(samplesPerColumn)
                let envelope = sin(.pi * phaseInColumn)
                var sum = 0.0
                var rightSum = 0.0
                for row in 0..<height {
                    let brightness = Double(pixels[row * width + column]) / 255.0
                    let frequency = 500.0 * pow(10.0, Double(height - 1 - row) / Double(height - 1))
                    let tone = sin(2 * .pi * frequency * time) / Double(height)
                    sum += brightness * tone
                    if let rightPixels {
                        rightSum += Double(rightPixels[row * width + column]) / 255.0 * tone
                    }
                }
                if rightPixels != nil {
                    // Each ear receives the corresponding rear-camera view.
                    channels[0][sample] = Float(sum * envelope * 0.55)
                    channels[1][sample] = Float(rightSum * envelope * 0.55)
                } else {
                    let position = Double(column) / Double(width - 1)
                    let value = Float(sum * envelope * 0.55)
                    channels[0][sample] = value * Float(sqrt(1 - position))
                    channels[1][sample] = value * Float(sqrt(position))
                }
            }
            player.stop()
            player.scheduleBuffer(buffer)
            player.play()
        } catch {
            NSLog("[SightBridge] Sonification audio error: \(error)")
        }
    }

    func stop() { player.stop() }

    private static func luminance(_ image: UIImage) -> [UInt8]? {
        guard let cgImage = image.cgImage else { return nil }
        let width = 32, height = 24
        var pixels = [UInt8](repeating: 0, count: width * height)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let worked = pixels.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress,
                  let context = CGContext(data: base, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: colorSpace, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return worked ? pixels : nil
    }
}
