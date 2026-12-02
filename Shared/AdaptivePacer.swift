import Foundation

/// Decides when the next screen frame gets OCR.
///
/// iOS has no `minimumFrameInterval`, so ScreenCaptureKit delivers every frame and Mova has
/// to pace itself. OCR is the expensive step (it runs on the Neural Engine and CPU), and
/// running it once a second on a game or video, whose pixels change constantly, heated an
/// iPhone 16 noticeably. The pacer:
/// - backs off when frames bring no new text (×1.5 each time, up to `maxInterval`),
///   and returns to the base rate as soon as new text appears
/// - slows further as the iPhone warms up, and in Low Power Mode
nonisolated struct AdaptivePacer: Sendable {
    let baseInterval: TimeInterval
    let maxInterval: TimeInterval
    private(set) var interval: TimeInterval
    private var last: Date = .distantPast

    init(framesPerSecond: Double, maxInterval: TimeInterval = 4) {
        baseInterval = 1 / max(framesPerSecond, 0.1)
        self.maxInterval = max(maxInterval, baseInterval)
        interval = baseInterval
    }

    static func heatFactor(_ thermal: ProcessInfo.ThermalState, lowPower: Bool) -> Double {
        let heat: Double = switch thermal {
        case .nominal: 1
        case .fair: 1.5
        case .serious: 3
        case .critical: 8
        @unknown default: 3
        }
        return lowPower ? heat * 2 : heat
    }

    mutating func shouldRun(now: Date = .now, thermal: ProcessInfo.ThermalState = .nominal, lowPower: Bool = false) -> Bool {
        let wait = interval * Self.heatFactor(thermal, lowPower: lowPower)
        guard now.timeIntervalSince(last) >= wait else { return false }
        last = now
        return true
    }

    /// Call after each frame that was looked at.
    mutating func record(foundNewText: Bool) {
        interval = foundNewText ? baseInterval : min(interval * 1.5, maxInterval)
    }

    mutating func reset() {
        interval = baseInterval
        last = .distantPast
    }
}
