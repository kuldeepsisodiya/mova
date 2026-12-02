import SwiftUI

/// Picks a language. Only languages the Translation framework reports are listed.
/// Downloads are started from Home, which stays on screen while the system sheet runs.
struct LanguagePickerView: View {
    @Environment(SessionCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss
    let slot: HomeView.LanguageSlot
    @State private var query = ""

    var body: some View {
        let manager = coordinator.languages
        let prefs = coordinator.preferences
        let selected = slot == .source ? prefs.sourceLanguage : prefs.targetLanguage
        let filtered = manager.supported.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.nativeName.localizedCaseInsensitiveContains(query)
        }
        let favorites = filtered.filter { prefs.favoriteLanguages.contains($0.code) }
        let recents = filtered.filter { prefs.recentLanguages.contains($0.code) && !prefs.favoriteLanguages.contains($0.code) }

        NavigationStack {
            List {
                if slot == .source, query.isEmpty {
                    Section {
                        row(code: nil, name: "Detect language", detail: "Works for screen text. Speech uses your device language.", selected: selected == nil)
                    }
                }
                if !favorites.isEmpty {
                    Section("Favorites") { ForEach(favorites) { option in optionRow(option, selected: selected) } }
                }
                if !recents.isEmpty {
                    Section("Recent") { ForEach(recents) { option in optionRow(option, selected: selected) } }
                }
                Section(query.isEmpty ? "All languages" : "Results") {
                    ForEach(filtered) { option in optionRow(option, selected: selected) }
                }
            }
            .overlay {
                if manager.isLoading && manager.supported.isEmpty { ProgressView() }
                else if manager.supported.isEmpty {
                    ContentUnavailableView("No languages", systemImage: "character.bubble",
                                           description: Text("On-device translation isn't available on this device."))
                }
            }
            .searchable(text: $query, prompt: "Search languages")
            .navigationTitle(slot == .source ? "Translate from" : "Translate to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func optionRow(_ option: LanguageOption, selected: String?) -> some View {
        row(code: option.code, name: option.name,
            detail: option.nativeName == option.name ? nil : option.nativeName,
            selected: selected == option.code, speech: option.supportsSpeech)
            .swipeActions(edge: .leading) {
                let isFavorite = coordinator.preferences.favoriteLanguages.contains(option.code)
                Button(isFavorite ? "Unfavorite" : "Favorite", systemImage: isFavorite ? "star.slash" : "star") {
                    if isFavorite { coordinator.preferences.favoriteLanguages.removeAll { $0 == option.code } }
                    else { coordinator.preferences.favoriteLanguages.append(option.code) }
                }
                .tint(.gray)
            }
    }

    private func row(code: String?, name: String, detail: String?, selected: Bool, speech: Bool = true) -> some View {
        Button {
            if slot == .source { coordinator.setSource(code) } else if let code { coordinator.setTarget(code) }
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).foregroundStyle(.primary)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                    if !speech { Text("Screen text only. No speech recognition.").font(.footnote).foregroundStyle(.tertiary) }
                }
                Spacer()
                if selected { Image(systemName: "checkmark").fontWeight(.semibold) }
            }
            .frame(minHeight: Theme.minTarget)
            .contentShape(.rect)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
