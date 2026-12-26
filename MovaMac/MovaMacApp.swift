import SwiftUI

@main
struct MovaMacApp: App {
    @State private var session = MacSession()

    var body: some Scene {
        Window("Mova", id: "main") {
            MainView()
                .environment(session)
                .frame(minWidth: 940, minHeight: 680)
                .task {
                    FeedWindowController.shared.install(session: session)
                    FeedSelfTest.runIfRequested()
                    if Benchmark.runIfRequested(session: session) { return }
                    await session.bootstrap()
                    LayoutSnapshot.writeIfRequested(session: session)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 1180, height: 820)
        .commands {
            CommandMenu("Translation") {
                Button(session.phase == .live ? "Stop" : "Start") {
                    session.phase == .live ? session.stop() : session.start()
                }
                .keyboardShortcut("r", modifiers: .command)
                Button(session.isHeld ? "Resume translation" : "Hold translation") { session.setHeld(!session.isHeld) }
                    .disabled(session.phase != .live)
                Button("Rename AirPlay receiver…") { session.renamingReceiver = true }
                Divider()
                Toggle("Translate screen text", isOn: $session.translatesScreen)
                    .keyboardShortcut("1", modifiers: [.command, .option])
                Toggle("Translate speech", isOn: $session.translatesSpeech)
                    .keyboardShortcut("2", modifiers: [.command, .option])
                Button("Translate only one area…") { session.choosingArea = true }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(session.phase != .live || session.isFrozen)
                Button("Translate the whole screen") { session.setArea(nil) }
                    .disabled(session.area == nil)
                Button("Add to glossary…") { session.addToGlossary(in: .main) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Clear transcript") { session.clearHistory() }
                    .keyboardShortcut(.delete, modifiers: [.command, .shift])
                    .disabled(session.history.isEmpty)
                Divider()
                Toggle("Show translations over the iPhone", isOn: $session.showsOverlay)
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Toggle("Read new translations aloud", isOn: $session.readsAloud)
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                Toggle("Keep Mova above other windows", isOn: $session.keepsOnTop)
                    .keyboardShortcut("f", modifiers: [.command, .option])
                Divider()
                Button("Save translated screenshot…") { session.saveScreenshot() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(!session.canSaveScreenshot)
                Button("Copy history") { session.copyHistory() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(session.history.isEmpty)
                Button("Save history as text…") { session.saveHistory() }
                    .disabled(session.history.isEmpty)
            }
        }

        Settings {
            SettingsView()
                .environment(session)
        }

        Window("Subtitles", id: "subtitles") {
            SubtitleView()
                .environment(session)
        }
        .windowLevel(.floating)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 680, height: 150)
        .defaultPosition(.bottom)
    }
}

/// Lowercase wordmark with the seam cutting through the x-height, as on iPhone.
struct Wordmark: View {
    var size: CGFloat = 26
    /// The colour behind the wordmark, which the seam is cut in.
    var background: Color = Color(nsColor: .windowBackgroundColor)

    var body: some View {
        Text("mova")
            .font(.system(size: size, weight: .bold))
            .kerning(-size * 0.045)
            .overlay(alignment: .top) {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(background)
                        .frame(height: max(1, size * 0.06))
                        .offset(y: proxy.size.height * 0.58)
                }
                .allowsHitTesting(false)
            }
            .accessibilityLabel("Mova")
    }
}

/// A softly pulsing dot. Core Animation runs the pulse: as a SwiftUI animation it made SwiftUI lay
/// the window out again on every display refresh, which was a third of all the CPU Mova used.
struct LiveDot: View {
    var color: Color = .green
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PulsingDot(color: NSColor(color), pulses: !reduceMotion)
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}

private struct PulsingDot: NSViewRepresentable {
    var color: NSColor
    var pulses: Bool

    func makeNSView(context: Context) -> DotView { DotView() }

    func updateNSView(_ view: DotView, context: Context) {
        view.layer?.backgroundColor = color.cgColor
        view.pulses = pulses
    }

    final class DotView: NSView {
        var pulses = false { didSet { if pulses != oldValue { updatePulse() } } }

        init() {
            super.init(frame: .zero)
            wantsLayer = true
        }

        required init?(coder: NSCoder) { fatalError("Not used") }

        override func layout() {
            super.layout()
            layer?.cornerRadius = bounds.height / 2
        }

        // Core Animation drops animations when a layer leaves its window.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updatePulse()
        }

        private func updatePulse() {
            layer?.removeAnimation(forKey: "pulse")
            guard pulses, window != nil else { return }
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.35
            pulse.duration = 1
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            pulse.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 20, preferred: 15)
            layer?.add(pulse, forKey: "pulse")
        }
    }
}

/// `-MovaSnapshot <path>` writes a picture of the main window, for reviewing the layout without
/// screen recording access.
@MainActor
enum LayoutSnapshot {
    static func writeIfRequested(session: MacSession) {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "-MovaSnapshot"), index + 1 < arguments.count else { return }
        let content = MainView()
            .environment(session)
            .frame(width: 1180, height: 820)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.cgImage else { return }
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arguments[index + 1]))
    }
}
