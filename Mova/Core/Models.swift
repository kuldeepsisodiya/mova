import Foundation
import CoreGraphics

/// Where a piece of text came from.
nonisolated enum SourceType: String, Codable, Sendable, CaseIterable {
    case screen
    case audio
    case microphone
    case image
    case clipboard
    case manual
}

/// What the user wants to translate during a live session.
nonisolated enum CaptureMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case screen, audio, both
    var id: String { rawValue }
    var title: String {
        switch self {
        case .screen: "Screen"
        case .audio: "Audio"
        case .both: "Both"
        }
    }
    var symbol: String {
        switch self {
        case .screen: "rectangle.on.rectangle"
        case .audio: "waveform"
        case .both: "rectangle.and.waveform"
        }
    }
}

/// Translation strategy chosen by the user.
nonisolated enum TranslationMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case instant, intelligence, automatic
    var id: String { rawValue }
    var title: String {
        switch self {
        case .instant: "Instant"
        case .intelligence: "Intelligence"
        case .automatic: "Automatic"
        }
    }
    var summary: String {
        switch self {
        case .instant: "Fastest. Uses on-device translation only."
        case .intelligence: "Refines phrasing with Apple Intelligence when it's available."
        case .automatic: "Picks per sentence based on length, heat and speed."
        }
    }
}

/// One translated item. This is also the wire format for the dashboard.
nonisolated struct TranslationEvent: Codable, Sendable, Identifiable, Hashable {
    var id: UUID
    var timestamp: Date
    var source: SourceType
    var originalText: String
    var translatedText: String
    var sourceLanguage: String
    var targetLanguage: String
    /// Milliseconds from the moment the text was recognized until translation finished.
    var latencyMs: Int
    var isFinal: Bool
    var boxes: [TextBox]?
    /// Engine that produced the translation: "translation", "intelligence" or "passthrough".
    var engine: String

    init(id: UUID = UUID(), timestamp: Date = .now, source: SourceType, originalText: String,
         translatedText: String, sourceLanguage: String, targetLanguage: String,
         latencyMs: Int, isFinal: Bool, boxes: [TextBox]? = nil, engine: String = "translation") {
        self.id = id; self.timestamp = timestamp; self.source = source
        self.originalText = originalText; self.translatedText = translatedText
        self.sourceLanguage = sourceLanguage; self.targetLanguage = targetLanguage
        self.latencyMs = latencyMs; self.isFinal = isFinal; self.boxes = boxes; self.engine = engine
    }
}

/// Retention presets from the privacy spec.
nonisolated enum RetentionPolicy: String, Codable, Sendable, CaseIterable, Identifiable {
    case zeroHistory, fiveMinutes, fifteenMinutes, thirtyMinutes, oneHour, oneDay, sessionOnly, keepEverything

    var id: String { rawValue }

    static let `default`: RetentionPolicy = .fifteenMinutes

    var title: String {
        switch self {
        case .zeroHistory: "Current translation only"
        case .fiveMinutes: "5 minutes"
        case .fifteenMinutes: "15 minutes"
        case .thirtyMinutes: "30 minutes"
        case .oneHour: "1 hour"
        case .oneDay: "24 hours"
        case .sessionOnly: "Until translation stops"
        case .keepEverything: "Keep everything"
        }
    }

    /// One sentence describing what happens, shown under the picker.
    var explanation: String {
        switch self {
        case .zeroHistory: "Only the latest translation is kept. Everything before it is deleted right away."
        case .fiveMinutes, .fifteenMinutes, .thirtyMinutes, .oneHour:
            "Translations older than \(title) are deleted continuously, on this iPhone and on every connected browser."
        case .oneDay: "Translations are kept for 24 hours on this iPhone, encrypted, then deleted."
        case .sessionOnly: "Everything is deleted the moment you stop translating."
        case .keepEverything: "Translations stay on this iPhone, encrypted, until you delete them."
        }
    }

    /// Maximum age, or nil when age is not the limit.
    var maxAge: TimeInterval? {
        switch self {
        case .zeroHistory: 0
        case .fiveMinutes: 5 * 60
        case .fifteenMinutes: 15 * 60
        case .thirtyMinutes: 30 * 60
        case .oneHour: 60 * 60
        case .oneDay: 24 * 60 * 60
        case .sessionOnly, .keepEverything: nil
        }
    }

    /// Whether history should be written to disk at all.
    var persists: Bool { self == .oneDay || self == .keepEverything }
}

/// Where translated output goes.
nonisolated struct OutputDestinations: Codable, Sendable, Hashable {
    var floatingWindow = true
    /// The system Picture in Picture window, shown over other apps.
    var pictureInPicture = true
    /// The Live Activity on the Lock Screen and in the Dynamic Island.
    var liveActivity = true
    var localDashboard = false
    var networkDashboard = false
    var translatedVoice = false

    init() {}

    // Settings saved before a field existed still decode, with that field's default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        floatingWindow = try c.decodeIfPresent(Bool.self, forKey: .floatingWindow) ?? true
        pictureInPicture = try c.decodeIfPresent(Bool.self, forKey: .pictureInPicture) ?? true
        liveActivity = try c.decodeIfPresent(Bool.self, forKey: .liveActivity) ?? true
        localDashboard = try c.decodeIfPresent(Bool.self, forKey: .localDashboard) ?? false
        networkDashboard = try c.decodeIfPresent(Bool.self, forKey: .networkDashboard) ?? false
        translatedVoice = try c.decodeIfPresent(Bool.self, forKey: .translatedVoice) ?? false
    }
}
