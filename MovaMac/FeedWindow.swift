import AppKit
import SwiftUI
import AVFoundation
import ScreenCaptureKit

/// The "Mova Feed" window that OBS captures: the iPhone (and, if you like, its translations),
/// with none of Mova's controls.
///
/// It exists for as long as Mova runs, so it is always in OBS's window list and the OBS source
/// keeps the same window across sessions.
///
/// It always sits just outside every display: macOS still counts it as on screen and keeps drawing
/// it, so ScreenCaptureKit (and so OBS) gets every frame, but it never covers anything on your
/// desktop. Hiding it with `orderOut` or minimizing it would stop the capture, so neither is used.
///
/// Combined (the default): it mirrors the preview in the main window, at the same size. It isn't
/// placed over or behind the preview: a second window trails the one being dragged, which shakes
/// the picture, and ScreenCaptureKit captures an attached window together with Mova's controls.
///
/// Separate: it's a fixed iPhone size. "Show Mova Feed" moves the same window onto the screen,
/// and closing it moves it back out.
///
/// The picture is the same decoded frame the main window shows, sent to a second display layer:
/// nothing is decoded or converted twice.
@MainActor
final class FeedWindowController: NSObject, NSWindowDelegate {
    static let shared = FeedWindowController()
    static let title = "Mova Feed"

    private var window: NSWindow?
    private weak var session: MacSession?
    private(set) var isShown = false
    /// The preview in the main window, for its size in the combined mode.
    weak var anchor: NSView?
    private var isCombined: Bool { session?.feedCombined ?? false }
    /// The iPhone picture in pixels, as it last arrived.
    private var pixelSize = CGSize(width: 1179, height: 2556)
    private var activity: NSObjectProtocol?

