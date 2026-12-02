import Foundation

/// Drops frames that arrive faster than the requested rate (iOS has no `minimumFrameInterval`).
nonisolated struct FrameThrottle: Sendable {
    var interval: TimeInterval
    private var last: Date = .distantPast

    init(framesPerSecond: Double) { interval = 1 / max(framesPerSecond, 0.1) }

    mutating func shouldAccept(at now: Date = .now) -> Bool {
        guard now.timeIntervalSince(last) >= interval else { return false }
        last = now
        return true
    }
}
