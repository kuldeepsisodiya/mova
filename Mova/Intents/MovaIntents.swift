import AppIntents
import SwiftUI

/// Gives intents access to the running coordinator. Set once at launch.
@MainActor
enum IntentBridge {
    static weak var coordinator: SessionCoordinator?
}

struct StartTranslationIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Mova"
    static let description = IntentDescription("Starts translating the screen, audio or both.")
    // Screen capture needs the system picker, which only appears while Mova is open.
    static let openAppWhenRun = true

    @Parameter(title: "Translate", default: .screen)
    var mode: CaptureModeEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let coordinator = IntentBridge.coordinator else { return .result() }
        coordinator.preferences.captureMode = mode.mode
        await coordinator.startSession()
        return .result()
    }
}

struct StopTranslationIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Mova"
    static let description = IntentDescription("Stops translating and ends sharing for this session.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        await IntentBridge.coordinator?.stopSession()
        return .result(dialog: "Mova stopped.")
    }
}

struct OpenDashboardIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Translation Dashboard"
    static let description = IntentDescription("Turns on the browser dashboard and opens it in Safari.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & OpensIntent {
        guard let coordinator = IntentBridge.coordinator else { return .result() }
        coordinator.preferences.outputs.localDashboard = true
        await coordinator.startServer()
        let url = URL(string: coordinator.dashboardURL)!
        return .result(opensIntent: OpenURLIntent(url))
    }
}

struct SwitchTargetLanguageIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch Target Language"
    static let description = IntentDescription("Changes the language Mova translates into.")

    @Parameter(title: "Language code", description: "For example hi, es or ja.")
    var code: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let coordinator = IntentBridge.coordinator else { return .result(dialog: "Open Mova first.") }
        let supported = coordinator.languages.supported.map(\.code)
        let normalized = code.trimmingCharacters(in: .whitespaces).lowercased()
        guard supported.isEmpty || supported.contains(normalized) else {
            return .result(dialog: "Mova can't translate into \(code).")
        }
        coordinator.setTarget(normalized)
        return .result(dialog: "Translating into \(coordinator.languages.name(for: normalized)).")
    }
}

enum CaptureModeEntity: String, AppEnum {
    case screen, audio, both
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Translation mode"
    static let caseDisplayRepresentations: [CaptureModeEntity: DisplayRepresentation] = [
        .screen: "Screen", .audio: "Audio", .both: "Screen and audio",
    ]
    var mode: CaptureMode { CaptureMode(rawValue: rawValue) ?? .screen }
}

struct MovaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartTranslationIntent(), phrases: ["Start \(.applicationName)", "Translate with \(.applicationName)"],
                    shortTitle: "Start Mova", systemImageName: "play.fill")
        AppShortcut(intent: StopTranslationIntent(), phrases: ["Stop \(.applicationName)"],
                    shortTitle: "Stop Mova", systemImageName: "stop.fill")
        AppShortcut(intent: OpenDashboardIntent(), phrases: ["Open \(.applicationName) dashboard"],
                    shortTitle: "Dashboard", systemImageName: "safari")
    }
}
