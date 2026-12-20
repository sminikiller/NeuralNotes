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

/// One snapshot for sidebar order, destination menus and subtree searches.
/// Building the flat list must not repeatedly scan all folders or recurse on deep trees.
struct LibraryFolderTree {
    let folders: [LibraryFolder]
    private let byID: [UUID: LibraryFolder]
    private let children: [UUID?: [LibraryFolder]]
    let rows: [(folder: LibraryFolder, depth: Int)]

    init(_ folders: [LibraryFolder] = []) {
        self.folders = folders
        byID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let groups = Dictionary(grouping: folders, by: \.parentID)
        children = groups
        var stack = (groups[nil] ?? []).reversed().map { ($0, 0) }
        var result: [(LibraryFolder, Int)] = []
        var visited = Set<UUID>()
        while let (folder, depth) = stack.popLast() {
            guard visited.insert(folder.id).inserted else { continue }
            result.append((folder, depth))
            for child in (groups[folder.id] ?? []).reversed() { stack.append((child, depth + 1)) }
        }
        rows = result
    }

    subscript(id: UUID) -> LibraryFolder? { byID[id] }

    func path(_ id: UUID) -> String {
        var titles: [String] = []
        var current = byID[id]
        var visited = Set<UUID>()
        while let folder = current, visited.insert(folder.id).inserted {
            titles.append(folder.title)
            current = folder.parentID.flatMap { byID[$0] }
        }
        return titles.reversed().joined(separator: " › ")
    }

    func survivingAncestor(of id: UUID, in next: Self) -> UUID? {
        var candidate: UUID? = id
        var visited = Set<UUID>()
        while let current = candidate, visited.insert(current).inserted {
            if next[current] != nil { return current }
            candidate = byID[current]?.parentID
        }
        return nil
    }

    func subtree(_ id: UUID) -> Set<UUID> {
        guard byID[id] != nil else { return [] }
        var ids = Set<UUID>(), pending = [id]
        while let next = pending.popLast() {
            guard ids.insert(next).inserted else { continue }
            for child in children[next] ?? [] { pending.append(child.id) }
        }
        return ids
    }
}

/// Keep the initial values with the form. SwiftUI can supply a newer notebook to
/// the sheet while its text field and pickers still contain the original values.
struct LibraryNotebookDraft {
    private(set) var original: Notebook?
    var title: String
    var folderID: UUID?
    var cover: NotebookCover

    init(notebook: Notebook?, currentFolderID: UUID?, newCover: NotebookCover) {
        original = notebook
        title = notebook?.title ?? ""
        folderID = notebook == nil ? currentFolderID : notebook?.folderID
        cover = notebook?.cover ?? newCover
    }

    /// Retain explicit edits and report the current values of conflicting fields.
    mutating func reconcile(with latest: Notebook, tree: LibraryFolderTree) -> [String] {
        guard let old = original, latest.id == old.id else { return [] }
        var conflicts: [String] = []
        if title == old.title { title = latest.title }
        else if latest.title != old.title && latest.title != title { conflicts.append("Nome attuale «\(latest.title)»") }
        if cover == old.cover { cover = latest.cover }
        else if latest.cover != old.cover && latest.cover != cover { conflicts.append("Copertina attuale «\(latest.cover.title)»") }
        if folderID == old.folderID { folderID = latest.folderID }
        else if latest.folderID != old.folderID && latest.folderID != folderID {
            let path = latest.folderID.map { tree.path($0) } ?? "Nessuna cartella"
            conflicts.append("Destinazione attuale «\(path)»")
        }
        original = latest
        return conflicts
    }
}

struct LibraryFormIssue: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Colors and the recent list belong to the installation. Windows share them,
/// but keep independent selections, searches and notebook drafts.
@MainActor @Observable
final class LibraryPreferences {
    static let shared = LibraryPreferences(defaults: .standard)
    private let defaults: UserDefaults
    private(set) var colors: [String: String]
    var recentIDs: [UUID]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        colors = defaults.dictionary(forKey: "library.folderColors") as? [String: String] ?? [:]
        recentIDs = defaults.stringArray(forKey: "library.recentNotebookIDs")?.compactMap(UUID.init(uuidString:)) ?? []
    }

    func setColor(_ color: NotebookCover?, id: UUID) {
        colors[id.uuidString] = color?.rawValue
        defaults.set(colors, forKey: "library.folderColors")
    }

    func markOpened(_ id: UUID) {
        recentIDs = [id] + Array(recentIDs.lazy.filter { $0 != id }.prefix(11))
        defaults.set(recentIDs.map(\.uuidString), forKey: "library.recentNotebookIDs")
    }
}

@MainActor @Observable
final class LibraryViewModel {
    private let repository: any LibraryRepository
    private(set) var notebooks: [Notebook] = []
    private(set) var folderTree = LibraryFolderTree()
    var folders: [LibraryFolder] { folderTree.folders }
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
    private let preferences: LibraryPreferences
    func folderColor(_ id: UUID) -> NotebookCover? {
        preferences.colors[id.uuidString].flatMap(NotebookCover.init(rawValue:))
    }

