import AVFoundation
import UIKit

/// Routes descriptions through VoiceOver when active, otherwise iOS speech.
@MainActor
final class AISpeech {
    private let synthesizer = AVSpeechSynthesizer()
    private var lastSpeech = 0.0
    private var lastSpoken = ""

    func reset() {
        synthesizer.stopSpeaking(at: .immediate)
        lastSpeech = 0
        lastSpoken = ""
    }

    func say(_ description: String, priority: Bool = false) {
        guard description != "Checking objects", !description.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let changed = description != lastSpoken
        let minimum = priority ? 3.0 : 6.0
        guard now - lastSpeech >= minimum && (changed || now - lastSpeech >= 15) else { return }
        lastSpeech = now
        lastSpoken = description
        speak(description)
    }

    func sayUrgent(_ description: String) {
        lastSpeech = ProcessInfo.processInfo.systemUptime
        lastSpoken = description
        speak(description)
    }

    private func speak(_ description: String) {
        if UIAccessibility.isVoiceOverRunning {
            synthesizer.stopSpeaking(at: .immediate)
            UIAccessibility.post(notification: .announcement, argument: description)
        } else {
            let utterance = AVSpeechUtterance(string: description)
            utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
            synthesizer.stopSpeaking(at: .immediate)
            synthesizer.speak(utterance)
        }
    }
}
