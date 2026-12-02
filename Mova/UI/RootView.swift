import SwiftUI
import Translation

struct RootView: View {
    @Environment(SessionCoordinator.self) private var coordinator
    @State private var tab: Tab = .translate
    @State private var showLive = false

    enum Tab: Hashable { case translate, history, settings }

    var body: some View {
        @Bindable var coordinator = coordinator
        TabView(selection: $tab) {
            SwiftUI.Tab("Translate", systemImage: "character.bubble", value: Tab.translate) {
                HomeView(showLive: $showLive)
            }
            SwiftUI.Tab("History", systemImage: "clock", value: Tab.history) {
                HistoryView()
            }
            SwiftUI.Tab("Settings", systemImage: "gearshape", value: Tab.settings) {
                SettingsView()
            }
        }
        .fullScreenCover(isPresented: $showLive) {
            LiveSessionView()
        }
        .sheet(item: $coordinator.imageTranslation) { _ in
            ImageTranslationView()
        }
        .overlay {
            if coordinator.preferences.outputs.floatingWindow, coordinator.state.isLive, !showLive {
                FloatingTranslationPanel()
            }
        }
        .overlay {
            if coordinator.isLocked { LockView() }
        }
        .background(alignment: .bottomTrailing) {
            // Picture in Picture needs its source layer in the window. It sits behind the
            // tab view, so it's never seen in Mova; iOS shows its frames in the PiP window.
            if coordinator.preferences.outputs.pictureInPicture {
                PictureInPictureSourceView(pip: coordinator.pip)
                    .frame(width: 96, height: 36)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .translationTask(coordinator.downloadRequest) { session in
            // The system presents its own download sheet with progress.
            // The session is only used inside this closure, as the framework requires.
            nonisolated(unsafe) let session = session
            do {
                try await session.prepareTranslation()
                await coordinator.downloadFinished(nil)
            } catch {
                await coordinator.downloadFinished(error)
            }
        }
        .onChange(of: coordinator.state) { _, state in
            if state == .running { showLive = true }
        }
    }
}

struct LockView: View {
    @Environment(SessionCoordinator.self) private var coordinator

    var body: some View {
        VStack(spacing: Theme.Space.xl) {
            Spacer()
            Wordmark(size: 44)
            Text("Your translations are locked.")
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                Task { await coordinator.unlock() }
            } label: {
                Label("Unlock with Face ID", systemImage: "faceid")
                    .frame(maxWidth: .infinity, minHeight: Theme.minTarget)
            }
            .buttonStyle(.glassProminent)
            .padding(.horizontal, Theme.Space.xl)
        }
        .padding(.bottom, Theme.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
        .task { await coordinator.unlock() }
    }
}
