import SwiftUI

/// Shows a photo or screenshot with translations laid over the original text regions.
/// The translation is rendered inside Mova; nothing in the source app is changed.
struct ImageTranslationView: View {
    @Environment(SessionCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss
    @State private var showTranslation = true

    var body: some View {
        NavigationStack {
            Group {
                if let result = coordinator.imageTranslation {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Theme.Space.xl) {
                            overlay(result)
                            if let error = result.error {
                                Text(error).foregroundStyle(Theme.danger)
                            }
                            ForEach(Array(result.blocks.enumerated()), id: \.offset) { _, item in
                                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                    Text(item.block.text).font(.subheadline).foregroundStyle(.secondary)
                                    Text(item.translation).font(.title3)
                                        .environment(\.layoutDirection, .direction(for: coordinator.preferences.targetLanguage))
                                        .textSelection(.enabled)
                                }
                            }
                        }
                        .padding(Theme.Space.xl)
                    }
                }
            }
            .navigationTitle("Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Toggle("Translated", isOn: $showTranslation).toggleStyle(.button)
                }
            }
        }
    }

    private func overlay(_ result: ImageTranslation) -> some View {
        let image = UIImage(cgImage: result.image)
        return Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .overlay {
                if showTranslation {
                    GeometryReader { proxy in
                        ForEach(Array(result.blocks.enumerated()), id: \.offset) { _, item in
                            let box = item.block.box
                            let lineCount = max(1, item.block.lines.count)
                            Text(item.translation)
                                .font(.system(size: max(9, proxy.size.height * box.height / CGFloat(lineCount) * 0.8)))
                                .minimumScaleFactor(0.4)
                                .foregroundStyle(.black)
                                .padding(2)
                                .frame(width: proxy.size.width * box.width, height: proxy.size.height * box.height, alignment: .topLeading)
                                .background(.white.opacity(0.94), in: .rect(cornerRadius: 3))
                                .position(x: proxy.size.width * (box.x + box.width / 2), y: proxy.size.height * (box.y + box.height / 2))
                        }
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 12))
            .accessibilityLabel("Photo with translated text")
    }
}
