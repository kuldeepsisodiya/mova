import SwiftUI

struct HistoryView: View {
    @Environment(SessionCoordinator.self) private var coordinator
    @State private var query = ""
    @State private var confirmClear = false

    var body: some View {
        let events = coordinator.history.filter(\.isFinal).reversed().filter {
            query.isEmpty || $0.originalText.localizedCaseInsensitiveContains(query) || $0.translatedText.localizedCaseInsensitiveContains(query)
        }
        NavigationStack {
            List {
                ForEach(events) { event in
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(event.translatedText)
                            .environment(\.layoutDirection, .direction(for: event.targetLanguage))
                        Text(event.originalText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .environment(\.layoutDirection, .direction(for: event.sourceLanguage))
                        Text(event.timestamp, format: .dateTime.hour().minute().second())
                            .font(.movaTechnical)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, Theme.Space.xs)
                    .contextMenu {
                        Button("Copy translation", systemImage: "doc.on.doc") { coordinator.copy(event) }
                        ShareLink(item: export([event])) { Label("Share", systemImage: "square.and.arrow.up") }
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            Task { await coordinator.delete([event.id]) }
                        }
                    }
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            Task { await coordinator.delete([event.id]) }
                        }
                    }
                }
            }
            .overlay {
                if coordinator.history.isEmpty {
                    ContentUnavailableView("Nothing kept right now", systemImage: "clock",
                                           description: Text(coordinator.preferences.effectiveRetention.explanation))
                } else if events.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(text: $query, prompt: "Search translations")
            .navigationTitle("History")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    ShareLink(item: export(Array(events))) { Image(systemName: "square.and.arrow.up") }
                        .disabled(events.isEmpty)
                        .accessibilityLabel("Export history")
                    Button("Clear", role: .destructive) { confirmClear = true }
                        .disabled(coordinator.history.isEmpty)
                }
            }
            .confirmationDialog("Delete all translation history?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Delete all", role: .destructive) { Task { await coordinator.clearHistory() } }
            } message: {
                Text("This also clears it from every connected browser.")
            }
            .safeAreaInset(edge: .bottom) {
                if !coordinator.history.isEmpty {
                    Text(coordinator.preferences.effectiveRetention.explanation)
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal, Theme.Space.xl).padding(.bottom, Theme.Space.s)
                }
            }
        }
    }

    private func export(_ events: [TranslationEvent]) -> String {
        events.map { "\($0.originalText)\n\($0.translatedText)" }.joined(separator: "\n\n")
    }
}
