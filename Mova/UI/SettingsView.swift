import SwiftUI

struct SettingsView: View {
    @Environment(SessionCoordinator.self) private var coordinator

    var body: some View {
        @Bindable var coordinator = coordinator
        NavigationStack {
            Form {
                Section {
                    Picker("Engine", selection: $coordinator.preferences.translationMode) {
                        ForEach(TranslationMode.allCases) { Text($0.title).tag($0) }
                    }
                } footer: {
                    Text(coordinator.preferences.translationMode.summary + " " +
                         (coordinator.intelligence == .available ? "" : coordinator.intelligence.explanation))
                }

                Section {
                    NavigationLink { PrivacySettingsView() } label: { Label("Privacy & Security", systemImage: "hand.raised") }
                    NavigationLink { OutputSettingsView() } label: { Label("Output", systemImage: "rectangle.portrait.on.rectangle.portrait") }
                    NavigationLink { DashboardSettingsView() } label: { Label("Browser dashboard", systemImage: "safari") }
                }

                Section("Audio") {
                    Picker("Listen to", selection: $coordinator.preferences.audioInput) {
                        ForEach(AudioInput.allCases) { Text($0.title).tag($0) }
                    }
                    VStack(alignment: .leading) {
                        Text("Subtitle delay: \(coordinator.preferences.subtitleDelay, format: .number.precision(.fractionLength(1))) s")
                        Slider(value: $coordinator.preferences.subtitleDelay, in: 0...3, step: 0.5) { Text("Subtitle delay") }
                    }
                    VStack(alignment: .leading) {
                        Text("Voice speed")
                        Slider(value: $coordinator.preferences.speechRate, in: 0.3...0.65) { Text("Voice speed") }
                    }
                }

                Section {
                    VStack(alignment: .leading) {
                        Text("Screen checks: \(coordinator.preferences.captureFramesPerSecond, format: .number.precision(.fractionLength(0...1))) per second")
                        Slider(value: $coordinator.preferences.captureFramesPerSecond, in: 0.5...4, step: 0.5) { Text("Screen checks per second") }
                    }
                } header: { Text("Performance") } footer: {
                    Text("Mova only reads the screen again when it changes, and slows down automatically when your iPhone is warm or in Low Power Mode.")
                }

                Section {
                    NavigationLink { DiagnosticsView() } label: { Label("Diagnostics", systemImage: "stethoscope") }
                    NavigationLink { AboutView() } label: { Label("About Mova", systemImage: "info.circle") }
                }
            }
            .navigationTitle("Settings")
        }
    }
}

struct OutputSettingsView: View {
    @Environment(SessionCoordinator.self) private var coordinator

    var body: some View {
        @Bindable var coordinator = coordinator
        Form {
            Section {
                Toggle("Floating window in Mova", isOn: $coordinator.preferences.outputs.floatingWindow)
                Toggle("Picture in Picture over other apps", isOn: $coordinator.preferences.outputs.pictureInPicture)
                Toggle("Live Activity and Dynamic Island", isOn: $coordinator.preferences.outputs.liveActivity)
                Toggle("Speak translations", isOn: $coordinator.preferences.outputs.translatedVoice)
            } footer: {
                Text("Spoken translations are never captured and translated again.")
            }
            Section {
                Toggle("Browser on this iPhone", isOn: $coordinator.preferences.outputs.localDashboard)
                NavigationLink("Browser dashboard settings") { DashboardSettingsView() }
            } footer: {
                Text("Open \(coordinator.dashboardURL) in Safari. iOS pauses Mova shortly after you leave it, so the dashboard updates while Mova is open or capturing.")
            }
            Section {
                LabeledContent("Picture in Picture", value: "Not available")
                LabeledContent("Live Activity", value: "Not available")
            } footer: {
                Text("Picture in Picture is meant for video, so Mova doesn't use it to show text over other apps. Live Activities come in a later version.")
            }
        }
        .navigationTitle("Output")
    }
}

struct PrivacySettingsView: View {
    @Environment(SessionCoordinator.self) private var coordinator
    @State private var confirmKeepEverything = false
    @State private var confirmWipe = false
    @State private var confirmClear = false
    @State private var pendingRetention: RetentionPolicy?

