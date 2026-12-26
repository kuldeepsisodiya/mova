import SwiftUI
import AVFoundation
import Translation

// MARK: Look

/// Mova's palette: the black and white of the mark, graphite in between, green for live and
/// amber for held. No other colours, so the iPhone's own picture is the colourful thing.
enum MovaColor {
    static let ink = Color.black
    static let paper = Color.white
    static let signal = Color(red: 0.20, green: 0.84, blue: 0.42)     // live: #33D66B
    static let hold = Color(red: 0.96, green: 0.70, blue: 0.16)       // held: #F5B329
    static let stage = Color(white: 0.055)
    static let panel = Color(white: 0.085)
}

/// A graphite surface with a soft light where the iPhone sits, so the device reads as an
/// object on a desk rather than a video in a box.
struct StageBackdrop: View {
    var glow: Bool

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.12), MovaColor.stage], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color.white.opacity(glow ? 0.09 : 0.06), .clear],
                           center: .center, startRadius: 30, endRadius: 560)
                .animation(.easeInOut(duration: 0.6), value: glow)
        }
        .ignoresSafeArea()
    }
}

// MARK: Window

/// One idea per place: the iPhone in the middle, one floating bar for everything you change
/// while using Mova, the live transcript on the right when you want it, and everything else in
/// Settings (⌘,).
struct MainView: View {
    @Environment(MacSession.self) private var session
    @AppStorage("mac.showsTranscript") private var showsTranscript = true

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                StageBackdrop(glow: session.phase == .live && !session.isHeld)
                    .ignoresSafeArea()
                PhoneStage()
                    .padding(.top, 44)
                    .padding(.bottom, 104)
                    .padding(.horizontal, 32)
                VStack {
                    StatusStrip()
                    Spacer()
                    ControlBar(showsTranscript: $showsTranscript)
                        .padding(.bottom, 24)
                }
                .padding(.horizontal, 20)
            }
            if showsTranscript {
                TranscriptPanel()
                    .frame(width: 320)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: showsTranscript)
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
        .sheet(isPresented: Binding(get: { session.renamingReceiver }, set: { session.renamingReceiver = $0 })) {
            AirPlayNameSheet().environment(session)
        }
        .glossarySheet(session, in: .main)
        .translationTask(session.downloadRequest) { translationSession in
            nonisolated(unsafe) let translationSession = translationSession
            do {
                try await translationSession.prepareTranslation()
                await session.downloadFinished(nil)
            } catch {
                await session.downloadFinished(error)
            }
        }
    }
}

// MARK: Top strip

/// Across the top, clear of the window buttons: the wordmark, what's happening, and the
/// three things you might want while live.
struct StatusStrip: View {
    @Environment(MacSession.self) private var session
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 10) {
            Spacer().frame(width: 64) // window buttons
            Wordmark(size: 19, background: MovaColor.stage)
                .foregroundStyle(.white)
            StatusPill()
            Spacer()
            if session.phase == .live {
                HStack(spacing: 0) {
                    HUDButton(systemImage: session.showsOverlay ? "text.bubble.fill" : "text.bubble",
                              help: session.showsOverlay ? "Hide translations on the iPhone (⇧⌘O)" : "Show translations on the iPhone (⇧⌘O)") {
                        session.showsOverlay.toggle()
                    }
                    HUDButton(systemImage: session.area == nil ? "viewfinder" : "viewfinder.circle.fill",
                              help: session.area == nil ? "Translate only one area (⇧⌘A)" : "Change the translated area (⇧⌘A)") {
                        session.choosingArea.toggle()
                    }
                    .disabled(session.isFrozen)
                    HUDButton(systemImage: "camera", help: "Save a translated screenshot (⇧⌘S)") { session.saveScreenshot() }
                        .disabled(!session.canSaveScreenshot)
                    if !session.feedCombined {
                        HUDButton(systemImage: "rectangle.on.rectangle", help: session.feedOpen ? "Hide the Mova Feed window (OBS keeps capturing it)" : "Show the Mova Feed window that OBS captures") { FeedWindowController.shared.toggle() }
                    }
                }
                .padding(.horizontal, 4)
                .frame(height: 30)
                .glassEffect(.regular, in: .capsule)
            }
        }
        .frame(height: 30)
        .padding(.top, 9)
        .foregroundStyle(.white)
    }
}

struct StatusPill: View {
    @Environment(MacSession.self) private var session

    var body: some View {
        let content: (String, Color?)? = switch session.phase {
        case .live where session.isHeld: ("Held", MovaColor.hold)
        case .live: (session.mirroringFrom.map { "Translating \($0)" } ?? "Translating", MovaColor.signal)
        case .starting: ("Starting", nil)
        case .failed: ("Stopped", .orange)
        case .idle: nil
        }
        if let (text, color) = content {
            HStack(spacing: 6) {
                if let color {
                    if session.phase == .live && !session.isHeld { LiveDot(color: color) }
                    else { Circle().fill(color).frame(width: 8, height: 8) }
                } else {
                    ProgressView().controlSize(.mini)
                }
                Text(text).lineLimit(1)
            }
            .font(.callout.weight(.medium))
            .padding(.horizontal, 11)
            .frame(height: 26)
            .glassEffect(.regular, in: .capsule)
        }
    }
}

