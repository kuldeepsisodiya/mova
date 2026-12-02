import Foundation

nonisolated enum AudioInput: String, Codable, Sendable, CaseIterable, Identifiable {
    case appAudio, microphone
    var id: String { rawValue }
    var title: String { self == .appAudio ? "App audio" : "Microphone" }
}

nonisolated enum LiveLayout: String, Codable, Sendable, CaseIterable, Identifiable {
    case translation, bilingual, subtitle
    var id: String { rawValue }
    var title: String {
        switch self {
        case .translation: "Translation"
        case .bilingual: "Bilingual"
        case .subtitle: "Subtitles"
        }
    }
}

/// Non-sensitive settings. Nothing here contains translated content or secrets.
nonisolated struct Preferences: Codable, Sendable, Equatable {
    var sourceLanguage: String? = "en"
    var targetLanguage: String = "hi"
    var favoriteLanguages: [String] = ["en", "hi"]
    var recentLanguages: [String] = []
    var captureMode: CaptureMode = .screen
    var audioInput: AudioInput = .appAudio
    var translationMode: TranslationMode = .automatic
    var outputs = OutputDestinations()
    var retention: RetentionPolicy = .default
    var clearHistoryOnStop = false
    var privacyMode = false
    var faceIDLock = false
    var serverMode: ServerMode = .localOnly
    var lanWarningAcknowledged = false
    var captureFramesPerSecond: Double = 1
    var subtitleDelay: Double = 0
    var speechRate: Double = 0.5
    var liveLayout: LiveLayout = .bilingual
    var floatingFontSize: Double = 20
    var floatingOpacity: Double = 1
    var showOriginalInFloating = true
    var hasSeenDashboardPassword = false

    static let storageKey = "app.mova.preferences.v1"

    static func load(from defaults: UserDefaults = .standard) -> Preferences {
        guard let data = defaults.data(forKey: storageKey),
              let prefs = try? JSONDecoder().decode(Preferences.self, from: data) else { return Preferences() }
        return prefs
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.storageKey) }
    }

    /// Privacy mode overrides: no persistence, no LAN, current translation only.
    var effectiveRetention: RetentionPolicy { privacyMode ? .zeroHistory : retention }
    var effectiveServerMode: ServerMode { privacyMode ? .localOnly : serverMode }

    mutating func noteRecent(_ code: String) {
        recentLanguages.removeAll { $0 == code }
        recentLanguages.insert(code, at: 0)
        recentLanguages = Array(recentLanguages.prefix(6))
    }
}
