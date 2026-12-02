import Foundation

/// Simulator-only design review aid. Compiled into DEBUG builds only, enabled with
/// the `-MovaDemo` launch argument, and always labelled "Demo" in the interface.
/// It replaces the translator with canned output; the rest of the pipeline is real.
enum DemoMode {
    static var isEnabled: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-MovaDemo")
        #else
        false
        #endif
    }

    static let script: [(String, String)] = [
        ("Welcome back to the channel.", "चैनल पर फिर से आपका स्वागत है।"),
        ("Today we're looking at how trains get their power.", "आज हम देखेंगे कि ट्रेनों को बिजली कैसे मिलती है।"),
        ("The overhead line carries twenty-five thousand volts.", "ऊपर की लाइन में पच्चीस हज़ार वोल्ट होते हैं।"),
        ("Don't forget to check the description for links.", "लिंक के लिए विवरण देखना न भूलें।"),
    ]
}

#if DEBUG
actor DemoTranslator: Translating {
    func translate(_ text: String, from source: Locale.Language, to target: Locale.Language, lowLatency: Bool) async throws -> String {
        try await Task.sleep(for: .milliseconds(Int.random(in: 120...320)))
        if let match = DemoMode.script.first(where: { text.hasPrefix($0.0.prefix(max(1, text.count - 1))) || $0.0 == text }) {
            // Partial input gets a proportionally partial translation.
            let fraction = Double(text.count) / Double(match.0.count)
            let words = match.1.split(separator: " ")
            return words.prefix(max(1, Int(Double(words.count) * min(fraction, 1)))).joined(separator: " ")
        }
        return "[Demo] \(text)"
    }
}

extension SessionCoordinator {
    /// Plays the demo script through the real recording path, word by word, like live speech.
    func runDemoScript() async {
        guard DemoMode.isEnabled else { return }
        await demoBegin()
        for (sentence, _) in DemoMode.script {
            let id = UUID()
            let words = sentence.split(separator: " ")
            for count in stride(from: 2, to: words.count, by: 2) {
                await demoRecord(words.prefix(count).joined(separator: " "), id: id, isFinal: false)
                try? await Task.sleep(for: .milliseconds(450))
            }
            await demoRecord(sentence, id: id, isFinal: true)
            try? await Task.sleep(for: .milliseconds(900))
        }
    }
}
#endif