// MARK: Control bar

/// Everything you change while using Mova, in one floating bar.
struct ControlBar: View {
    @Environment(MacSession.self) private var session
    @Binding var showsTranscript: Bool

    var body: some View {
        let live = session.phase == .live || session.phase == .starting
        Group {
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    SourceMenu()
                    BarDivider()
                    LanguagePair()
                }
                .padding(.horizontal, 10)
                .frame(height: 48)
                .glassEffect(.regular, in: .capsule)

                Button {
                    live ? session.stop() : session.start()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: live ? "stop.fill" : "play.fill")
                            .font(.system(size: 13, weight: .bold))
                        Text(live ? "Stop" : "Start")
                            .font(.system(size: 16, weight: .bold))
                    }
                    .fixedSize()
                    .foregroundStyle(live ? Color.white : Color.black)
                    .padding(.horizontal, 26)
                    .frame(height: 48)
                    .background(live ? Color(red: 0.92, green: 0.23, blue: 0.21) : Color.white, in: .capsule)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                    .contentShape(.capsule)
                }
                .buttonStyle(PressableStyle())
                .layoutPriority(2)
                .disabled(!live && session.selectedDeviceID == nil)
                .keyboardShortcut(.return, modifiers: .command)
                .help(live ? "Stop translating (⌘↩)" : "Start translating (⌘↩)")

                HStack(spacing: 2) {
                    if session.phase == .live {
                        BarIcon(systemImage: session.isHeld ? "play.fill" : "pause.fill",
                                help: session.isHeld ? "Resume translating (⇧⌘T)" : "Hold: keep showing the iPhone without translating (⇧⌘T)",
                                tint: session.isHeld ? MovaColor.hold : nil) {
                            session.setHeld(!session.isHeld)
                        }
                        .keyboardShortcut("t", modifiers: [.command, .shift])
                        BarIcon(systemImage: "snowflake",
                                help: session.isFrozen ? "Unfreeze: back to the live iPhone (⇧⌘F)" : "Freeze this frame to read and zoom its translations (⇧⌘F)",
                                tint: session.isFrozen ? MovaColor.hold : nil) {
                            session.setFrozen(!session.isFrozen)
                        }
                        .keyboardShortcut("f", modifiers: [.command, .shift])
                        .disabled(!session.isFrozen && !session.canFreeze)
                    }
                    BarIcon(systemImage: "captions.bubble", help: showsTranscript ? "Hide transcript" : "Show transcript",
                            tint: showsTranscript ? .white : nil) {
                        showsTranscript.toggle()
                    }
                    SettingsLink {
                        Image(systemName: "gearshape")
                            .font(.system(size: 15, weight: .medium))
                            .frame(width: 40, height: 40)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .help("Settings (⌘,)")
                    .accessibilityLabel("Settings")
                }
                .padding(.horizontal, 4)
                .frame(height: 48)
                .glassEffect(.regular, in: .capsule)
            }
        }
        .foregroundStyle(.white)
    }
}

/// Shrinks a little while pressed, so a click is felt.
struct PressableStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

struct BarDivider: View {
    var body: some View {
        Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 22).padding(.horizontal, 4)
    }
}

struct BarIcon: View {
    var systemImage: String
    var help: String
    var tint: Color?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint ?? .white.opacity(0.75))
                .frame(width: 40, height: 40)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The source as an icon and a short name; the menu lists every way to show the iPhone.
struct SourceMenu: View {
    @Environment(MacSession.self) private var session

    var body: some View {
        Menu {
            ForEach(session.devices) { device in
                Button {
                    session.selectedDeviceID = device.id
                } label: {
                    if device.id == session.selectedDeviceID {
                        Label(device.name, systemImage: "checkmark")
                    } else {
                        Text(device.name)
                    }
                }
            }
            // A plugged-in iPhone is listed by name above; without one the cable can still be chosen.
            if !session.devices.contains(where: { !$0.isAirPlay }) {
                Button {
                    session.chooseCable()
                } label: {
                    if session.selectedDeviceID == nil {
                        Label("USB cable", systemImage: "checkmark")
                    } else {
                        Text("USB cable")
                    }
                }
            }
            Divider()
            Button("Rename AirPlay receiver…", systemImage: "pencil") { session.renamingReceiver = true }
            Button("Look for the iPhone again") { session.refreshDevices() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: session.selectedDevice?.isAirPlay == true ? "airplayvideo" : "cable.connector")
                Text(shortName)
                    .lineLimit(1)
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 8)
            .frame(height: 36)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(session.phase == .live || session.phase == .starting)
        .help("Where Mova gets the iPhone's screen: \(session.selectedDevice?.name ?? "none")")
    }

