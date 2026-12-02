import SwiftUI
import PhotosUI
import Translation

/// A focused translation utility: two languages, one mode, one button.
struct HomeView: View {
    @Environment(SessionCoordinator.self) private var coordinator
    @Binding var showLive: Bool
    @State private var picking: LanguageSlot?
    @State private var showOutputs = false
    @State private var photo: PhotosPickerItem?
    @State private var swapTick = 0

    enum LanguageSlot: String, Identifiable { case source, target; var id: String { rawValue } }

    /// The language pair scales with Dynamic Type like a large title.
    @ScaledMetric(relativeTo: .largeTitle) private var languageSize: CGFloat = 40

    var body: some View {
        @Bindable var coordinator = coordinator
        let prefs = coordinator.preferences
        let languages = coordinator.languages

        NavigationStack {
          GeometryReader { geometry in
          // Scrolls only when the content is taller than the screen (large Dynamic Type),
          // otherwise the spacer keeps the language pair and Start in thumb reach.
          ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Wordmark(size: 30)
                    .padding(.top, Theme.Space.s)

                // The latest translation, quietly, so Home is never just empty space.
                if let latest = coordinator.history.last(where: \.isFinal) {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(latest.translatedText)
                            .font(.title3)
                            .lineLimit(3)
                            .environment(\.layoutDirection, .direction(for: latest.targetLanguage))
                        Text(latest.originalText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .padding(.top, Theme.Space.xxl)
                    .onTapGesture { showLive = true }
                    .accessibilityHint("Opens the live translation")
                }

                quickActions
                    .padding(.top, coordinator.history.isEmpty ? Theme.Space.xxl : Theme.Space.l)

                Spacer(minLength: Theme.Space.xl)

                // Language pair, set large, with the seam between. Low on screen, in thumb reach.
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    languageButton(slot: .source, name: languages.name(for: prefs.sourceLanguage),
                                   caption: prefs.sourceLanguage == nil ? "Language is detected for screen text" : nil)
                        .foregroundStyle(.secondary)
                    HStack(spacing: Theme.Space.m) {
                        Seam(width: 56, animateKey: swapTick)
                        Button {
                            withAnimation(.smooth(duration: 0.3)) { coordinator.swapLanguages() }
                            swapTick += 1
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.body.weight(.semibold))
                                .frame(width: Theme.minTarget, height: Theme.minTarget)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .disabled(prefs.sourceLanguage == nil)
                        .accessibilityLabel("Swap languages")
                        .sensoryFeedback(.selection, trigger: swapTick)
                    }
                    languageButton(slot: .target, name: languages.name(for: prefs.targetLanguage), caption: nil)
                }

                availabilityLine
                    .padding(.top, Theme.Space.m)
                    .padding(.bottom, Theme.Space.xl)

                // Mode and destination sit just above the primary action, within thumb reach.
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    Picker("What to translate", selection: $coordinator.preferences.captureMode) {
                        ForEach(CaptureMode.allCases) { mode in
                            Label(mode.title, systemImage: mode.symbol).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Button { showOutputs = true } label: {
                            HStack(spacing: Theme.Space.s) {
                                Image(systemName: "rectangle.portrait.on.rectangle.portrait")
                                Text(outputSummary).multilineTextAlignment(.leading)
                                Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .font(.subheadline)
                            .frame(minHeight: Theme.minTarget)
                        }
                        .foregroundStyle(.primary)
                        .accessibilityLabel("Output: \(outputSummary)")
                        Spacer()
                    }
                    .foregroundStyle(.primary)

                    if let message = stateMessage {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(coordinator.state.isFailure ? Theme.danger : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    startButton
                }
                .padding(.bottom, Theme.Space.l)
            }
            .padding(.horizontal, Theme.Space.xl)
            .frame(minHeight: geometry.size.height, alignment: .top)
          }
          .scrollBounceBehavior(.basedOnSize)
          .scrollIndicators(.hidden)
          }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $picking) { slot in
                LanguagePickerView(slot: slot)
            }
            .sheet(isPresented: $showOutputs) {
                OutputSettingsView().presentationDetents([.medium, .large])
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data)?.cgImage {
                        await coordinator.translateImage(image)
                    }
                    photo = nil
                }
            }
            .task(id: "\(prefs.sourceLanguage ?? "auto")>\(prefs.targetLanguage)") {
                await languages.checkPair(source: prefs.sourceLanguage, target: prefs.targetLanguage)
            }
        }
    }

    private var quickActions: some View {
        VStack(alignment: .leading, spacing: 0) {
            PhotosPicker(selection: $photo, matching: .images) {
                Label("Translate a photo or screenshot", systemImage: "photo")
                    .frame(minHeight: Theme.minTarget)
            }
            Button {
                if let text = UIPasteboard.general.string {
                    Task { _ = await coordinator.translateText(text, source: .clipboard); showLive = true }
                }
            } label: {
                Label("Translate copied text", systemImage: "doc.on.clipboard")
                    .frame(minHeight: Theme.minTarget)
            }
        }
        .font(.body)
        .foregroundStyle(.primary)
    }

    private func languageButton(slot: LanguageSlot, name: String, caption: String?) -> some View {
        Button { picking = slot } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: languageSize, weight: .bold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .fixedSize(horizontal: false, vertical: true)
                if let caption {
                    Text(caption).font(.footnote).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(slot == .source ? "From" : "To") \(name)")
        .accessibilityHint("Choose a language")
    }

    private var availabilityLine: some View {
        let status = coordinator.languages.status(source: coordinator.preferences.sourceLanguage,
                                                  target: coordinator.preferences.targetLanguage)
        return VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if status == .downloadable || coordinator.needsDownload {
                Button {
                    coordinator.requestDownload()
                } label: {
                    Label(coordinator.needsDownload ? "Download \(coordinator.languages.name(for: coordinator.preferences.targetLanguage)) to translate" : "Download for offline use",
                          systemImage: "arrow.down.circle")
                        .frame(minHeight: Theme.minTarget)
                }
                .foregroundStyle(.primary)
            } else {
                Label(status == .unknown && coordinator.preferences.sourceLanguage == nil ? "Offline when both languages are downloaded" : status.label,
                      systemImage: status == .installed ? "checkmark.circle" : (status == .unsupported ? "xmark.circle" : "arrow.down.circle"))
                    .foregroundStyle(status == .unsupported && !PairStatus.isSimulator ? Theme.danger : .secondary)
            }
            if let downloadError = coordinator.downloadError { Text(downloadError).foregroundStyle(Theme.danger) }
        }
        .font(.footnote)
    }

    /// On iOS 26, other apps can only be captured through a system broadcast.
    private var usesBroadcast: Bool {
        BroadcastReceiver.isPreferredCapturePath && coordinator.broadcast.isAvailable
            && coordinator.preferences.captureMode == .screen && !coordinator.isDemo && !coordinator.state.isLive
    }

    @ViewBuilder
    private var startButton: some View {
        if usesBroadcast {
            broadcastButton
        } else {
            sessionButton
        }
    }

    private var broadcastButton: some View {
        let live = coordinator.broadcast.phase != .idle
        let title = live ? "Stop translating other apps" : "Translate other apps"
        return BroadcastPickerButton(accessibilityLabel: title) {
            HStack(spacing: Theme.Space.s) {
                if live { LiveDot(active: coordinator.broadcast.phase == .running) }
                Text(title)
            }
            .font(.title3.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 56)
            .foregroundStyle(live ? Color.primary : Color(uiColor: .systemBackground))
            .background(live ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(Color.primary), in: .capsule)
        }
    }

    private var sessionButton: some View {
        Button {
            if coordinator.state == .starting { Task { await coordinator.cancelStart() }; return }
            if coordinator.state.isLive { showLive = true; return }
            #if DEBUG
            if coordinator.isDemo { Task { await coordinator.runDemoScript() }; return }
            #endif
            Task { await coordinator.startSession() }
        } label: {
            Group {
                if coordinator.state == .starting {
                    HStack(spacing: Theme.Space.s) {
                        ProgressView()
                        Text("Starting. Tap to cancel")
                    }
                } else {
                    Text(coordinator.state.isLive ? "Return to translation" : (coordinator.isDemo ? "Start demo" : "Start translating"))
                }
            }
            .font(.title3.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 56)
        }
        .buttonStyle(.glassProminent)
        .tint(.primary)
        .foregroundStyle(Color(uiColor: .systemBackground))
        .sensoryFeedback(.start, trigger: coordinator.state == .running)
    }

    private var outputSummary: String {
        let o = coordinator.preferences.outputs
        var parts: [String] = []
        if o.floatingWindow { parts.append("Floating window") }
        if o.pictureInPicture { parts.append("Picture in Picture") }
        if o.localDashboard || o.networkDashboard { parts.append("Browser") }
        if o.translatedVoice { parts.append("Voice") }
        return parts.isEmpty ? "Show in Mova" : parts.joined(separator: ", ")
    }

    private var stateMessage: String? {
        if case .failed(let message) = coordinator.state { return message }
        if usesBroadcast {
            #if targetEnvironment(simulator)
            return "Broadcasting needs a physical iPhone. The simulator can't capture other apps."
            #else
            if let message = coordinator.broadcast.message { return message }
            return coordinator.broadcast.phase == .idle
                ? "Starts a screen broadcast that only Mova receives. Mova pauses it while Mova itself is on screen, and shows the translations when you come back."
                : "Translating other apps. Come back to Mova to see the translations."
            #endif
        }
        let mode = coordinator.preferences.captureMode
        let needsCapture = mode != .audio || coordinator.preferences.audioInput == .appAudio
        if needsCapture, coordinator.captureAvailability != .available { return coordinator.captureAvailability.explanation }
        return nil
    }
}

extension SessionState {
    var isFailure: Bool { if case .failed = self { true } else { false } }
}
