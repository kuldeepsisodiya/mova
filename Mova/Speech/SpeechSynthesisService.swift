import Foundation
@preconcurrency import AVFoundation

/// Speaks translations aloud.
///
/// Feedback-loop prevention:
/// - App-audio capture sets `excludesCurrentProcessAudio`, so Mova's own voice is never captured.
/// - For microphone input the pipeline asks `isSpeaking` / `recentlySpoke(_:)` and drops
///   transcripts that match what Mova just said.
@MainActor
final class SpeechSynthesisService: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var recentUtterances: [(text: String, at: Date)] = []
    var rate: Float = AVSpeechUtteranceDefaultSpeechRate
    private(set) var isSpeaking = false

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, language: Locale.Language) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: language.maximalIdentifier)
            ?? AVSpeechSynthesisVoice(language: language.languageCode?.identifier ?? "en")
        utterance.rate = rate
        recentUtterances.append((text, .now))
        recentUtterances.removeAll { Date.now.timeIntervalSince($0.at) > 20 }
        synthesizer.speak(utterance)
    }

    func stop() { synthesizer.stopSpeaking(at: .immediate) }

    /// True when `text` looks like an echo of something Mova said in the last 20 seconds.
    func recentlySpoke(_ text: String) -> Bool {
        let probe = ScreenChangeTracker.normalize(text)
        guard probe.count > 3 else { return false }
        return recentUtterances.contains { utterance in
            let spoken = ScreenChangeTracker.normalize(utterance.text)
            return spoken.contains(probe) || probe.contains(spoken)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor in self.isSpeaking = true }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let stillSpeaking = synthesizer.isSpeaking
        Task { @MainActor in self.isSpeaking = stillSpeaking }
    }
}