    private var shortName: String {
        switch session.selectedDeviceID {
        case CaptureDeviceOption.movaAirPlay.id: "AirPlay"
        case CaptureDeviceOption.airPlay.id: "Mac AirPlay"
        case nil: "USB"
        default: "USB"
        }
    }
}

/// "Chinese (Traditional) → English": each side is a menu; the arrow swaps them.
struct LanguagePair: View {
    @Environment(MacSession.self) private var session

    var body: some View {
        HStack(spacing: 2) {
            LanguageButton(title: session.sourceCode.map(MacSession.name(for:)) ?? "Detect", help: "The language on the iPhone's screen") {
                Button("Detect language") { session.sourceCode = nil }
                Divider()
                ForEach(session.languages) { language in
                    Button(language.name) { session.sourceCode = language.code }
                }
            }
            Button {
                session.swapLanguages()
            } label: {
                Image(systemName: "arrow.right")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 26, height: 30)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.6))
            .disabled(session.sourceCode == nil)
            .help(session.sourceCode == nil ? "Translating into the language on the right" : "Swap languages")
            .accessibilityLabel("Swap languages")
            LanguageButton(title: MacSession.name(for: session.targetCode), help: "The language Mova translates into") {
                ForEach(session.languages) { language in
                    Button(language.name) { session.targetCode = language.code }
                }
            }
        }
    }
}

struct LanguageButton<Items: View>: View {
    var title: String
    var help: String
    @ViewBuilder var items: Items

    var body: some View {
        Menu {
            items
        } label: {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 170)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 8)
                .frame(height: 36)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(help)
    }
}

// MARK: Stage

/// The iPhone, drawn as a device: its screen at the real aspect ratio, rounded like the
/// hardware, with each translation laid over the text it replaces.
struct PhoneStage: View {
    @Environment(MacSession.self) private var session

    static func corner(_ screen: CGSize) -> CGFloat { min(screen.width, screen.height) * 0.11 }

    var body: some View {
        GeometryReader { proxy in
            // A frozen picture keeps its own shape, even if the iPhone is turned meanwhile.
            let aspect = session.frozenImage.map { CGSize(width: $0.width, height: $0.height) }
                ?? session.frameSize ?? CGSize(width: 1179, height: 2556)
            let screen = AVMakeRect(aspectRatio: aspect, insideRect: CGRect(origin: .zero, size: proxy.size))
            let corner = Self.corner(screen.size)
            let live = session.phase == .live || session.phase == .starting

            ZStack(alignment: .topLeading) {
                Group {
                    if live {
                        ZStack(alignment: .topLeading) {
                            Color.black
                            if session.usingReceiver {
                                LayerPreview(layer: session.receiver.displayLayer)
                            } else if session.usingAirPlay {
                                LayerPreview(layer: session.airPlay.displayLayer)
                            } else {
                                LayerPreview(layer: session.capture.displayLayer)
                            }
                            if session.phase == .live && !session.isFrozen {
                                if session.choosingArea {
                                    AreaPicker(size: screen.size)
                                } else if let area = session.area {
                                    AreaOutline(area: area, size: screen.size)
                                }
                            }
                            // On top of the live picture, which stays in place for unfreezing.
                            if let frozen = session.frozenImage {
                                FrozenFrame(image: frozen, size: screen.size)
                            }
                            if session.showsOverlay && !session.isFrozen {
                                let local = CGRect(origin: .zero, size: screen.size)
                                ForEach(session.overlays) { overlay in
                                    if let text = overlay.translated {
                                        TranslatedChip(text: text, box: overlay.box, in: local)
                                    }
                                }
                            }
                            if session.usingReceiver && !session.receiverMirroring && !session.isFrozen {
                                PhonePrompt(systemImage: "airplayvideo",
                                            title: "Mirror to \u{201C}\(session.receiverName)\u{201D}",
                                            detail: "On the iPhone: Control Center › Screen Mirroring › \(session.receiverName).")
                            }
                            if session.phase == .starting {
                                ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                    } else {
                        ConnectGuide()
                    }
                }
                .frame(width: screen.width, height: screen.height)
                .clipShape(.rect(cornerRadius: corner, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(Color.white.opacity(live ? 0.16 : 0.1), lineWidth: 1.5)
                )
                .background(
                    RoundedRectangle(cornerRadius: corner + 7, style: .continuous)
                        .fill(Color(white: 0.09))
                        .padding(-7)
                        .shadow(color: .black.opacity(0.6), radius: 30, y: 18)
                )
                .background {
                    if session.feedCombined { FeedAnchor() }
                }
                .offset(x: screen.minX, y: screen.minY)
            }
        }
    }
}

/// Inside the iPhone outline when nothing is showing yet: how to connect, one step at a time.
struct ConnectGuide: View {
    @Environment(MacSession.self) private var session

    var body: some View {
        let cable = session.devices.first { !$0.isAirPlay }
        let airPlay = session.selectedDevice?.isAirPlay == true
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: airPlay ? "airplayvideo" : "cable.connector")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.white.opacity(0.85))
                .contentTransition(.symbolEffect(.replace))
            Text(airPlay ? "Mirror your iPhone" : (cable == nil ? "Plug in your iPhone" : "iPhone connected"))
                .font(.system(size: 22, weight: .bold))
            Picker("Connection", selection: Binding(
                get: { airPlay ? "air" : "usb" },
                set: { choice in
                    if choice == "air" { session.selectedDeviceID = CaptureDeviceOption.movaAirPlay.id }
                    else { session.chooseCable() }
                })) {
                Text("AirPlay").tag("air")
                Text("USB cable").tag("usb")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 200)

            Text(airPlay
                 ? "On the iPhone, open Control Center, tap Screen Mirroring and choose this name. Mova starts by itself."
                 : (cable == nil ? "Connect it to this Mac with a cable, unlock it and tap Trust." : "\(cable!.name) is connected. Choose Start."))
                .font(.callout)
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 26)

            if airPlay {
                AirPlayNameEditor()
            }

            if case .failed(let message) = session.phase {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 22)
            }
            Spacer()
            Text(airPlay ? (session.receiverProblem == nil ? "Ready on your Wi-Fi" : "AirPlay isn't available") : (cable == nil ? "Waiting for the cable" : "Ready"))
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.45))
                .padding(.bottom, 24)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.05))
    }
}

