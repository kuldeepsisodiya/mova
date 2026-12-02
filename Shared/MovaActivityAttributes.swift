#if canImport(ActivityKit) && os(iOS)
import ActivityKit
import Foundation

/// The Live Activity shown on the Lock Screen and in the Dynamic Island during a session.
/// Compiled into the app (which starts and updates it) and the MovaLive widget extension
/// (which draws it).
nonisolated struct MovaActivityAttributes: ActivityAttributes {
    nonisolated struct ContentState: Codable, Hashable, Sendable {
        /// The latest translation. Empty until the first one, or in privacy mode.
        var translation: String
        var original: String
        var isPaused: Bool
        var count: Int
    }

    /// "EN → HI", fixed for the session.
    var pairLabel: String
    var startedAt: Date
}
#endif
