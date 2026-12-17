import SwiftUI
import NeuralNotesCore

@MainActor
struct LibraryDestinationPicker: View {
    let model: LibraryViewModel
    @Binding var folderID: UUID?

    var body: some View {
        let missing = model.missingDestination(folderID)
        Picker("Cartella", selection: $folderID) {
            if missing { Text("Cartella eliminata").tag(folderID).disabled(true) }
            Text("Nessuna cartella").tag(nil as UUID?)
            ForEach(model.folderTree.rows, id: \.folder.id) { row in
                Text(model.folderTree.path(row.folder.id)).tag(Optional(row.folder.id))
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("libraryDestinationPicker")
        if missing {
            Label("La cartella è stata eliminata. Scegli una nuova destinazione.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }
    }
}

@MainActor
struct NotebookForm: View {
    let model: LibraryViewModel
    @State private var draft: LibraryNotebookDraft
    @Environment(\.dismiss) private var dismiss
    @State private var formError: String?
    @State private var template = PageTemplate()
    @FocusState private var nameFocused: Bool

    init(model: LibraryViewModel, notebook: Notebook? = nil) {
        self.model = model
        let colors = NotebookCover.allCases
        _draft = State(initialValue: LibraryNotebookDraft(notebook: notebook, currentFolderID: model.currentFolderID,
                                                         newCover: colors[model.notebooks.count % colors.count]))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Quaderno") {
                    TextField("Nome del quaderno", text: $draft.title)
                        .focused($nameFocused)
                        .accessibilityIdentifier("notebookNameField")
                        .onSubmit { save() }
                    LibraryDestinationPicker(model: model, folderID: $draft.folderID)
                }
                Section("Copertina") {
                    Picker("Colore", selection: $draft.cover) {
                        ForEach(NotebookCover.allCases, id: \.self) { value in
                            Label(value.title, systemImage: "book.closed.fill")
                                .foregroundStyle(value.color).tag(value)
                        }
                    }
                    .pickerStyle(.inline)
                }
                if draft.original == nil { PageTemplateControls(template: $template) }
            }
            .navigationTitle(draft.original == nil ? "Nuovo quaderno" : "Modifica quaderno")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salva", action: save).fontWeight(.semibold)
                        .disabled((try? LibraryName.validated(draft.title)) == nil || model.missingDestination(draft.folderID))
                        .accessibilityIdentifier("saveNotebookButton")
                }
            }
        }
        .interactiveDismissDisabled(!draft.title.isEmpty)
        .alert("Controlla le modifiche", isPresented: Binding(
            get: { formError != nil }, set: { if !$0 { formError = nil } })) {
                Button("OK", role: .cancel) { }
            } message: { Text(formError ?? "") }
        .onChange(of: currentNotebook) { _, latest in
            guard let latest else { return }
            var updated = draft
            if updated.reconcile(with: latest, tree: model.folderTree).isEmpty { draft = updated }
        }
        .task { await Task.yield(); if !Task.isCancelled { nameFocused = true } }
    }

    private var currentNotebook: Notebook? {
        guard let id = draft.original?.id else { return nil }
        return model.notebooks.first { $0.id == id }
    }

    private func save() {
        do {
            try model.saveNotebook(&draft, template: template)
            dismiss()
        } catch { formError = error.localizedDescription }
    }
}
