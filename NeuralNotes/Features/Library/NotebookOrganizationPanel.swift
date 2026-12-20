import SwiftUI
import NeuralNotesCore

@MainActor
struct NotebookOrganizationPanel: View {
    let library: LibraryViewModel
    let notebook: Notebook
    @Environment(\.dismiss) private var dismiss
    @State private var original: NotebookOrganization?
    @State private var value = NotebookOrganization()
    @State private var tags = ""
    @State private var busy = false
    @State private var issue: String?
    @State private var conflict: NotebookOrganization.TagConflict?

    var body: some View {
        let changes = draft
        NavigationStack {
            Form {
                if original != nil {
                    editor(changes)
                    if let conflict { conflictOptions(conflict) }
                    if let issue { Text(issue).foregroundStyle(.red) }
                    if busy { ProgressView("Salvataggio…") }
                } else if let issue {
                    Text(issue).foregroundStyle(.red)
                    Button("Riprova") { Task { await load() } }
                } else {
                    ProgressView("Carico i tag…")
                }
            }
            .navigationTitle("Organizza")
            .navigationBarTitleDisplayMode(.inline)
            .task { if original == nil { await load() } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annulla") { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salva", action: save)
                        .accessibilityIdentifier("saveOrganizationButton")
                        .disabled(original == nil || busy || conflict != nil || !changes.isValid)
                }
            }
        }
        .interactiveDismissDisabled(busy || (original != nil && changes != original))
    }

    private var draft: NotebookOrganization {
        var result = value
        // Preserve the exact spelling of imported tags if only a switch changed.
        if tags != original?.tags.joined(separator: ", ") {
            result.tags = NotebookOrganization.tags(from: tags)
        }
        return result
    }

    private func editor(_ changes: NotebookOrganization) -> some View {
        Section(notebook.title) {
            Toggle("In primo piano", isOn: $value.pinned)
            Toggle("Da organizzare nell’Inbox", isOn: $value.inbox)
                .accessibilityIdentifier("organizationInbox")
            TextField("Tag separati da virgole", text: $tags, axis: .vertical)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("organizationTags")
            if changes.tags.count > NotebookOrganization.maxTags {
                Label("Hai inserito \(changes.tags.count) tag. Riducili a \(NotebookOrganization.maxTags) per salvare.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).accessibilityIdentifier("organizationTagLimit")
            } else if !changes.isValid {
                Label("Usa una sola riga e al massimo \(NotebookOrganization.maxTagLength) caratteri per tag.",
                      systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else {
                Text("Fino a \(NotebookOrganization.maxTags) tag, \(NotebookOrganization.maxTagLength) caratteri ciascuno. I tag vengono salvati nel quaderno e inclusi nei backup.")
                    .font(.caption)
            }
        }
        .disabled(busy || conflict != nil)
    }

    private func conflictOptions(_ change: NotebookOrganization.TagConflict) -> some View {
        Section("I tag sono cambiati in un’altra finestra") {
            Text(change.current.isEmpty ? "Tutti i tag sono stati rimossi." : change.current.joined(separator: ", "))
            Button("Usa i tag già salvati") { resolve(change, keepDraft: false) }
            Button("Mantieni i miei tag") { resolve(change, keepDraft: true) }
        }
    }

    private func resolve(_ change: NotebookOrganization.TagConflict, keepDraft: Bool) {
        original?.tags = change.current
        value.tags = change.current
        if !keepDraft { tags = change.current.joined(separator: ", ") }
        conflict = nil
    }

    private func load() async {
        issue = nil
        do {
            let saved = try await library.workspace(notebook).notebookOrganization()
            guard !Task.isCancelled else { return }
            value = saved
            tags = saved.tags.joined(separator: ", ")
            original = saved
        } catch { issue = error.localizedDescription }
    }

    private func save() {
        let changes = draft
        guard let original, !busy, conflict == nil, changes.isValid else { return }
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do {
                try await library.setOrganization(changes, replacing: original, for: notebook)
                dismiss()
            } catch let change as NotebookOrganization.TagConflict {
                conflict = change
            } catch { issue = error.localizedDescription }
        }
    }
}