/// The AirPlay name as the iPhone lists it, with a pencil to change it in place.
struct AirPlayNameEditor: View {
    @Environment(MacSession.self) private var session
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing {
                HStack(spacing: 8) {
                    TextField("AirPlay name", text: $draft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14, weight: .medium))
                        .focused($focused)
                        .onSubmit(save)
                        .onExitCommand { editing = false }
                        .frame(width: 200)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(Color.white.opacity(0.1), in: .capsule)
                    Button("Save", action: save)
                        .buttonStyle(PressableStyle())
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(Color.white, in: .capsule)
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                Button {
                    draft = session.receiverName
                    editing = true
                    focused = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "airplayvideo")
                        Text(session.receiverName)
                            .lineLimit(1)
                        Image(systemName: "pencil")
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .font(.system(size: 14, weight: .medium))
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Color.white.opacity(0.08), in: .capsule)
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .help("Change the name the iPhone shows under Screen Mirroring")
                .accessibilityLabel("AirPlay name: \(session.receiverName). Rename")
            }
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused && editing { save() }
        }
    }

    private func save() {
        guard editing else { return }
        editing = false
        session.renameReceiver(draft)
    }
}

/// "Rename AirPlay receiver…" from the source menu or the Translation menu.
struct AirPlayNameSheet: View {
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename AirPlay receiver")
                .font(.headline)
            Text("This is the name the iPhone shows under Control Center › Screen Mirroring.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("AirPlay name", text: $draft)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            HStack {
                Button("Use default") { draft = session.defaultReceiverName }
                    .disabled(draft == session.defaultReceiverName)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if session.phase == .live && session.usingReceiver {
                Text("Renaming stops the current mirroring. Choose the new name on the iPhone afterwards.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { draft = session.receiverName }
    }

    private func save() {
        session.renameReceiver(draft)
        dismiss()
    }
}

struct PhonePrompt: View {
    var systemImage: String
    var title: String
    var detail: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage).font(.system(size: 36, weight: .light))
            Text(title).font(.system(size: 19, weight: .bold)).multilineTextAlignment(.center)
            Text(detail).font(.callout).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
        }
        .foregroundStyle(.white)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.05))
    }
}

// MARK: Transcript

