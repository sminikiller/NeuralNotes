import Foundation
import Observation
import PencilKit
import NeuralNotesCore

enum LibraryScope: Hashable {
    case all, favorites, pinned, inbox, trash, folder(UUID), tag(String)
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case modified = "Ultima modifica", name = "Nome", created = "Data di creazione"
    var id: String { rawValue }
}

struct CatalogRecoveryItem: Identifiable {
    let notebook: Notebook
    let canRestore: Bool
    var id: UUID { notebook.id }
}

@MainActor @Observable
final class LibraryViewModel {
    private let repository: any LibraryRepository
    private(set) var notebooks: [Notebook] = []
    private(set) var folders: [LibraryFolder] = []
    private(set) var trash: [Notebook] = []
    var scope: LibraryScope? = .all
    var query = ""
    var sort = LibrarySort.modified
    var errorMessage: String?
    var integrityIssues: [String] = []
    private(set) var lastDeletedNotebook: Notebook?
    @ObservationIgnored private var loadedRevision: Int?
    var importing = false
    var coverRevision = 0
    var organization: [UUID: NotebookOrganization] = [:]
    // Appearance belongs to this library installation, not the SwiftData schema.
    var folderColors: [String: String] = UserDefaults.standard.dictionary(forKey: "library.folderColors") as? [String: String] ?? [:]
    func folderColor(_ id: UUID) -> NotebookCover? { folderColors[id.uuidString].flatMap(NotebookCover.init(rawValue:)) }
    func setFolderColor(_ color: NotebookCover?, id: UUID) {
        guard folders.contains(where: { $0.id == id }) else { return }
        folderColors[id.uuidString] = color?.rawValue
        UserDefaults.standard.set(folderColors, forKey: "library.folderColors")
    }
    var allTags: [String] { Array(Set(organization.values.flatMap(\.tags))).sorted() }
    var recentIDs: [UUID] = UserDefaults.standard.stringArray(forKey: "library.recentNotebookIDs")?.compactMap(UUID.init(uuidString:)) ?? []
    func recentNotebooks(in visible: [Notebook]) -> [Notebook] {
        guard !recentIDs.isEmpty, !visible.isEmpty else { return [] }
        let available = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
        return Array(recentIDs.lazy.compactMap { available[$0] }.prefix(5))
    }
    func markOpened(_ notebook: Notebook) {
        recentIDs.removeAll { $0 == notebook.id }; recentIDs.insert(notebook.id, at: 0); recentIDs = Array(recentIDs.prefix(12))
        UserDefaults.standard.set(recentIDs.map(\.uuidString), forKey: "library.recentNotebookIDs")
    }

    init(repository: any LibraryRepository) { self.repository = repository }

    var currentFolderID: UUID? {
        if case .folder(let id) = scope ?? .all { return id }
        return nil
    }

    var title: String {
        switch scope ?? .all {
        case .all: return "La tua libreria"
        case .favorites: return "Preferiti"
        case .pinned: return "In primo piano"
        case .inbox: return "Inbox"
        case .tag(let tag): return "#" + tag
        case .trash: return "Cestino"
        case .folder(let id): return folders.first { $0.id == id }?.title ?? "Cartella"
        }
    }

    var visibleNotebooks: [Notebook] {
        (scope == .trash ? trash : notebooks).filter { notebook in
            let inScope: Bool
            switch scope ?? .all {
            case .all: inScope = true
            case .favorites: inScope = notebook.isFavorite
            case .pinned: inScope = organization[notebook.id]?.pinned == true
            case .inbox: inScope = organization[notebook.id]?.inbox == true
            case .tag(let tag): inScope = organization[notebook.id]?.tags.contains(tag) == true
            case .trash: inScope = true
            case .folder(let id): inScope = notebook.folderID == id
            }
            return inScope && (query.isEmpty || notebook.title.localizedStandardContains(query) || (organization[notebook.id]?.tags.contains(where: { $0.localizedStandardContains(query) }) == true))
        }.sorted { lhs, rhs in
            let leftPinned = organization[lhs.id]?.pinned == true, rightPinned = organization[rhs.id]?.pinned == true
            if leftPinned != rightPinned { return leftPinned }
            switch sort {
            case .name:
                let order = lhs.title.localizedStandardCompare(rhs.title)
                return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
            case .modified: return lhs.updatedAt == rhs.updatedAt ? lhs.id.uuidString < rhs.id.uuidString : lhs.updatedAt > rhs.updatedAt
            case .created: return lhs.createdAt == rhs.createdAt ? lhs.id.uuidString < rhs.id.uuidString : lhs.createdAt > rhs.createdAt
            }
        }
    }

