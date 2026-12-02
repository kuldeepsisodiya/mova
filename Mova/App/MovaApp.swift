import SwiftUI

@main
struct MovaApp: App {
    @State private var coordinator = SessionCoordinator()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(coordinator)
                .task {
                    IntentBridge.coordinator = coordinator
                    await coordinator.bootstrap()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { coordinator.lockIfNeeded() }
                    // Lets the broadcast extension skip frames of Mova itself.
                    if phase != .inactive { coordinator.broadcast.setForeground(phase == .active) }
                }
        }
    }
}