/// The live transcript: every translation as it happens, newest at the top.
/// An on/off chip for one kind of translation, in the transcript panel.
struct TranslateSwitch: View {
    let title: String
    let systemImage: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Label(title, systemImage: isOn ? systemImage : "\(systemImage == "waveform" ? "waveform.slash" : "eye.slash")")
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .foregroundStyle(isOn ? Color.black : Color.secondary)
                .background(isOn ? Color.white : Color.white.opacity(0.07), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .help(isOn ? "Stop translating \(title.lowercased())" : "Translate \(title.lowercased())")
        .accessibilityLabel("Translate \(title.lowercased())")
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

struct TranscriptPanel: View {
    @Environment(MacSession.self) private var session

    var body: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Transcript")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button {
                    session.clearHistory()
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(session.history.isEmpty ? .tertiary : .secondary)
                .disabled(session.history.isEmpty)
                .help("Clear transcript")
                .accessibilityLabel("Clear transcript")
                Menu {
                    Button("Copy all", systemImage: "doc.on.doc") { session.copyHistory() }
                    Button("Save as text…", systemImage: "square.and.arrow.down") { session.saveHistory() }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 28, height: 28)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(session.history.isEmpty)
                .accessibilityLabel("Transcript actions")
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 8)

            HStack(spacing: 6) {
                TranslateSwitch(title: "Screen", systemImage: "text.viewfinder", isOn: $session.translatesScreen)
                TranslateSwitch(title: "Speech", systemImage: "waveform", isOn: $session.translatesSpeech)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            if let problem = session.speechProblem, session.translatesSpeech {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 8)
            }

            if let pair = session.missingPair {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(pair.target.displayName) needs a download to translate from \(pair.source.displayName).")
                        .font(.callout)
                    Button("Download") { session.requestDownload() }
                        .buttonStyle(.borderedProminent)
                        .tint(.white)
                        .foregroundStyle(.black)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 12))
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            } else if let message = session.unsupportedMessage ?? session.downloadError {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 8)
            }

            if let line = session.liveSpeech {
                LiveSpeechCard(line: line)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            } else if session.isListening && session.history.isEmpty {
                Label("Listening to the iPhone", systemImage: "waveform")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 8)
            }

            if session.history.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "captions.bubble")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("Translations show up here as they happen.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(session.history.prefix(200).enumerated()), id: \.element.id) { index, entry in
                            TranscriptRow(entry: entry, isNewest: index == 0)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                }
            }

            if session.phase == .live && !session.isHeld {
                HStack(spacing: 16) {
                    if let lag = session.pictureLag { Stat(value: "\(Int(lag * 1000)) ms", label: "Picture") }
                    Stat(value: session.latency.map { "\(Int($0 * 1000)) ms" } ?? "–", label: "Read")
                    Stat(value: session.translationLatency.map { String(format: "%.1f s", $0) } ?? "–", label: "Translated")
                    Stat(value: "\(session.pendingTranslations)", label: "Waiting")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
            }
        }
        .padding(.top, 34) // clear of the title bar
        .foregroundStyle(.white)
        .background(MovaColor.panel)
        .overlay(alignment: .leading) { Rectangle().fill(.white.opacity(0.08)).frame(width: 1) }
    }
}

/// The sentence being spoken right now, translated as it's heard.
struct LiveSpeechCard: View {
    var line: SpeechLine

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                LiveDot(color: MovaColor.signal)
                Text("Speaking")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(MovaColor.signal)
            Text(line.translated ?? "…")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
            Text(line.original)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(3)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.1), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(MovaColor.signal.opacity(0.35)))
        .accessibilityElement(children: .combine)
    }
}

struct TranscriptRow: View {
    @Environment(MacSession.self) private var session
    var entry: HistoryEntry
    var isNewest: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if entry.isSpeech {
                Label("Heard", systemImage: "waveform")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.5))
            }
            Text(entry.translated)
                .font(.system(size: isNewest ? 16 : 14, weight: isNewest ? .semibold : .regular))
                .foregroundStyle(.white.opacity(isNewest ? 1 : 0.88))
                .textSelection(.enabled)
            Text(entry.original)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(isNewest ? 0.08 : 0.03), in: .rect(cornerRadius: 12))
        .contextMenu {
            Button("Copy translation") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.translated, forType: .string)
            }
            Button("Copy original") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.original, forType: .string)
            }
            Divider()
            Button("Add to glossary…") { session.addToGlossary(original: entry.original, in: .main) }
        }
    }
}

// MARK: Settings window

/// Mova › Settings (⌘,): set once, then forget.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            GlossarySettings()
                .tabItem { Label("Glossary", systemImage: "character.book.closed") }
            Form { OBSSettings() }
                .formStyle(.grouped)
                .tabItem { Label("Streaming", systemImage: "dot.radiowaves.left.and.right") }
        }
        .frame(width: 520, height: 560)
    }
}

