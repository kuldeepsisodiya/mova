import Foundation
import Observation

/// The app's side of the iOS 26 broadcast path.
///
/// Mova is usually suspended while the user broadcasts another app, so the extension
/// does the capture, OCR and (when the language pair is installed) translation, and
/// leaves results in the App Group mailbox. Mova collects them whenever it runs:
/// immediately if it's alive, otherwise as soon as it returns to the foreground.
@MainActor
@Observable
final class BroadcastReceiver {
    private(set) var phase: BroadcastPhase = .idle
    /// A problem reported by the extension, in plain words.
    private(set) var message: String?

    /// False when the App Group can't be opened, for example in an unsigned build.
    var isAvailable: Bool { mailbox != nil }

    /// The system broadcast picker is the cross-app capture path only before iOS 27.
    /// On iOS 27 ScreenCaptureKit replaces it.
    static var isPreferredCapturePath: Bool {
        if #available(iOS 27, *) { return false }
        return true
    }

    @ObservationIgnored weak var coordinator: SessionCoordinator?
    @ObservationIgnored private let mailbox: BroadcastMailbox?
    @ObservationIgnored private var observer: DarwinObserver?
    @ObservationIgnored private var foregroundTimer: Timer?
    @ObservationIgnored private var settings: BroadcastSettings?
    @ObservationIgnored private var draining = false

    init(mailbox: BroadcastMailbox? = BroadcastMailbox.shared()) {
        self.mailbox = mailbox
    }

    func start() {
        guard mailbox != nil, observer == nil else { return }
        observer = DarwinObserver(names: [BroadcastShared.itemsChanged, BroadcastShared.statusChanged]) { [weak self] name in
            Task { @MainActor in
                guard let self else { return }
                if name == BroadcastShared.statusChanged { self.readStatus() } else { await self.drain() }
            }
        }
        readStatus()
    }

    /// Mirrors the parts of the preferences the extension needs.
    func publish(_ preferences: Preferences, inForeground: Bool) {
        guard let mailbox else { return }
        let policy = preferences.effectiveRetention
        let new = BroadcastSettings(
            sourceLanguage: preferences.sourceLanguage,
            targetLanguage: preferences.targetLanguage,
            framesPerSecond: preferences.captureFramesPerSecond,
            // Zero history keeps only the newest item. Unlimited policies still cap
            // waiting items at a day: the mailbox is a hand-off, not an archive.
            maxAge: policy == .zeroHistory ? nil : (policy.maxAge ?? 24 * 60 * 60),
            keepLatestOnly: policy == .zeroHistory,
            appInForeground: inForeground,
            updated: .now)
        settings = new
        try? mailbox.writeSettings(new)
        DarwinNotifier.post(BroadcastShared.settingsChanged)
    }

    /// While Mova is in front, the broadcast would capture Mova itself, so the extension
    /// pauses. The flag is refreshed every 10 seconds so a crash can't leave it stuck.
    func setForeground(_ foreground: Bool) {
        guard let coordinator else { return }
        publish(coordinator.preferences, inForeground: foreground)
        foregroundTimer?.invalidate()
        foregroundTimer = nil
        if foreground {
            foregroundTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let coordinator = self.coordinator else { return }
                    self.publish(coordinator.preferences, inForeground: true)
                    self.readStatus()
                }
            }
            readStatus()
            Task { await drain() }
        }
    }

    func readStatus() {
        let previous = phase
        let status = mailbox?.readStatus()
        phase = status?.effectivePhase() ?? .idle
        message = phase == .idle ? nil : status?.message
        if previous != .idle, phase == .idle {
            Task { await coordinator?.broadcastEnded() }
        }
    }

    func drain() async {
        guard let mailbox, let coordinator, !draining else { return }
        draining = true
        defer { draining = false }
        let items = mailbox.drain()
        guard !items.isEmpty else { return }
        await coordinator.receiveBroadcastItems(items)
    }

    /// Deletes anything still waiting in the mailbox.
    func wipe() {
        mailbox?.wipeItems()
    }
}
