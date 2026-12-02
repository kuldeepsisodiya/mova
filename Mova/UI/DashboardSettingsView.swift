import SwiftUI
import CoreImage.CIFilterBuiltins

struct DashboardSettingsView: View {
    @Environment(SessionCoordinator.self) private var coordinator
    @State private var confirmLAN = false
    @State private var newPassword = ""
    @State private var passwordError: String?
    @State private var passwordSaved = false
    @State private var copied = 0

    var body: some View {
        @Bindable var coordinator = coordinator
        let lanEnabled = Binding<Bool>(
            get: { coordinator.preferences.serverMode == .localNetwork && coordinator.preferences.outputs.networkDashboard },
            set: { on in
                if on { confirmLAN = true } else {
                    coordinator.preferences.serverMode = .localOnly
                    coordinator.preferences.outputs.networkDashboard = false
                }
            })

        Form {
            Section {
                Toggle("Dashboard on this iPhone", isOn: $coordinator.preferences.outputs.localDashboard)
                Toggle("Allow devices on this Wi-Fi", isOn: lanEnabled)
                    .disabled(coordinator.preferences.privacyMode)
            } footer: {
                if coordinator.preferences.privacyMode {
                    Text("Wi-Fi sharing is off while privacy mode is on.")
                } else if coordinator.preferences.effectiveServerMode == .localNetwork {
                    Text("Traffic on Wi-Fi isn't encrypted. Anyone on this network who knows the password could read translations. Use it only on a network you trust.")
                        .foregroundStyle(Theme.danger)
                } else {
                    Text("Only Safari on this iPhone can connect.")
                }
            }

            if isRunning {
                Section("Open in a browser") {
                    HStack {
                        Text(coordinator.dashboardURL).font(.movaTechnical).textSelection(.enabled)
                        Spacer()
                        Button("Copy") { UIPasteboard.general.string = coordinator.dashboardURL; copied += 1 }
                            .sensoryFeedback(.success, trigger: copied)
                    }
                    if coordinator.preferences.effectiveServerMode == .localNetwork, let qr = QRCode.image(for: coordinator.dashboardURL) {
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 200)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("QR code for \(coordinator.dashboardURL). It contains only the address, not the password.")
                    }
                }
            }

            Section {
                if let password = coordinator.revealedPassword {
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        Text(password).font(.system(.title3, design: .monospaced)).textSelection(.enabled)
                        Text("This is shown once. Mova stores only a scrambled version of it.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("I've saved it") {
                            coordinator.revealedPassword = nil
                            coordinator.preferences.hasSeenDashboardPassword = true
                        }
                    }
                }
                SecureField("New password (at least 10 characters)", text: $newPassword)
                    .textContentType(.newPassword)
                Button("Change password") {
                    guard newPassword.count >= 10 else { passwordError = "Use at least 10 characters."; return }
                    Task {
                        do {
                            try await coordinator.changePassword(newPassword)
                            newPassword = ""; passwordError = nil; passwordSaved = true
                        } catch { passwordError = "Couldn't save the password." }
                    }
                }
                Button("Generate a new password") {
                    Task { try? await coordinator.generatePassword() }
                }
                if let passwordError { Text(passwordError).foregroundStyle(Theme.danger) }
                if passwordSaved { Text("Password changed. Every browser was signed out.").foregroundStyle(.secondary) }
            } header: { Text("Password") } footer: {
                Text("Changing the password signs out every browser.")
            }

            Section("Signed-in browsers") {
                if coordinator.connectedDevices.isEmpty {
                    Text("None").foregroundStyle(.secondary)
                }
                ForEach(coordinator.connectedDevices) { device in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.deviceName)
                        Text("Last seen \(device.lastSeen, format: .relative(presentation: .named)), \(device.address)")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button("Sign out", role: .destructive) { Task { await coordinator.revoke(device) } }
                    }
                }
                if !coordinator.connectedDevices.isEmpty {
                    Button("Sign out all browsers", role: .destructive) { Task { await coordinator.logoutAllDevices() } }
                }
            }
        }
        .navigationTitle("Browser dashboard")
        .refreshable { await coordinator.refreshDevices() }
        .task {
            await coordinator.refreshDevices()
            if coordinator.preferences.outputs.localDashboard, coordinator.serverState == .stopped { await coordinator.startServer() }
        }
        .alert("Share translations over Wi-Fi?", isPresented: $confirmLAN) {
            Button("Allow") {
                coordinator.preferences.lanWarningAcknowledged = true
                coordinator.preferences.serverMode = .localNetwork
                coordinator.preferences.outputs.networkDashboard = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Devices on this network can open the dashboard with your password. The connection isn't encrypted, so use this only on a network you trust, like your home Wi-Fi.")
        }
    }

    private var isRunning: Bool {
        if case .running = coordinator.serverState { true } else { false }
    }
}

enum QRCode {
    /// The QR code contains only the address. Never a password or token.
    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