struct GeneralSettings: View {
    @Environment(MacSession.self) private var session
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var session = session
        Form {
            Section {
                ReceiverNameField()
            } header: {
                Text("AirPlay to Mova")
            } footer: {
                Group {
                    if let problem = session.receiverProblem {
                        Text(problem).foregroundStyle(.red)
                    } else if let phone = session.mirroringFrom {
                        Text("\(phone) is mirroring to Mova.")
                    } else {
                        Text("The name your iPhone shows under Screen Mirroring.")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Section("While translating") {
                Toggle("Show translations on the iPhone", isOn: $session.showsOverlay)
                Toggle("Translate text on the iPhone's screen", isOn: $session.translatesScreen)
                Toggle(isOn: $session.translatesSpeech) {
                    Text("Translate speech in the iPhone's sound")
                    Text(session.speechProblem ?? "Uses the iPhone's language, or the one Mova finds on screen when that's Detect")
                }
                Toggle("Read new translations aloud", isOn: $session.readsAloud)
                Toggle(isOn: $session.startsWithCable) {
                    Text("Start when an iPhone is plugged in")
                    Text("Also when Mova opens with one connected")
                }
                Toggle(isOn: $session.keepsOnTop) {
                    Text("Keep Mova in front")
                    Text("Stays above a game in another window")
                }
                SoundRow()
            }
            Section("Windows") {
                Button("Open subtitle window") { openWindow(id: "subtitles") }
                Toggle(isOn: $session.feedCombined) {
                    Text("Mova Feed matches the preview")
                    Text(session.feedCombined
                         ? "OBS gets the same picture as the preview, without Mova's controls. Resizing Mova resizes it in OBS."
                         : "The feed is a separate hidden window that always stays iPhone size in OBS.")
                }
                if !session.feedCombined {
                    Button(session.feedOpen ? "Hide Mova Feed window" : "Show Mova Feed window") { FeedWindowController.shared.toggle() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// A translation placed over its source block. Sized to the block and shrinks to fit.
struct TranslatedChip: View {
    var text: String
    var box: TextBox
    var rect: CGRect
    var fontSize: CGFloat = 15

    init(text: String, box: TextBox, in video: CGRect, fontSize: CGFloat = 15) {
        self.text = text
        self.box = box
        self.fontSize = fontSize
        rect = CGRect(x: video.minX + box.x * video.width,
                      y: video.minY + box.y * video.height,
                      width: max(box.width * video.width, 24),
                      height: max(box.height * video.height, 14))
    }

    var body: some View {
        Text(text)
            .font(.system(size: fontSize, weight: .medium))
            .minimumScaleFactor(0.35)
            .foregroundStyle(.black)
            .padding(.horizontal, 4)
            .frame(width: rect.width + 8, height: rect.height + 4, alignment: .leading)
            .background(.white.opacity(0.95), in: .rect(cornerRadius: 4))
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            .position(x: rect.midX, y: rect.midY)
            .help(text)
    }
}

struct HUDButton: View {
    var systemImage: String
    var help: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 26)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

struct Stat: View {
    var value: String
    var label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
            Text(label)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.6))
        }
        .accessibilityElement(children: .combine)
    }
}

/// A frozen frame with its translations. Pinch or use the buttons to zoom (up to 6×), drag to
/// move around, double-click to zoom in on a spot or back out. The picture and the text are laid
/// out at the zoomed size, so both stay sharp.
struct FrozenFrame: View {
    @Environment(MacSession.self) private var session
    let image: CGImage
    let size: CGSize

    @State private var zoom: CGFloat = 1
    @State private var startZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var startPan: CGSize = .zero
    static let maxZoom: CGFloat = 6

    var body: some View {
        let scaled = CGSize(width: size.width * zoom, height: size.height * zoom)
        ZStack(alignment: .topLeading) {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: scaled.width, height: scaled.height)
            if session.showsOverlay {
                let local = CGRect(origin: .zero, size: scaled)
                ForEach(session.overlays) { overlay in
                    if let text = overlay.translated {
                        TranslatedChip(text: text, box: overlay.box, in: local, fontSize: min(15 * zoom, 44))
                    }
                }
            }
        }
        .frame(width: scaled.width, height: scaled.height, alignment: .topLeading)
        .offset(x: (size.width - scaled.width) / 2 + pan.width, y: (size.height - scaled.height) / 2 + pan.height)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .contentShape(.rect)
        .gesture(
            MagnifyGesture()
                .onChanged { value in
                    let next = clampZoom(startZoom * value.magnification)
                    pan = clampPan(CGSize(width: startPan.width * next / startZoom, height: startPan.height * next / startZoom), zoom: next)
                    zoom = next
                }
                .onEnded { _ in startZoom = zoom; startPan = pan }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 3)
                .onChanged { value in
                    pan = clampPan(CGSize(width: startPan.width + value.translation.width,
                                          height: startPan.height + value.translation.height), zoom: zoom)
                }
                .onEnded { _ in startPan = pan }
        )
        .onTapGesture(count: 2, coordinateSpace: .local) { point in
            withAnimation(.snappy(duration: 0.25)) {
                if zoom > 1.05 { set(zoom: 1, pan: .zero) } else { zoomIn(on: point, to: 2.5) }
            }
        }
        .overlay(alignment: .top) {
            Label("Frozen", systemImage: "snowflake")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .glassEffect(.regular, in: .capsule)
                .padding(.top, 14)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 0) {
                HUDButton(systemImage: "minus.magnifyingglass", help: "Zoom out (⌘-)") { step(1 / 1.5) }
                    .keyboardShortcut("-", modifiers: .command)
                Text("\(Int((zoom * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 44)
                HUDButton(systemImage: "plus.magnifyingglass", help: "Zoom in (⌘+)") { step(1.5) }
                    .keyboardShortcut("=", modifiers: .command)
                HUDButton(systemImage: "arrow.down.right.and.arrow.up.left", help: "Fit (⌘0)") {
                    withAnimation(.snappy(duration: 0.25)) { set(zoom: 1, pan: .zero) }
                }
                .keyboardShortcut("0", modifiers: .command)
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .glassEffect(.regular, in: .capsule)
            .padding(.bottom, 16)
        }
        .onChange(of: image) { set(zoom: 1, pan: .zero) }
    }

    private func clampZoom(_ value: CGFloat) -> CGFloat { min(max(value, 1), Self.maxZoom) }

    /// Keeps the picture covering the frame: no empty space past its edges.
    private func clampPan(_ value: CGSize, zoom: CGFloat) -> CGSize {
        let limitX = size.width * (zoom - 1) / 2, limitY = size.height * (zoom - 1) / 2
        return CGSize(width: min(max(value.width, -limitX), limitX), height: min(max(value.height, -limitY), limitY))
    }

    private func set(zoom next: CGFloat, pan nextPan: CGSize) {
        zoom = clampZoom(next)
        pan = clampPan(nextPan, zoom: zoom)
        startZoom = zoom
        startPan = pan
    }

    /// Zooms around the middle of what's showing.
    private func step(_ factor: CGFloat) {
        let next = clampZoom(zoom * factor)
        withAnimation(.snappy(duration: 0.2)) {
            set(zoom: next, pan: CGSize(width: pan.width * next / zoom, height: pan.height * next / zoom))
        }
    }

    /// Brings the clicked point to the middle at the new zoom.
    private func zoomIn(on point: CGPoint, to next: CGFloat) {
        // The point in the unzoomed picture, measured from its centre.
        let x = (point.x - size.width / 2 - pan.width) / zoom
        let y = (point.y - size.height / 2 - pan.height) / zoom
        set(zoom: next, pan: CGSize(width: -x * next, height: -y * next))
    }
}

/// Hosts a layer that's fed elsewhere (the iPhone's frames).
struct LayerPreview: NSViewRepresentable {
    let layer: CALayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer = layer
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

// MARK: Settings panel

/// The name Mova's AirPlay receiver shows on the iPhone. Saved when you press Return.
struct ReceiverNameField: View {
    @Environment(MacSession.self) private var session
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            field
            if session.receiverName != session.defaultReceiverName {
                Button("Use default") { session.renameReceiver(session.defaultReceiverName) }
                    .help("Go back to \u{201C}\(session.defaultReceiverName)\u{201D}")
            }
        }
    }

    private var field: some View {
        TextField("Name on iPhone", text: $draft)
            .focused($focused)
            .onSubmit { session.renameReceiver(draft) }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { session.renameReceiver(draft) }
            }
            .onAppear { draft = session.receiverName }
            .onChange(of: session.receiverName) { _, name in draft = name }
    }
}

struct SoundRow: View {
    @Environment(MacSession.self) private var session

