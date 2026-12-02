import SwiftUI
import ReplayKit

/// Mova's own button label, with the system broadcast picker laid over it.
///
/// The system sheet can only be opened by a tap on `RPSystemBroadcastPickerView`
/// (there's no public API to present it from a custom button), so the picker sits on top,
/// nearly transparent, and stretched to the label's size. It's the same tap target the
/// system draws, so the user always gets the real system sheet with its own Start and Stop.
struct BroadcastPickerButton<Label: View>: View {
    var accessibilityLabel: String
    @ViewBuilder var label: () -> Label

    var body: some View {
        label()
            .accessibilityHidden(true)
            .overlay { SystemBroadcastPicker(accessibilityLabel: accessibilityLabel) }
    }
}

private struct SystemBroadcastPicker: UIViewRepresentable {
    var accessibilityLabel: String

    func makeUIView(context: Context) -> StretchedPickerView {
        let picker = StretchedPickerView(frame: .zero)
        picker.preferredExtension = BroadcastShared.extensionBundleID
        // Mova translates what's on screen. The microphone is a separate, explicit choice in Audio mode.
        picker.showsMicrophoneButton = false
        // Views below 0.01 alpha stop receiving touches, so stay just above it.
        picker.alpha = 0.02
        return picker
    }

    func updateUIView(_ picker: StretchedPickerView, context: Context) {
        picker.label = accessibilityLabel
        picker.setNeedsLayout()
    }
}

/// Makes the picker's own button fill the whole label and carry Mova's accessibility label.
/// Only public UIKit API is used: if the picker's layout ever changes, the worst case is a
/// smaller tap area, never a broken or private call.
final class StretchedPickerView: RPSystemBroadcastPickerView {
    var label = ""

    override func layoutSubviews() {
        super.layoutSubviews()
        for case let button as UIButton in subviews {
            button.frame = bounds
            button.accessibilityLabel = label
        }
    }
}