    func setFolderColor(_ color: NotebookCover?, id: UUID) {
        guard folderTree[id] != nil else { return }
        preferences.setColor(color, id: id)
    }
    var allTags: [String] { Array(Set(organization.values.flatMap(\.tags))).sorted() }
    var recentIDs: [UUID] {
        get { preferences.recentIDs }
        set { preferences.recentIDs = newValue }
    }
    func recentNotebooks(in visible: [Notebook]) -> [Notebook] {
        guard !recentIDs.isEmpty, !visible.isEmpty else { return [] }
        let available = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
        return Array(recentIDs.lazy.compactMap { available[$0] }.prefix(5))
    }
    func markOpened(_ notebook: Notebook) { preferences.markOpened(notebook.id) }

    init(repository: any LibraryRepository, preferences: LibraryPreferences? = nil) {
        self.repository = repository
        self.preferences = preferences ?? .shared
    }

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
        case .folder(let id): return folderTree[id]?.title ?? "Cartella"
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

    func missingDestination(_ id: UUID?) -> Bool {
        guard let id else { return false }
        return folderTree[id] == nil
    }

    func reload() throws {
        let newNotebooks = try repository.notebooks()
        let newFolders = try repository.folders()
        let deleted = try repository.trashedNotebooks()
        notebooks = newNotebooks
        if newFolders != folders {
            let next = LibraryFolderTree(newFolders)
            // The previous tree is the only record of a removed folder's ancestors.
            if let id = currentFolderID, next[id] == nil {
                scope = folderTree.survivingAncestor(of: id, in: next).map(LibraryScope.folder) ?? .all
            }
            folderTree = next
        } else if missingDestination(currentFolderID) {
            scope = .all
        }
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

    func saveNotebook(_ draft: inout LibraryNotebookDraft, template: PageTemplate? = nil) throws {
        draft.title = try LibraryName.validated(draft.title)
        if loadedRevision != LibraryRevision.shared.value { try reload() }
        if let original = draft.original {
            guard let current = notebooks.first(where: { $0.id == original.id }) else {
                throw LibraryFailure.missingItem
            }
            let conflicts = draft.reconcile(with: current, tree: folderTree)
            if !conflicts.isEmpty {
                throw LibraryFormIssue(message: "Il quaderno è cambiato in un’altra finestra.\n"
                    + conflicts.joined(separator: "\n")
                    + "\nControlla i campi prima di salvare di nuovo. Le tue modifiche sono ancora nel modulo.")
            }
        }
        guard !missingDestination(draft.folderID) else {
            throw LibraryFormIssue(message: "La cartella è stata eliminata. Scegli una nuova destinazione.")
        }
        if let notebook = draft.original {
            try repository.updateNotebook(id: notebook.id, title: draft.title, folderID: draft.folderID, cover: draft.cover)
        } else {
            let created = try repository.createNotebook(title: draft.title, folderID: draft.folderID, cover: draft.cover, template: template)
            draft = LibraryNotebookDraft(notebook: created, currentFolderID: nil, newCover: created.cover)
            scope = created.folderID.map(LibraryScope.folder) ?? .all
            query = ""
        }
        try reload()
    }

    func loadOrganization() async {
        let books = notebooks, live = Set(books.map(\.id))
        var values = organization.filter { live.contains($0.key) }
        for book in books {
            guard !Task.isCancelled else { return }
            if let value = try? await workspace(book).notebookOrganization() { values[book.id] = value }
        }
        // A pin or a save can finish while this pass is reading other notebooks.
        guard !Task.isCancelled, books == notebooks else { return }
        organization = values
    }

    private func didSaveOrganization(_ saved: NotebookOrganization, for book: Notebook) throws {
        try repository.touchNotebook(id: book.id)
        organization[book.id] = saved
        try reload()
    }

    func setOrganization(_ draft: NotebookOrganization, replacing original: NotebookOrganization, for book: Notebook) async throws {
        let saved = try await workspace(book).setOrganization(draft, replacing: original)
        try didSaveOrganization(saved, for: book)
    }

    func setPinned(_ pinned: Bool, for book: Notebook) async {
        do {
            let saved = try await workspace(book).setPinned(pinned)
            try didSaveOrganization(saved, for: book)
        } catch { errorMessage = error.localizedDescription }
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
            let copy = try await repository.duplicateNotebook(id: notebook.id)
            scope = copy.folderID.map(LibraryScope.folder) ?? .all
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
        // The file picker can return before the other scene's revision notification.
        if loadedRevision != LibraryRevision.shared.value { try reload() }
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
        guard refresh() else { return false }
        guard !missingDestination(parentID) else {
            errorMessage = "La cartella è stata eliminata. Scegli una nuova destinazione."
            return false
        }
        return perform { try repository.createFolder(title: title, parentID: parentID) }
    }

    func renameFolder(_ folder: LibraryFolder, title: String) -> Bool {
        guard refresh() else { return false }
        guard let current = folderTree[folder.id] else {
            errorMessage = LibraryFailure.missingItem.localizedDescription
            return false
        }
        guard current.title == folder.title || current.title == title else {
            errorMessage = "La cartella ora si chiama «\(current.title)». Controlla il nome prima di salvare di nuovo."
            return false
        }
        return perform { try repository.renameFolder(id: folder.id, title: title) }
    }

    func deleteFolder(_ folder: LibraryFolder) {
        perform { try repository.deleteFolder(id: folder.id) }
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
        let ids = folderTree.subtree(id)
        return notebooks.filter { $0.folderID.map { ids.contains($0) } == true }
    }
}