    var body: some View {
        @Bindable var session = session
        let systemAirPlay = session.selectedDeviceID == CaptureDeviceOption.airPlay.id
        LabeledContent("iPhone sound") {
            HStack(spacing: 6) {
                Button {
                    session.volume = session.volume > 0 ? 0 : 1
                } label: {
                    Image(systemName: session.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 18)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(session.volume == 0 ? "Unmute iPhone sound" : "Mute iPhone sound")
                Slider(value: $session.volume, in: 0...1) { Text("iPhone sound") }
                    .labelsHidden()
                    .frame(maxWidth: 140)
            }
        }
        .disabled(systemAirPlay)
        .help(systemAirPlay ? "The Mac's AirPlay Receiver plays the sound itself. Use the Mac's volume." : "")
        if session.soundBlocked && session.selectedDeviceID != CaptureDeviceOption.movaAirPlay.id && !systemAirPlay {
            Text("To hear your iPhone over the cable, allow Mova in System Settings › Privacy & Security › Microphone.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Everything a streamer needs for OBS, in one place.
struct OBSSettings: View {
    @Environment(MacSession.self) private var session
    @Environment(\.openWindow) private var openWindow
    @State private var copied = false
    @State private var copiedFeed = false

    var body: some View {
        @Bindable var session = session
        Section {
            Toggle(isOn: $session.obsEnabled) {
                Text("Subtitles for OBS")
                Text("A Browser Source with a clear background")
            }
            if session.obsEnabled, let problem = session.obsProblem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
            if session.obsEnabled {
                Picker("Style", selection: $session.obsStyle) {
                    Text("Bar").tag("bar")
                    Text("Outline").tag("outline")
                    Text("Box").tag("box")
                }
                .pickerStyle(.segmented)
                LabeledContent("Text size") {
                    HStack {
                        Slider(value: $session.obsSize, in: 24...96, step: 2) { Text("Text size") }
                            .labelsHidden()
                            .frame(maxWidth: 120)
                        Text("\(Int(session.obsSize))")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 26, alignment: .trailing)
                    }
                }
                Toggle("Show the original text too", isOn: $session.obsShowsOriginal)
                LabeledContent("Address") {
                    HStack(spacing: 6) {
                        Text(session.obsURL)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .foregroundStyle(.secondary)
                        Button(copied ? "Copied" : "Copy") {
                            session.copyOBSURL()
                            copied = true
                            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                        }
                    }
                }
                LabeledContent("iPhone feed") {
                    HStack(spacing: 6) {
                        Text(OBSOverlayServer.pageURL + "feed")
                            .font(.caption)
                            .lineLimit(1)
                            .textSelection(.enabled)
                            .foregroundStyle(.secondary)
                        Button(copiedFeed ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(OBSOverlayServer.pageURL + "feed", forType: .string)
                            copiedFeed = true
                            Task { try? await Task.sleep(for: .seconds(1.5)); copiedFeed = false }
                        }
                    }
                }
                Button("Preview in browser", systemImage: "eye") {
                    if let url = URL(string: session.obsURL + "&demo=1") { NSWorkspace.shared.open(url) }
                }
            }
            if !session.feedCombined {
                Button(session.feedOpen ? "Hide Mova Feed window" : "Show Mova Feed window", systemImage: "rectangle.on.rectangle") { FeedWindowController.shared.toggle() }
            }
        } header: {
            Text("Streaming with OBS")
        } footer: {
            Text("Subtitles: in OBS add a Browser source, paste the address and set it to your canvas size. Add &demo=1 to see a sample line while you place it.\n\niPhone with translations, no window needed: add another Browser source with the iPhone feed address. Add ?bg=green for a green screen or ?translations=0 for the picture alone. Mova keeps showing everything in its own window.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct HistorySection: View {
    @Environment(MacSession.self) private var session

    var body: some View {
        Section {
            if session.history.isEmpty {
                Text("New text on the iPhone's screen shows up here, newest first.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(session.history.prefix(150)) { entry in
                    HistoryRow(entry: entry)
                }
            }
        } header: {
            HStack {
                Text("History")
                Spacer()
                Menu {
                    Button("Copy all", systemImage: "doc.on.doc") { session.copyHistory() }
                    Button("Save as text…", systemImage: "square.and.arrow.down") { session.saveHistory() }
                    Divider()
                    Button("Clear", systemImage: "trash", role: .destructive) { session.clearHistory() }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(session.history.isEmpty)
                .accessibilityLabel("History actions")
            }
        } footer: {
            Text("Kept for 15 minutes in memory, then deleted.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct HistoryRow: View {
    var entry: HistoryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(entry.translated)
                .textSelection(.enabled)
            Text(entry.original)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Copy translation") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.translated, forType: .string)
            }
            Button("Copy original") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.original, forType: .string)
            }
        }
    }
}

// MARK: Feed and subtitles

/// The clean feed for OBS: the iPhone and its translations, nothing else, at the iPhone's own
/// shape. Lives in `FeedWindowController`'s window. Right-click for the background.
struct FeedView: View {
    @Environment(MacSession.self) private var session

    var body: some View {
        @Bindable var session = session
        ZStack {
            background
            GeometryReader { proxy in
                let aspect = session.frameSize ?? CGSize(width: 1179, height: 2556)
                let screen = AVMakeRect(aspectRatio: aspect, insideRect: CGRect(origin: .zero, size: proxy.size))
                ZStack(alignment: .topLeading) {
                    LayerPreview(layer: FeedMirror.shared.displayLayer)
                    if session.showsOverlay {
                        let local = CGRect(origin: .zero, size: screen.size)
                        ForEach(session.overlays) { overlay in
                            if let text = overlay.translated {
                                TranslatedChip(text: text, box: overlay.box, in: local)
                            }
                        }
                    }
                }
                .frame(width: screen.width, height: screen.height)
                .offset(x: screen.minX, y: screen.minY)
            }
            if session.phase != .live && session.feedOpen {
                Text("Start translating in Mova and the iPhone shows here.")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .padding(24)
            }
        }
        .contextMenu {
            Picker("Background", selection: $session.feedBackground) {
                Text("Black").tag("black")
                Text("Green screen").tag("green")
            }
            Toggle("Translations on the iPhone", isOn: $session.showsOverlay)
        }
    }

    private var background: Color {
        session.feedBackground == "green" ? Color(red: 0, green: 1, blue: 0) : .black
    }
}

/// The latest translations, large, in a window that stays above other apps.
struct SubtitleView: View {
    @Environment(MacSession.self) private var session

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let line = session.liveSpeech, let translated = line.translated {
                Text(translated)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(3)
                    .minimumScaleFactor(0.5)
                Text(line.original)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2)
            } else if let latest = session.history.first {
                Text(latest.translated)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(3)
                    .minimumScaleFactor(0.5)
                Text(latest.original)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2)
            } else {
                Text(session.phase == .live ? "Waiting for new text…" : "Start translating in Mova to see subtitles here.")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(.black.opacity(0.88))
    }
}