    var folderRows: [(folder: LibraryFolder, depth: Int)] {
        var result: [(LibraryFolder, Int)] = []
        var visited = Set<UUID>()
        func appendChildren(of parent: UUID?, depth: Int) {
            for folder in folders where folder.parentID == parent && !visited.contains(folder.id) {
                visited.insert(folder.id)
                result.append((folder, depth))
                appendChildren(of: folder.id, depth: depth + 1)
            }
        }
        appendChildren(of: nil, depth: 0)
        return result
    }

    func reload() throws {
        let newNotebooks = try repository.notebooks()
        let newFolders = try repository.folders()
        let deleted = try repository.trashedNotebooks()
        notebooks = newNotebooks
        folders = newFolders
        folderColors = UserDefaults.standard.dictionary(forKey: "library.folderColors") as? [String: String] ?? [:]
        trash = deleted
        // Keep undo tied to this deletion, even if another window restores
        // and then deletes the same notebook again before this window refreshes.
        if let lastDeletedNotebook, !deleted.contains(lastDeletedNotebook) {
            self.lastDeletedNotebook = nil
        }
        loadedRevision = LibraryRevision.shared.value
    }

    @discardableResult
    func refresh(force: Bool = false) -> Bool {
        guard force || loadedRevision != LibraryRevision.shared.value else { return true }
        do { try reload(); return true }
        catch { errorMessage = error.localizedDescription; return false }
    }

    @discardableResult
    func perform(_ action: () throws -> Void) -> Bool {
        do { try action(); try reload(); return true }
        catch { errorMessage = error.localizedDescription; return false }
    }

    func create(title: String, cover: NotebookCover, folderID: UUID?, template: PageTemplate? = nil) -> Bool {
        perform {
            _ = try repository.createNotebook(title: title, folderID: folderID, cover: cover, template: template)
            // Keep the new notebook visible even when creation started from Favorites/search.
            scope = folderID.map(LibraryScope.folder) ?? .all
            query = ""
        }
    }

    func update(_ notebook: Notebook, title: String, cover: NotebookCover, folderID: UUID?) -> Bool {
        perform { try repository.updateNotebook(id: notebook.id, title: title, folderID: folderID, cover: cover) }
    }

