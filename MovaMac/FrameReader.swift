import CoreVideo
import Foundation

/// Hands the newest picture of the iPhone's screen to the reading pipeline, a few times a second
/// and one at a time.
///
/// It offers the newest picture again even when no new one came: iPhones only send pictures while
/// something changes, so the one that matters is often the last before the screen goes still.
/// Looking at an unchanged picture costs about a millisecond (see `MacPipeline.read`).
nonisolated final class FrameReader: @unchecked Sendable {
    static let interval: Duration = .milliseconds(300)

    private let lock = NSLock()
    private var newest: PhoneFrame?
    private var task: Task<Void, Never>?

    var isReading: Bool { lock.withLock { task != nil } }

    func start(onFrame: @escaping @Sendable (PhoneFrame) async -> Void) {
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            while !Task.isCancelled {
                if let frame = self?.lock.withLock({ self?.newest }) { await onFrame(frame) }
                try? await Task.sleep(for: Self.interval)
            }
        }
        let previous = lock.withLock { () -> Task<Void, Never>? in
            defer { self.task = task }
            return self.task
        }
        previous?.cancel()
    }

    func offer(_ pixels: CVPixelBuffer) {
        lock.withLock { newest = PhoneFrame(pixels: pixels) }
    }

    func stop() {
        let previous = lock.withLock { () -> Task<Void, Never>? in
            defer { task = nil }
            return task
        }
        previous?.cancel()
    }

    /// Forgets the picture: the screen it came from is gone.
    func clear() {
        lock.withLock { newest = nil }
    }
}
