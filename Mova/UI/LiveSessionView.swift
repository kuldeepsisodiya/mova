import SwiftUI

/// The most important screen. Translated text is the visual focus;
/// controls float at the bottom on a glass bar.
struct LiveSessionView: View {
    @Environment(SessionCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss
    @State private var copiedTick = 0

    var body: some View {
        @Bindable var coordinator = coordinator
        let layout = coordinator.preferences.liveLayout
        let live = coordinator.liveEvent

        ZStack(alignment: .bottom) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Space.xxl) {
                        if layout != .subtitle {
                            ForEach(earlier) { event in
                                EventRow(event: event, showOriginal: layout == .bilingual, prominent: false)
                            }
                        }
                        current(live, layout: layout)
                            .id("live")
                        Color.clear.frame(height: 120)
                    }
                    .padding(.horizontal, Theme.Space.xl)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)
                .defaultScrollAnchor(.bottom)
                .safeAreaInset(edge: .top, spacing: 0) {
                    header
                        .padding(.horizontal, Theme.Space.xl)
                        .padding(.bottom, Theme.Space.s)
                        .background(Color(uiColor: .systemBackground))
                }
                .onChange(of: live?.id) { proxy.scrollTo("live", anchor: .bottom) }
            }

            controls
                .padding(.horizontal, Theme.Space.l)
                .padding(.bottom, Theme.Space.s)
        }
        .background(Color(uiColor: .systemBackground))
    }

    private var earlier: [TranslationEvent] {
        coordinator.history.filter { $0.isFinal && $0.id != coordinator.liveEvent?.id }.suffix(30)
    }

    private var header: some View {
        HStack(spacing: Theme.Space.s) {
            LiveDot(active: coordinator.state == .running)
            Text(statusText).font(.subheadline.weight(.medium))
            if coordinator.isDemo {
                Text("Demo").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityLabel("Demo data, not a real translation")
            }
            if let ms = coordinator.lastLatencyMs {
                Text("\(ms) ms").font(.movaTechnical).foregroundStyle(.secondary)
                    .accessibilityLabel("Latency \(ms) milliseconds")
            }
            Spacer()
            if coordinator.preferences.captureMode != .screen {
                Waveform(levels: Array(coordinator.audioLevels.suffix(18)))
            }
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").frame(width: Theme.minTarget, height: Theme.minTarget)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Minimize")
        }
        .padding(.top, Theme.Space.s)
    }

    private var statusText: String {
        let pair = "\(coordinator.languages.name(for: coordinator.preferences.sourceLanguage)) to \(coordinator.languages.name(for: coordinator.preferences.targetLanguage))"
        switch coordinator.state {
        case .running: return pair
        case .paused: return "Paused"
        case .starting: return "Starting"
        case .failed: return "Stopped"
        case .idle: return coordinator.liveEvent == nil ? "Not translating" : pair
        }
    }

    @ViewBuilder
    private func current(_ event: TranslationEvent?, layout: LiveLayout) -> some View {
        if let event {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                if layout != .translation {
                    Text(event.originalText)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .environment(\.layoutDirection, .direction(for: event.sourceLanguage))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Seam(width: 56, animateKey: event.isFinal ? event.id : nil)
                Text(event.translatedText)
                    .font(.movaTranslation)
                    .foregroundStyle(event.isFinal ? .primary : .secondary)
                    .environment(\.layoutDirection, .direction(for: event.targetLanguage))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentTransition(.opacity)
                    .animation(.smooth(duration: 0.2), value: event.translatedText)
                    .textSelection(.enabled)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        } else if let notice = coordinator.notice {
            Text(notice).font(.title3).foregroundStyle(Theme.danger)
        } else {
            Text(emptyText)
                .font(.title3)
                .foregroundStyle(.secondary)
        }
    }

    private var emptyText: String {
        switch coordinator.preferences.captureMode {
        case .screen: "Switch to another app. Text on screen is translated here."
        case .audio: "Play something or start talking. Speech is translated here."
        case .both: "Switch to another app. Text and speech are translated here."
        }
    }

    private var controls: some View {
        @Bindable var coordinator = coordinator
        return GlassEffectContainer(spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.m) {
                Menu {
                    Picker("Layout", selection: $coordinator.preferences.liveLayout) {
                        ForEach(LiveLayout.allCases) { Text($0.title).tag($0) }
                    }
                    Divider()
                    Toggle("Floating window", isOn: $coordinator.preferences.outputs.floatingWindow)
                    Toggle("Picture in Picture", isOn: $coordinator.preferences.outputs.pictureInPicture)
                    Toggle("Live Activity", isOn: $coordinator.preferences.outputs.liveActivity)
                    Toggle("Browser dashboard", isOn: $coordinator.preferences.outputs.localDashboard)
                    Toggle("Speak translations", isOn: $coordinator.preferences.outputs.translatedVoice)
                } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: 52, height: 52)
                }
                .movaGlass(in: .circle)
                .accessibilityLabel("Layout and output")

                if coordinator.preferences.outputs.pictureInPicture, PictureInPictureSubtitles.isSupported {
                    Button {
                        if coordinator.pip.isActive { coordinator.pip.stop() } else { coordinator.pip.start() }
                    } label: {
                        Image(systemName: coordinator.pip.isActive ? "pip.exit" : "pip.enter").frame(width: 52, height: 52)
                    }
                    .movaGlass(in: .circle)
                    .accessibilityLabel(coordinator.pip.isActive ? "Close Picture in Picture" : "Show translations over other apps")
                }

                Button {
                    if let event = coordinator.liveEvent { coordinator.copy(event); copiedTick += 1 }
                } label: {
                    Image(systemName: "doc.on.doc").frame(width: 52, height: 52)
                }
                .movaGlass(in: .circle)
                .disabled(coordinator.liveEvent == nil)
                .accessibilityLabel("Copy translation")
                .sensoryFeedback(.success, trigger: copiedTick)

                Spacer(minLength: 0)

                if coordinator.state.isLive {
                    Button {
                        coordinator.state == .paused ? coordinator.resume() : coordinator.pause()
                    } label: {
                        Image(systemName: coordinator.state == .paused ? "play.fill" : "pause.fill")
                            .frame(width: 52, height: 52)
                    }
                    .movaGlass(in: .circle)
                    .accessibilityLabel(coordinator.state == .paused ? "Resume" : "Pause")

                    Button {
                        Task { await coordinator.stopSession(); dismiss() }
                    } label: {
                        Text("Stop").font(.headline).padding(.horizontal, Theme.Space.xl).frame(height: 52)
                    }
                    .movaGlass(in: .capsule)
                    .foregroundStyle(Theme.danger)
                    .sensoryFeedback(.stop, trigger: coordinator.state == .idle)
                } else {
                    Button { dismiss() } label: {
                        Text("Done").font(.headline).padding(.horizontal, Theme.Space.xl).frame(height: 52)
                    }
                    .movaGlass(in: .capsule)
                }
            }
            .foregroundStyle(.primary)
        }
    }
}

struct EventRow: View {
    let event: TranslationEvent
    var showOriginal: Bool
    var prominent: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if showOriginal {
                Text(event.originalText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .environment(\.layoutDirection, .direction(for: event.sourceLanguage))
            }
            Text(event.translatedText)
                .font(prominent ? .title2 : .title3)
                .foregroundStyle(.primary.opacity(0.7))
                .environment(\.layoutDirection, .direction(for: event.targetLanguage))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}
