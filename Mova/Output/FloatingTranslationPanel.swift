import SwiftUI

/// In-app floating subtitle surface. Works independently of any cross-app overlay.
/// Drag to move, drag the corner to resize, tap to expand or collapse.
struct FloatingTranslationPanel: View {
    @Environment(SessionCoordinator.self) private var coordinator
    @State private var offset: CGSize = .zero
    @GestureState private var drag: CGSize = .zero
    @State private var width: CGFloat = 320
    @GestureState private var resize: CGFloat = 0
    @State private var expanded = false
    @State private var showControls = false

    var body: some View {
        @Bindable var coordinator = coordinator
        let prefs = coordinator.preferences
        GeometryReader { geometry in
            let panelWidth = min(max(220, width + resize), geometry.size.width - 32)
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack(spacing: Theme.Space.s) {
                    LiveDot(active: coordinator.state == .running)
                    Wordmark(size: 15)
                    if coordinator.isDemo { Text("Demo").font(.caption2.weight(.semibold)) }
                    Spacer()
                    Button { showControls.toggle() } label: {
                        Image(systemName: "ellipsis").frame(width: 32, height: 32)
                    }
                    .accessibilityLabel("Window options")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)

                if let event = coordinator.liveEvent {
                    if prefs.showOriginalInFloating {
                        Text(event.originalText)
                            .font(.system(size: prefs.floatingFontSize * 0.7))
                            .foregroundStyle(.secondary)
                            .lineLimit(expanded ? nil : 2)
                    }
                    Text(event.translatedText)
                        .font(.system(size: prefs.floatingFontSize, weight: .semibold))
                        .lineLimit(expanded ? nil : 3)
                        .environment(\.layoutDirection, .direction(for: event.targetLanguage))
                        .contentTransition(.opacity)
                        .animation(.smooth(duration: 0.2), value: event.translatedText)
                } else {
                    Text("Waiting for text").font(.subheadline).foregroundStyle(.secondary)
                }

                if expanded {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Theme.Space.s) {
                            ForEach(coordinator.history.filter(\.isFinal).suffix(10).reversed().dropFirst()) { event in
                                Text(event.translatedText).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxHeight: 160)
                }

                if showControls {
                    VStack(spacing: Theme.Space.s) {
                        Slider(value: $coordinator.preferences.floatingFontSize, in: 14...34) { Text("Text size") }
                        Slider(value: $coordinator.preferences.floatingOpacity, in: 0.4...1) { Text("Opacity") }
                        HStack {
                            Toggle("Original", isOn: $coordinator.preferences.showOriginalInFloating).toggleStyle(.button)
                            Spacer()
                            Button {
                                if let event = coordinator.liveEvent { coordinator.copy(event) }
                            } label: { Image(systemName: "doc.on.doc") }
                                .accessibilityLabel("Copy translation")
                            Button {
                                coordinator.state == .paused ? coordinator.resume() : coordinator.pause()
                            } label: { Image(systemName: coordinator.state == .paused ? "play.fill" : "pause.fill") }
                                .accessibilityLabel(coordinator.state == .paused ? "Resume" : "Pause")
                        }
                    }
                    .font(.subheadline)
                }
            }
            .padding(Theme.Space.l)
            .frame(width: panelWidth, alignment: .leading)
            .movaGlass(in: .rect(cornerRadius: 26), interactive: false)
            .opacity(prefs.floatingOpacity)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
                    .gesture(DragGesture().updating($resize) { value, state, _ in state = value.translation.width }
                        .onEnded { width = min(max(220, width + $0.translation.width), geometry.size.width - 32) })
                    .accessibilityLabel("Resize")
            }
            .onTapGesture { withAnimation(.smooth(duration: 0.25)) { expanded.toggle() } }
            .offset(x: offset.width + drag.width, y: offset.height + drag.height)
            .gesture(DragGesture()
                .updating($drag) { value, state, _ in state = value.translation }
                .onEnded { value in
                    offset.width += value.translation.width
                    offset.height += value.translation.height
                })
            .position(x: geometry.size.width / 2, y: 130)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Floating translation")
        }
        .animation(.smooth(duration: 0.25), value: showControls)
    }
}
