import ActivityKit
import Foundation

/// Starts, updates and ends the session's Live Activity (Lock Screen and Dynamic Island).
///
/// iOS budgets Live Activity updates, so translations are coalesced: at most one update
/// every 2 seconds, always with the newest translation.
@MainActor
final class LiveActivityController {
    private var activity: Activity<MovaActivityAttributes>?
    private var pending: MovaActivityAttributes.ContentState?
    private var flushTask: Task<Void, Never>?
    private var lastSent = Date.distantPast
    private var count = 0
    private(set) var problem: String?

    static let minimumInterval: TimeInterval = 2

    var isRunning: Bool { activity != nil }

    func start(pairLabel: String) {
        guard activity == nil else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            problem = "Live Activities are off for Mova. Turn them on in Settings › Mova."
            return
        }
        count = 0
        let state = MovaActivityAttributes.ContentState(translation: "", original: "", isPaused: false, count: 0)
        do {
            activity = try Activity.request(
                attributes: MovaActivityAttributes(pairLabel: pairLabel, startedAt: .now),
                content: ActivityContent(state: state, staleDate: nil))
            problem = nil
        } catch {
            problem = "The Live Activity didn't start: \(error.localizedDescription)"
        }
    }

    /// In privacy mode the text never reaches the Lock Screen; only the count changes.
    func show(translation: String, original: String, hideText: Bool) {
        guard activity != nil else { return }
        count += 1
        pending = MovaActivityAttributes.ContentState(translation: hideText ? "" : translation,
                                                      original: hideText ? "" : original,
                                                      isPaused: false, count: count)
        schedule()
    }

    func setPaused(_ paused: Bool) {
        guard let activity else { return }
        var state = pending ?? activity.content.state
        state.isPaused = paused
        pending = state
        schedule()
    }

    func end() {
        flushTask?.cancel()
        flushTask = nil
        pending = nil
        guard let activity else { return }
        self.activity = nil
        // Activity isn't Sendable. It's only touched from the main actor, one call at a time.
        nonisolated(unsafe) let ending = activity
        Task { await ending.end(nil, dismissalPolicy: .immediate) }
    }

    private func schedule() {
        guard flushTask == nil else { return }
        let wait = max(0, Self.minimumInterval - Date().timeIntervalSince(lastSent))
        flushTask = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    private func flush() async {
        flushTask = nil
        guard let activity, let state = pending else { return }
        pending = nil
        lastSent = .now
        nonisolated(unsafe) let current = activity
        await current.update(ActivityContent(state: state, staleDate: nil))
    }
}