    var body: some View {
        @Bindable var coordinator = coordinator
        let retention = Binding<RetentionPolicy>(
            get: { coordinator.preferences.retention },
            set: { newValue in
                if newValue.persists && !coordinator.preferences.retention.persists {
                    pendingRetention = newValue
                    confirmKeepEverything = true
                } else {
                    coordinator.preferences.retention = newValue
                }
            })

        Form {
            Section {
                Picker("Keep translations", selection: retention) {
                    ForEach(RetentionPolicy.allCases) { policy in
                        Text(policy == .default ? "\(policy.title) (default)" : policy.title).tag(policy)
                    }
                }
                .disabled(coordinator.preferences.privacyMode)
                Toggle("Clear history when translation stops", isOn: $coordinator.preferences.clearHistoryOnStop)
            } header: { Text("History") } footer: {
                Text(coordinator.preferences.effectiveRetention.explanation)
            }

            Section {
                Toggle("Privacy mode", isOn: $coordinator.preferences.privacyMode)
            } footer: {
                Text("Keeps only the current translation, turns off Wi-Fi sharing and clears everything when you stop.")
            }

            Section {
                Toggle("Require Face ID", isOn: $coordinator.preferences.faceIDLock)
            } footer: {
                Text("Mova locks when you leave the app.")
            }

            Section {
                Button("Delete all history", role: .destructive) { confirmClear = true }
                Button("Emergency wipe", role: .destructive) { confirmWipe = true }
            } footer: {
                Text("Emergency wipe deletes history, stops sharing, signs out every browser and removes the dashboard password. Encrypted history becomes unreadable because its key is destroyed.")
            }
        }
        .navigationTitle("Privacy & Security")
        .alert("Keep translations on this iPhone?", isPresented: $confirmKeepEverything, presenting: pendingRetention) { policy in
            Button("Keep \(policy == .keepEverything ? "everything" : "for 24 hours")") { coordinator.preferences.retention = policy }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Translations can include messages, names and other private things you saw or heard. They'll be stored encrypted on this iPhone and left out of backups.")
        }
        .confirmationDialog("Delete all history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) { Task { await coordinator.clearHistory() } }
        }
        .confirmationDialog("Wipe everything now?", isPresented: $confirmWipe, titleVisibility: .visible) {
            Button("Wipe", role: .destructive) { Task { await coordinator.emergencyWipe() } }
        } message: {
            Text("This can't be undone.")
        }
    }
}

struct DiagnosticsView: View {
    @Environment(SessionCoordinator.self) private var coordinator

    var body: some View {
        List {
            Section("Capabilities on this device") {
                LabeledContent("Screen and app audio", value: coordinator.captureAvailability == .available ? "Available" : "Unavailable")
                Text(coordinator.captureAvailability.explanation).font(.footnote).foregroundStyle(.secondary)
                LabeledContent("Apple Intelligence", value: coordinator.intelligence == .available ? "Available" : "Unavailable")
                if coordinator.intelligence != .available {
                    Text(coordinator.intelligence.explanation).font(.footnote).foregroundStyle(.secondary)
                }
                LabeledContent("Languages found", value: "\(coordinator.languages.supported.count)")
            }
            Section("Device") {
                LabeledContent("Thermal state", value: thermal)
                LabeledContent("Low Power Mode", value: ProcessInfo.processInfo.isLowPowerModeEnabled ? "On" : "Off")
                LabeledContent("Last latency", value: coordinator.lastLatencyMs.map { "\($0) ms" } ?? "None yet")
            }
            Section("Server") {
                LabeledContent("State", value: serverState)
                LabeledContent("Address") { Text(coordinator.dashboardURL).font(.movaTechnical) }
            }
            Section {
                Text("Diagnostics never include translated text.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Diagnostics")
    }

    private var thermal: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "Normal"
        case .fair: "Warm"
        case .serious: "Hot"
        case .critical: "Critical"
        @unknown default: "Unknown"
        }
    }

    private var serverState: String {
        switch coordinator.serverState {
        case .stopped: "Off"
        case .starting: "Starting"
        case .running(let port): "Running on port \(port)"
        case .failed(let message): "Failed: \(message)"
        }
    }
}

struct AboutView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            Wordmark(size: 56)
            Text("Beyond language.").font(.title2.weight(.semibold))
            Text("Mova translates text on your screen and speech you hear, on your iPhone. Nothing is sent to a server, and nothing is kept longer than you choose.")
                .foregroundStyle(.secondary)
            Spacer()
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .font(.movaTechnical).foregroundStyle(.tertiary)
        }
        .padding(Theme.Space.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}
