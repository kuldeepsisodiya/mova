import SwiftUI

/// Mova › Settings › Glossary: your own words for the language Mova translates into now.
struct GlossarySettings: View {
    @Environment(MacSession.self) private var session

    var body: some View {
        let entries = session.glossary.filter { $0.target == session.targetCode }
        Form {
            Section {
                if entries.isEmpty {
                    Text("No words yet. Add a character, a place or an item, and Mova always translates it your way.")
                        .foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.translation)
                            Text(entry.original).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Edit") { session.editGlossary(entry, in: .settings) }
                        Button("Remove", systemImage: "trash", role: .destructive) { session.removeFromGlossary(entry) }
                            .labelStyle(.iconOnly)
                    }
                }
                Button("Add a word…", systemImage: "plus") { session.addToGlossary(in: .settings) }
            } header: {
                Text("Words translated into \(MacSession.name(for: session.targetCode))")
            } footer: {
                Text("Used for text on the screen and for speech. Words for other languages are kept, and come back when you switch to them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .glossarySheet(session, in: .settings)
    }
}

/// Which window shows the glossary sheet.
enum GlossaryPlace { case main, settings }

extension View {
    func glossarySheet(_ session: MacSession, in place: GlossaryPlace) -> some View {
        sheet(item: Binding(get: { session.glossaryPlace == place ? session.glossaryDraft : nil },
                            set: { if $0 == nil { session.glossaryDraft = nil } })) { entry in
            GlossarySheet(entry: entry).environment(session)
        }
    }
}

struct GlossarySheet: View {
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State var entry: GlossaryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Glossary word")
                .font(.headline)
            Text("Keep only the name or word itself, without the rest of the sentence.")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("As written on the iPhone", text: $entry.original)
            TextField("In \(MacSession.name(for: entry.target))", text: $entry.translation)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    session.saveToGlossary(entry)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(ScreenChangeTracker.normalize(entry.original).isEmpty
                          || entry.translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 380)
    }
}