    /// Creates the feed window, off screen. Safe to call more than once.
    func install(session: MacSession) {
        self.session = session
        guard window == nil else { return }
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: pointSize(for: pixelSize, fitting: nil)),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.title = Self.title
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.delegate = self
        window.backgroundColor = .black
        window.contentView = NSHostingView(rootView: FeedView().environment(session))
        self.window = window
        FeedMirror.shared.isActive = true
        FeedMirror.shared.onSizeChange = { [weak self] size in
            Task { @MainActor in self?.pictureChanged(size) }
        }
        placeOffScreen()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(screensChanged),
                           name: NSApplication.didChangeScreenParametersNotification, object: nil)
        modeChanged()
    }

    // MARK: Combined with the main window

    /// The setting was switched, or Mova just opened.
    func modeChanged() {
        if isCombined, isShown { hide() }
        if isCombined { refresh() } else { placeOffScreen() }
    }

    /// Gives the feed the preview's size. While the main window is minimized or closed it keeps
    /// the size it had, so nothing changes in OBS.
    func refresh() {
        guard isCombined, !isShown, let window, let anchor, let main = anchor.window, main.isVisible, !main.isMiniaturized,
              anchor.bounds.width > 1, anchor.bounds.height > 1, window.frame.size != anchor.bounds.size else { return }
        window.resizeIncrements = NSSize(width: 1, height: 1) // follow the preview, not a fixed shape
        window.setFrame(CGRect(origin: parkingSpot, size: anchor.bounds.size), display: true)
    }

    /// Just past the right edge of the rightmost display, so nothing of it is visible.
    private var parkingSpot: CGPoint {
        let screens = NSScreen.screens.map(\.frame).reduce(CGRect.null) { $0.union($1) }
        return screens.isNull ? CGPoint(x: 10_000, y: 0) : CGPoint(x: screens.maxX + 400, y: screens.minY)
    }

    /// While Mova is translating, keep macOS from slowing it down (App Nap) when its own
    /// windows are hidden or minimized and only OBS is watching.
    func setLive(_ live: Bool) {
        if live, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled],
                                                             reason: "Mova Feed may be captured by OBS")
        } else if !live, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
        if !live { FeedMirror.shared.clear() }
    }

    func toggle() { isShown ? hide() : show() }

    /// Brings the feed window onto the screen, at a fixed iPhone size.
    func show() {
        guard let window else { return }
        isShown = true
        session?.feedOpen = true
        window.styleMask = [.titled, .closable]
        window.title = Self.title
        window.collectionBehavior = [.fullScreenNone, .managed]
        window.ignoresMouseEvents = false
        window.hasShadow = true
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        let screen = NSApp.mainWindow?.screen ?? NSScreen.main
        let content = pointSize(for: pixelSize, fitting: screen?.visibleFrame.size)
        window.contentAspectRatio = content
        var frame = window.frameRect(forContentRect: CGRect(origin: .zero, size: content))
        if let visible = screen?.visibleFrame {
            frame.origin = CGPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2)
        }
        window.setFrame(frame, display: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Moves the feed window back off the screen. OBS keeps capturing it.
    func hide() {
        isShown = false
        session?.feedOpen = false
        placeOffScreen()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }

    private func placeOffScreen() {
        guard let window else { return }
        window.styleMask = [.borderless]
        window.title = Self.title
        // On every Space, never in Mission Control or the window cycle, never clickable.
        window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenNone]
        window.ignoresMouseEvents = true
        window.hasShadow = false
        let content = pointSize(for: pixelSize, fitting: nil)
        window.contentAspectRatio = content
        window.setFrame(CGRect(origin: parkingSpot, size: content), display: true)
        window.orderFront(nil)
        if let main = NSApp.windows.first(where: { $0 !== window && $0.isVisible && $0.canBecomeMain }) {
            main.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func screensChanged() {
        if isShown { return }
        guard isCombined else { return placeOffScreen() }
        // Also sent when the Dock changes, as it does when Mova is minimized: keep the size.
        window?.setFrameOrigin(parkingSpot)
    }

    /// The iPhone turned, or a different iPhone connected: keep the window at its new shape.
    private func pictureChanged(_ size: CGSize) {
        session?.pictureSizeChanged(size)
        guard size.width > 0, size.height > 0, size != pixelSize else { return }
        pixelSize = size
        // The preview changes shape, and the feed with it.
        if isCombined, let main = anchor?.window, main.isVisible, !main.isMiniaturized { return }
        if isShown {
            guard let window else { return }
            let content = pointSize(for: size, fitting: window.screen?.visibleFrame.size)
            window.contentAspectRatio = content
            var frame = window.frameRect(forContentRect: CGRect(origin: .zero, size: content))
            frame.origin = CGPoint(x: window.frame.midX - frame.width / 2, y: window.frame.maxY - frame.height)
            window.setFrame(frame, display: true)
        } else {
            placeOffScreen()
        }
    }

    /// The iPhone's own size in points (its pixels at 3×, or 2× for older phones), shrunk evenly
    /// to fit the screen when shown there.
    private func pointSize(for pixels: CGSize, fitting available: CGSize?) -> CGSize {
        let scale: CGFloat = min(pixels.width, pixels.height) >= 1000 ? 3 : 2
        var size = CGSize(width: (pixels.width / scale).rounded(), height: (pixels.height / scale).rounded())
        if let available {
            let limit = CGSize(width: available.width - 80, height: available.height - 80)
            let shrink = min(1, limit.width / size.width, limit.height / size.height)
            size = CGSize(width: (size.width * shrink).rounded(), height: (size.height * shrink).rounded())
        }
        return size
    }
}

// MARK: Self-test

/// `-MovaFeedSelfTest <report.json>` checks the feed the way OBS sees it: whether ScreenCaptureKit
/// lists the off-screen "Mova Feed" window (with on-screen windows only, OBS's default), and
/// whether a capture of it delivers new frames while a moving test picture plays. Then quits.
@MainActor
enum FeedSelfTest {
    static func runIfRequested() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-MovaFeedSelfTest"), index + 1 < arguments.count else { return }
        let path = arguments[index + 1]
        Task { @MainActor in
            var report: [String: Any] = [:]
            let player = TestPattern()
            player.start()
            try? await Task.sleep(for: .seconds(1.5))
            report["hidden"] = await check()
            FeedWindowController.shared.show()
            try? await Task.sleep(for: .seconds(1))
            report["shown"] = await check()
            FeedWindowController.shared.hide()
            try? await Task.sleep(for: .seconds(1))
            report["hiddenAgain"] = await check()
            player.stop()
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: path))
            }
            NSApp.terminate(nil)
        }
    }

    /// Saves what these windows of Mova look like together on screen. Nothing else is in the picture.
    static func picture(of windows: [NSWindow], to url: URL) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let chosen = content.windows.filter { found in windows.contains { $0.windowNumber == Int(found.windowID) } }
            guard let display = content.displays.first, let first = chosen.first else { return }
            let area = chosen.dropFirst().reduce(first.frame) { $0.union($1.frame) }
            let config = SCStreamConfiguration()
            config.sourceRect = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            config.width = Int(area.width)
            config.height = Int(area.height)
            config.showsCursor = false
            // One window is captured the way OBS does it: that window, wherever it is.
            let filter = chosen.count == 1 ? SCContentFilter(desktopIndependentWindow: first) : SCContentFilter(display: display, including: chosen)
            if chosen.count == 1 { config.sourceRect = .zero }
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter,
                                                                   configuration: config)
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
        } catch { print("picture failed:", error.localizedDescription) }
    }

    static func check() async -> [String: Any] {
        var result: [String: Any] = [:]
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let pid = ProcessInfo.processInfo.processIdentifier
            let mine = content.windows.filter { $0.owningApplication?.processID == pid }
            result["myWindows"] = mine.map { "\($0.title ?? "<no title>") layer \($0.windowLayer) onScreen \($0.isOnScreen)" }
            guard let feed = mine.first(where: { $0.title == FeedWindowController.title }) else {
                result["listed"] = false
                return result
            }
            result["listed"] = true
            result["app"] = feed.owningApplication?.applicationName ?? ""
            result["frame"] = NSStringFromRect(feed.frame)
            let counter = FrameCounter()
            let config = SCStreamConfiguration()
            config.width = Int(feed.frame.width * 2)
            config.height = Int(feed.frame.height * 2)
            config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            config.showsCursor = false
            let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: feed), configuration: config, delegate: nil)
            try stream.addStreamOutput(counter, type: .screen, sampleHandlerQueue: counter.queue)
            try await stream.startCapture()
            try await Task.sleep(for: .seconds(3))
            try await stream.stopCapture()
            result["framesIn3s"] = counter.complete
            result["distinctPictures"] = counter.distinct
        } catch {
            result["error"] = error.localizedDescription
        }
        return result
    }
}

private nonisolated final class FrameCounter: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "app.mova.feed.selftest")
    private(set) var complete = 0
    private var seen = Set<UInt32>()
    var distinct: Int { seen.count }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pixels = sample.imageBuffer else { return }
        complete += 1
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return }
        let row = CVPixelBufferGetBytesPerRow(pixels)
        let center = base + row * (CVPixelBufferGetHeight(pixels) / 2) + 4 * (CVPixelBufferGetWidth(pixels) / 2)
        seen.insert(center.load(as: UInt32.self))
    }
}

/// A moving colour picture at iPhone size, played into the feed like a mirrored iPhone would be.
@MainActor
private final class TestPattern {
    private var timer: Timer?
    private var tick = 0

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.frame() }
        }
    }

    func stop() { timer?.invalidate() }

    private func frame() {
        tick += 1
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(nil, 1179, 2556, kCVPixelFormatType_32BGRA, attributes, &buffer)
        guard let buffer else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        let value = UInt8(tick * 8 % 256)
        memset(CVPixelBufferGetBaseAddress(buffer), Int32(value), CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        if let sample = PictureFrames.sampleBuffer(from: buffer) { FeedMirror.shared.enqueue(sample) }
    }
}
