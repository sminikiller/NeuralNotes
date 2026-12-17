import SwiftUI
import NeuralNotesCore

@MainActor
struct FolderForm: View {
    let model: LibraryViewModel
    @State private var folder: LibraryFolder?
    @State private var parentID: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var formError: String?

    init(model: LibraryViewModel, folder: LibraryFolder?, parentID: UUID?) {
        self.model = model
        _folder = State(initialValue: folder)
        _parentID = State(initialValue: parentID)
        _title = State(initialValue: folder?.title ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Nome della cartella", text: $title)
                    .accessibilityIdentifier("folderNameField")
                if folder == nil {
                    LibraryDestinationPicker(model: model, folderID: $parentID)
                }
                if let formError { Text(formError).foregroundStyle(.red) }
            }
            .navigationTitle(folder == nil ? "Nuova cartella" : "Rinomina cartella")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salva") {
                        let success = folder.map { model.renameFolder($0, title: title) }
                            ?? model.createFolder(title: title, parentID: parentID)
                        if success { dismiss() }
                        else {
                            formError = model.errorMessage
                            model.errorMessage = nil
                            if let folder, let current = model.folderTree[folder.id] { self.folder = current }
                        }
                    }
                    .disabled((try? LibraryName.validated(title)) == nil || model.missingDestination(parentID))
                    .accessibilityIdentifier("saveFolderButton")
                }
            }
        }
    }
}