    func loadOrganization() async {
        let books = notebooks, live = Set(books.map(\.id))
        var values = organization.filter { live.contains($0.key) }
        for book in books {
            guard !Task.isCancelled else { return }
            if let workspace = try? workspace(book), let catalog = try? await workspace.catalog() { values[book.id] = catalog.organization ?? NotebookOrganization() }
        }
        guard !Task.isCancelled else { return }; organization = values
    }
    func setOrganization(_ value: NotebookOrganization, for book: Notebook) async -> Bool {
        do {
            try await workspace(book).setOrganization(value); organization[book.id] = value
            try repository.touchNotebook(id: book.id); try reload(); return true
        } catch { errorMessage = error.localizedDescription; return false }
    }
    func togglePinned(_ book: Notebook) async {
        var value = organization[book.id] ?? NotebookOrganization(); value.pinned.toggle()
        _ = await setOrganization(value, for: book)
    }
    func createQuickNote(title: String? = nil, initialText: String? = nil) async -> Notebook? {
        do {
            guard (initialText?.count ?? 0) <= 100_000 else { throw WorkspaceFailure.oversizedImport }
            let book = try repository.createNotebook(title: title ?? "Nota \(Date().formatted(date: .abbreviated, time: .shortened))", folderID: nil, cover: .sand, template: PageTemplate())
            var value = NotebookOrganization(); value.inbox = true
            let document = try workspace(book)
            try await document.setOrganization(value); organization[book.id] = value
            if let initialText, !initialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard initialText.count <= 100_000 else { throw WorkspaceFailure.oversizedImport }
                var page = try await document.addDefaultPage(); page.texts = [TextElement(text: initialText)]; page.revision += 1
                _ = try await document.save(page, drawing: PKDrawing().dataRepresentation())
                try repository.touchNotebook(id: book.id)
            }
            try reload(); scope = .inbox; query = ""; return book
        } catch { errorMessage = error.localizedDescription; return nil }
    }

    func toggleFavorite(_ notebook: Notebook) {
        perform { try repository.setFavorite(id: notebook.id, isFavorite: !notebook.isFavorite) }
    }

    func duplicate(_ notebook: Notebook) async {
        do {
            _ = try await repository.duplicateNotebook(id: notebook.id)
            scope = notebook.folderID.map(LibraryScope.folder) ?? .all
            query = ""
            try reload()
        } catch { errorMessage = error.localizedDescription }
    }

    func importNotebook(from url: URL) async {
        guard !importing else { return }
        do { try await importFile(url) }
        catch { errorMessage = error.localizedDescription }
    }

    func restoreNativeBackup(from url: URL) async throws {
        guard url.pathExtension.lowercased() == "nnbackup" else { throw LibraryFailure.corruptDocument }
        try await importFile(url)
    }

    private func importFile(_ url: URL) async throws {
        guard !importing else { throw LibraryFailure.recoveryRequired("Un’importazione è già in corso.") }
        importing = true; defer { importing = false }
        let notebook = try await repository.importNotebook(from: url, folderID: currentFolderID)
        scope = notebook.folderID.map(LibraryScope.folder) ?? .all; query = ""
        try reload()
    }

    func delete(_ notebook: Notebook) {
        guard perform({ try repository.deleteNotebook(id: notebook.id) }) else { return }
        lastDeletedNotebook = trash.first { $0.id == notebook.id }
    }

    func restore(_ deleted: Notebook) {
        // A tap can arrive before SwiftUI delivers the other window’s revision.
        guard refresh(), trash.contains(deleted) else { return }
        perform { try repository.restoreNotebook(id: deleted.id) }
    }

    func createFolder(title: String, parentID: UUID?) -> Bool {
        perform { try repository.createFolder(title: title, parentID: parentID) }
    }

    func renameFolder(_ folder: LibraryFolder, title: String) -> Bool {
        perform { try repository.renameFolder(id: folder.id, title: title) }
    }

    func deleteFolder(_ folder: LibraryFolder) {
        perform {
            try repository.deleteFolder(id: folder.id)
            if currentFolderID == folder.id { scope = .all }
        }
    }

    func open(_ notebook: Notebook) throws -> DocumentManifest {
        try repository.openNotebook(id: notebook.id)
    }

    func workspace(_ notebook: Notebook) throws -> DocumentWorkspace { try repository.workspace(id: notebook.id) }
    func installCloudArchive(_ url: URL, expectedLocal: String?, expectedRemote: String,
                             validateSession: () throws -> Void = {}) async throws -> Notebook {
        guard let native = repository as? SwiftDataLibraryRepository else { throw LibraryFailure.missingItem }
        let book = try await native.installCloudArchive(url, expectedLocal: expectedLocal, expectedRemote: expectedRemote, validateSession: validateSession)
        try reload()
        return book
    }
    func recoverablePackages() throws -> [URL] { try repository.recoverablePackages() }
    func recoverLocalIndexIfEmpty() async {
        do {
            guard try repository.notebooks().isEmpty else { return }
            let urls = try repository.recoverablePackages()
            for url in urls {
                do { try await repository.recoverPackage(url) }
                catch { integrityIssues.append("Recupero \(url.lastPathComponent): \(error.localizedDescription)") }
            }
            try reload()
        } catch { integrityIssues.append(error.localizedDescription) }
    }
    func importRecoveryFolder(_ root: URL) async throws -> (imported: Int, failures: [String]) {
        let scoped = root.startAccessingSecurityScopedResource(); defer { if scoped { root.stopAccessingSecurityScopedResource() } }
        let urls = try await Task.detached(priority: .utility) {
            try CoordinatedFileAccess.read(root) { try NativeRecoveryScan.packages(in: $0) }
        }.value
        var imported = 0, failures: [String] = []
        for url in urls {
            try Task.checkCancellation()
            do { _ = try await repository.importNotebook(from: url, folderID: nil); imported += 1 }
            catch { failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        try reload(); return (imported, failures)
    }
    func recover(_ url: URL) async throws { try await repository.recoverPackage(url); try reload() }
    func damagedNotebooks() -> [Notebook] { notebooks.filter { (try? repository.openNotebook(id: $0.id)) == nil } }
    func repair(_ notebook: Notebook) throws { try repository.repairNotebookIndex(id: notebook.id); try reload() }
    func catalogRecoveryItems() async -> [CatalogRecoveryItem] {
        var items: [CatalogRecoveryItem] = []
        for notebook in notebooks {
            guard let workspace = try? repository.workspace(id: notebook.id),
                  let status = try? await workspace.catalogRecoveryStatus(), status.needsRecovery else { continue }
            items.append(CatalogRecoveryItem(notebook: notebook, canRestore: status.canRestore))
        }
        return items
    }
    func repairCatalog(_ notebook: Notebook) async throws {
        guard !EditorLeases.shared.isOpen(notebook.documentID) else {
            throw LibraryFailure.recoveryRequired("Chiudi il quaderno nelle finestre prima del recupero.")
        }
        try await repository.workspace(id: notebook.id).restorePreviousCatalog()
        try reload()
    }

    func didEdit(_ notebook: Notebook) {
        perform { try repository.touchNotebook(id: notebook.id) }
    }

    func notebooksInFolderTree(_ id: UUID) -> [Notebook] {
        var ids: Set<UUID> = [id]
        var previousCount = 0
        while previousCount != ids.count {
            previousCount = ids.count
            for folder in folders where folder.parentID.map({ ids.contains($0) }) == true { ids.insert(folder.id) }
        }
        return notebooks.filter { $0.folderID.map { ids.contains($0) } == true }
    }
}
