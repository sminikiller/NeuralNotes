import XCTest
import SwiftData
import SwiftUI
import UIKit
import PDFKit
import NeuralNotesCore
@testable import NeuralNotes

final class LibraryPersistenceTests: XCTestCase {
    @MainActor
    func testNotebookStorageCaptionWrapsAtGridWidthAndWithLargerText() {
        let conflict = NotebookCloudBadge(title: "Conflitto · versioni conservate", icon: "exclamationmark.icloud", conflict: true)
        let local = NotebookCloudBadge(title: "Solo sull’iPad", icon: "internaldrive")
        let updated = Date(timeIntervalSince1970: 1_798_000_000)
        @MainActor func measure(_ status: NotebookCloudBadge, width: CGFloat, type: DynamicTypeSize) -> CGSize {
            let caption = status.withModificationDate(updated).environment(\.dynamicTypeSize, type)
            let hosting = UIHostingController(rootView: caption)
            let size = hosting.sizeThatFits(in: CGSize(width: width, height: 900))
            XCTAssertGreaterThan(size.height, 0)
            XCTAssertLessThanOrEqual(size.width, width + 1)
            return size
        }
        // The narrowest grid cell is 150 pt, including 4 pt on each side.
        let wide = measure(local, width: 420, type: .large)
        let narrow = measure(local, width: 142, type: .large)
        let wrapped = measure(conflict, width: 142, type: .large)
        let accessible = measure(conflict, width: 142, type: .accessibility2)
        XCTAssertGreaterThan(narrow.height, wide.height)
        XCTAssertGreaterThan(wrapped.height, narrow.height)
        XCTAssertGreaterThan(accessible.height, wrapped.height)
    }

    @MainActor
    func testRestoringFromTrashClearsOnlyTheMatchingUndoAndPreservesBothDocuments() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root), library = LibraryViewModel(repository: repo)
        let first = try repo.createNotebook(title: "Fisica", folderID: nil, cover: .sand)
        let second = try repo.createNotebook(title: "Fisica", folderID: nil, cover: .lagoon)
        try library.reload()
        library.delete(first)
        let deletedFirst = try XCTUnwrap(library.lastDeletedNotebook)
        library.delete(second)
        let deletedSecond = try XCTUnwrap(library.lastDeletedNotebook)
        XCTAssertEqual(deletedSecond.id, second.id)
        library.restore(deletedFirst)
        XCTAssertEqual(library.lastDeletedNotebook, deletedSecond)
        XCTAssertEqual(library.trash, [deletedSecond])
        library.restore(deletedSecond)
        XCTAssertNil(library.lastDeletedNotebook)
        XCTAssertTrue(library.trash.isEmpty)
        library.restore(deletedSecond)
        XCTAssertNil(library.errorMessage)
        XCTAssertEqual(library.notebooks.count, 2)
        for book in [first, second] {
            XCTAssertEqual(try repo.openNotebook(id: book.id).documentID, book.documentID)
        }
    }

    @MainActor
    func testAnotherWindowRestoresBeforeAnUndoTapOrRefresh() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root), library = LibraryViewModel(repository: repo)
        let other = LibraryViewModel(repository: repo)
        let book = try repo.createNotebook(title: "Chimica", folderID: nil, cover: .sand)
        try library.reload()
        for tapBeforeRefresh in [true, false] {
            library.delete(book)
            let deleted = try XCTUnwrap(library.lastDeletedNotebook)
            try other.reload()
            other.restore(try XCTUnwrap(other.trash.first))
            XCTAssertNil(other.errorMessage)
            if tapBeforeRefresh { library.restore(deleted) }
            else { XCTAssertTrue(library.refresh()) }
            XCTAssertNil(library.errorMessage)
            XCTAssertNil(library.lastDeletedNotebook)
            XCTAssertTrue(library.trash.isEmpty)
            XCTAssertEqual(library.notebooks.map(\.documentID), [book.documentID])
        }
    }

    @MainActor
    func testStaleUndoDoesNotReverseANewerDeletionInAnotherWindow() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root), library = LibraryViewModel(repository: repo)
        let other = LibraryViewModel(repository: repo)
        let book = try repo.createNotebook(title: "Fisica", folderID: nil, cover: .lagoon)
        library.delete(book)
        let old = try XCTUnwrap(library.lastDeletedNotebook)
        try other.reload()
        other.restore(try XCTUnwrap(other.trash.first))
        other.delete(try XCTUnwrap(other.notebooks.first))
        let current = try XCTUnwrap(other.lastDeletedNotebook)
        XCTAssertNotEqual(old.updatedAt, current.updatedAt)
        library.restore(old)
        XCTAssertNil(library.lastDeletedNotebook)
        XCTAssertNil(library.errorMessage)
        XCTAssertEqual(library.trash, [current])
        XCTAssertTrue(library.notebooks.isEmpty)
        other.restore(current)
        XCTAssertEqual(try repo.openNotebook(id: book.id).documentID, book.documentID)
    }

    @MainActor
    func testFolderRemovalAcrossWindowsKeepsTheSurvivingPathAndQueryByID() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root), first = LibraryViewModel(repository: repo)
        let second = LibraryViewModel(repository: repo)
        try repo.createFolder(title: "Università", parentID: nil)
        let university = try XCTUnwrap(repo.folders().first)
        try repo.createFolder(title: "Primo anno", parentID: university.id)
        let year = try XCTUnwrap(repo.folders().first { $0.parentID == university.id })
        try repo.createFolder(title: "Esami", parentID: year.id)
        let selected = try XCTUnwrap(repo.folders().first { $0.parentID == year.id })
        let correct = try repo.createNotebook(title: "Analisi", folderID: university.id, cover: .sand)
        _ = try repo.createNotebook(title: "Storia", folderID: university.id, cover: .lagoon)
        try repo.createFolder(title: "Esami", parentID: nil)
        let other = try XCTUnwrap(repo.folders().first { $0.title == "Esami" && $0.parentID == nil })
        _ = try repo.createNotebook(title: "Analisi", folderID: other.id, cover: .lagoon)
        try first.reload()
        try second.reload()
        first.scope = .folder(selected.id)
        second.scope = first.scope
        first.query = "analisi"
        XCTAssertEqual(first.folderTree.path(selected.id), "Università › Primo anno › Esami")
        XCTAssertEqual(first.folderTree.path(other.id), "Esami")
        second.deleteFolder(selected)
        XCTAssertEqual(second.scope, .folder(year.id))
        second.deleteFolder(year)
        XCTAssertEqual(second.scope, .folder(university.id))
        XCTAssertTrue(first.refresh())
        XCTAssertEqual(first.scope, .folder(university.id))
        XCTAssertEqual(first.title, "Università")
        XCTAssertEqual(first.query, "analisi")
        XCTAssertEqual(first.visibleNotebooks.map(\.id), [correct.id])
        var draft = LibraryNotebookDraft(notebook: nil, currentFolderID: first.currentFolderID, newCover: .sand)
        draft.title = "Appunti"
        try first.saveNotebook(&draft)
        XCTAssertEqual(try repo.notebooks().first { $0.title == "Appunti" }?.folderID, university.id)
        XCTAssertTrue(first.query.isEmpty)
        XCTAssertNil(first.errorMessage)
    }

    @MainActor
    func testRemovedDestinationRequiresAChoiceAndKeepsTheDraft() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root), library = LibraryViewModel(repository: repo)
        try repo.createFolder(title: "Bozze", parentID: nil)
        try library.reload()
        let folder = try XCTUnwrap(library.folders.first)
        library.scope = .folder(folder.id)
        var draft = LibraryNotebookDraft(notebook: nil, currentFolderID: folder.id, newCover: .terracotta)
        draft.title = "Lezioni"
        try repo.deleteFolder(id: folder.id)
        try repo.createFolder(title: "Bozze", parentID: nil)
        XCTAssertThrowsError(try library.saveNotebook(&draft)) { XCTAssertTrue($0 is LibraryFormIssue) }
        XCTAssertEqual(library.scope, .all)
        XCTAssertTrue(library.missingDestination(draft.folderID))
        XCTAssertTrue(try repo.notebooks().isEmpty)
        XCTAssertNil(draft.original)
        XCTAssertEqual(draft.title, "Lezioni")
        XCTAssertEqual(draft.folderID, folder.id)
        XCTAssertEqual(draft.cover, .terracotta)
        XCTAssertFalse(library.createFolder(title: "Sotto", parentID: folder.id))
        XCTAssertEqual(try repo.folders().count, 1)
        let replacement = try XCTUnwrap(library.folders.first)
        draft.folderID = replacement.id
        try library.saveNotebook(&draft)
        XCTAssertEqual(library.currentFolderID, replacement.id)
        XCTAssertEqual(library.visibleNotebooks.map(\.title), ["Lezioni"])
        XCTAssertEqual(try repo.notebooks().count, 1)
    }

    @MainActor
    func testNotebookRenamePreservesAnotherWindowsMoveAndCoverBeforeOrAfterRefresh() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root), library = LibraryViewModel(repository: repo)
        try repo.createFolder(title: "Corso", parentID: nil)
        let folder = try XCTUnwrap(repo.folders().first)
        library.scope = .folder(folder.id)
        for refreshed in [true, false] {
            let book = try repo.createNotebook(title: "Chimica", folderID: nil, cover: .sand)
            try library.reload()
            var draft = LibraryNotebookDraft(notebook: book, currentFolderID: library.currentFolderID, newCover: .sand)
            XCTAssertNil(draft.folderID)
            draft.title = "Chimica II"
            try repo.updateNotebook(id: book.id, title: book.title, folderID: folder.id, cover: .lavender)
            if refreshed { XCTAssertTrue(library.refresh()) }
            try library.saveNotebook(&draft)
            let saved = try XCTUnwrap(repo.notebooks().first { $0.id == book.id })
            XCTAssertEqual(saved.title, "Chimica II")
            XCTAssertEqual(saved.folderID, folder.id)
            XCTAssertEqual(saved.cover, .lavender)
            XCTAssertEqual(try repo.openNotebook(id: saved.id).documentID, book.documentID)
        }
    }

    @MainActor
    func testConcurrentMovesAndRenamesKeepNewerValuesUntilReviewed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root), library = LibraryViewModel(repository: repo)
        try repo.createFolder(title: "A", parentID: nil)
        try repo.createFolder(title: "B", parentID: nil)
        let first = try XCTUnwrap(repo.folders().first { $0.title == "A" })
        let second = try XCTUnwrap(repo.folders().first { $0.title == "B" })
        let book = try repo.createNotebook(title: "Lezione", folderID: nil, cover: .sand)
        try library.reload()
        var draft = LibraryNotebookDraft(notebook: book, currentFolderID: nil, newCover: .midnight)
        draft.folderID = first.id
        draft.title = "Matematica"
        try repo.updateNotebook(id: book.id, title: "Fisica", folderID: second.id, cover: .terracotta)
        XCTAssertThrowsError(try library.saveNotebook(&draft)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Fisica"))
            XCTAssertTrue(error.localizedDescription.contains("«B»"))
        }
        let unchanged = try XCTUnwrap(repo.notebooks().first)
        XCTAssertEqual(unchanged.title, "Fisica")
        XCTAssertEqual(unchanged.folderID, second.id)
        XCTAssertEqual(draft.title, "Matematica")
        XCTAssertEqual(draft.folderID, first.id)
        XCTAssertEqual(draft.cover, .terracotta)
        draft.folderID = second.id
        try library.saveNotebook(&draft)
        XCTAssertEqual(try repo.notebooks().first?.title, "Matematica")
        XCTAssertEqual(try repo.notebooks().first?.folderID, second.id)
        try repo.renameFolder(id: first.id, title: "Archivio")
        XCTAssertFalse(library.renameFolder(first, title: "Vecchio"))
        XCTAssertEqual(try repo.folders().first { $0.id == first.id }?.title, "Archivio")
        try repo.deleteNotebook(id: book.id)
        XCTAssertThrowsError(try library.saveNotebook(&draft))
        XCTAssertTrue(try repo.notebooks().isEmpty)
        XCTAssertEqual(try repo.trashedNotebooks().first?.documentID, book.documentID)
    }

    @MainActor
    func testImportedPDFAfterFolderRemovalAndDuplicateAfterMoveAppearInTheirActualFolders() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root), library = LibraryViewModel(repository: repo)
        try repo.createFolder(title: "Corso", parentID: nil)
        let parent = try XCTUnwrap(repo.folders().first)
        try repo.createFolder(title: "Esami", parentID: parent.id)
        let child = try XCTUnwrap(repo.folders().first { $0.parentID == parent.id })
        try library.reload()
        library.scope = .folder(child.id)
        let source = root.appendingPathComponent("Esame.pdf")
        let bytes = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400)).pdfData { $0.beginPage() }
        try bytes.write(to: source)
        try repo.deleteFolder(id: child.id)
        await library.importNotebook(from: source)
        XCTAssertNil(library.errorMessage)
        XCTAssertEqual(library.currentFolderID, parent.id)
        let beforeMove = try XCTUnwrap(library.visibleNotebooks.first)
        XCTAssertEqual(beforeMove.folderID, parent.id)
        try repo.updateNotebook(id: beforeMove.id, title: beforeMove.title, folderID: nil, cover: beforeMove.cover)
        await library.duplicate(beforeMove)
        XCTAssertNil(library.errorMessage)
        XCTAssertEqual(library.scope, .all)
        XCTAssertEqual(library.visibleNotebooks.count, 2)
        XCTAssertTrue(library.visibleNotebooks.allSatisfy { $0.folderID == nil })
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testDeepFolderPathsAndSubtreesAreIterativeAndStopOnCycles() {
        var folders: [LibraryFolder] = []
        for i in 0..<3000 {
            folders.append(LibraryFolder(id: UUID(), title: String(i), parentID: folders.last?.id))
        }
        let tree = LibraryFolderTree(folders)
        XCTAssertEqual(tree.rows.map { $0.folder.id }, folders.map(\.id))
        XCTAssertEqual(tree.rows.last?.depth, 2999)
        XCTAssertEqual(tree.subtree(folders[29].id).count, 2971)
        XCTAssertEqual(tree.path(folders[2999].id), folders.map(\.title).joined(separator: " › "))
        let first = UUID(), second = UUID()
        let cycle = LibraryFolderTree([LibraryFolder(id: first, title: "A", parentID: second),
                                       LibraryFolder(id: second, title: "B", parentID: first)])
        XCTAssertTrue(cycle.rows.isEmpty)
        XCTAssertEqual(cycle.subtree(first), Set([first, second]))
        XCTAssertNil(cycle.survivingAncestor(of: second, in: tree))
        XCTAssertTrue(cycle.subtree(UUID()).isEmpty)
    }

    @MainActor
    func testTwoWindowsShareFolderColorsAndRecentsWithoutSharingScope() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "LibraryWindows.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = LibraryPreferences(defaults: defaults)
        let repo = try repository(at: root)
        let first = LibraryViewModel(repository: repo, preferences: prefs)
        let second = LibraryViewModel(repository: repo, preferences: prefs)
        try repo.createFolder(title: "A", parentID: nil)
        try repo.createFolder(title: "B", parentID: nil)
        let a = try XCTUnwrap(repo.folders().first { $0.title == "A" })
        let b = try XCTUnwrap(repo.folders().first { $0.title == "B" })
        let left = try repo.createNotebook(title: "Uno", folderID: a.id, cover: .sand)
        let right = try repo.createNotebook(title: "Due", folderID: b.id, cover: .sand)
        try first.reload()
        try second.reload()
        first.scope = .folder(a.id)
        second.scope = .folder(b.id)
        first.setFolderColor(.lavender, id: a.id)
        second.setFolderColor(.lagoon, id: b.id)
        first.markOpened(left)
        second.markOpened(right)
        first.markOpened(left)
        XCTAssertEqual(first.folderColor(b.id), .lagoon)
        XCTAssertEqual(second.folderColor(a.id), .lavender)
        XCTAssertEqual(second.recentIDs, [left.id, right.id])
        XCTAssertEqual(first.recentNotebooks(in: first.visibleNotebooks), [left])
        XCTAssertEqual(second.recentNotebooks(in: second.visibleNotebooks), [right])
        let persisted = LibraryPreferences(defaults: defaults)
        XCTAssertEqual(persisted.colors, [a.id.uuidString: "lavender", b.id.uuidString: "lagoon"])
        XCTAssertEqual(persisted.recentIDs, [left.id, right.id])
    }

    @MainActor
    func testRecentNotebooksApplyScopeBeforeLimitAndRespectOpeningOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root), library = LibraryViewModel(repository: repo)
        let books = try (1...7).map { try repo.createNotebook(title: "Libro \($0)", folderID: nil, cover: .lagoon) }
        for book in books.suffix(2) { try repo.setFavorite(id: book.id, isFavorite: true) }
        try library.reload()
        let prior = library.recentIDs
        defer { library.recentIDs = prior }
        library.recentIDs = [UUID()] + books.prefix(5).map(\.id) + [books[6].id, books[5].id]
        library.sort = .name
        XCTAssertEqual(library.recentNotebooks(in: library.visibleNotebooks).map(\.id), books.prefix(5).map(\.id))
        library.scope = .favorites
        XCTAssertEqual(library.recentNotebooks(in: library.visibleNotebooks).map(\.id), [books[6].id, books[5].id])
        library.delete(books[6])
        XCTAssertEqual(library.recentNotebooks(in: library.visibleNotebooks).map(\.id), [books[5].id])
    }

    @MainActor func testEmptyLibraryRecoversAnUnindexedPackageWithoutReplacingItsFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root)
        let store = try NativeDocumentStore(root: root.appendingPathComponent("Notebooks"))
        let manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        let workspace = DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID)
        var page = PageSnapshot(); page.texts = [TextElement(text: "Appunti conservati")]
        _ = try await workspace.addPage(page)
        let file = workspace.package.appendingPathComponent("manifest.json"), original = try Data(contentsOf: file)
        let library = LibraryViewModel(repository: repo)
        await library.recoverLocalIndexIfEmpty()
        XCTAssertEqual(library.notebooks.map(\.id), [manifest.notebookID])
        XCTAssertEqual(try Data(contentsOf: file), original)
        let recovered = try repo.workspace(id: manifest.notebookID)
        let pages = try await recovered.pages(); XCTAssertEqual(pages.first?.texts.first?.text, "Appunti conservati")
        await library.recoverLocalIndexIfEmpty(); XCTAssertEqual(try repo.notebooks().count, 1)
    }

    @MainActor func testRecoveryFolderImportsCopiesAndPreservesExistingNotebookAndOriginal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root.appendingPathComponent("Current"))
        let existing = try repo.createNotebook(title: "Attuale", folderID: nil, cover: .lagoon)
        let oldStore = try NativeDocumentStore(root: root.appendingPathComponent("Old/Notebooks"))
        let manifest = DocumentManifest(documentID: UUID(), notebookID: UUID()); try oldStore.create(manifest)
        let package = oldStore.packageURL(for: manifest.documentID)
        let old = DocumentWorkspace(package: package, documentID: manifest.documentID, notebookID: manifest.notebookID)
        var page = PageSnapshot(); page.texts = [TextElement(text: "Dalla vecchia cartella")]
        _ = try await old.addPage(page)
        let original = try Data(contentsOf: package.appendingPathComponent("manifest.json"))
        let library = LibraryViewModel(repository: repo)
        let report = try await library.importRecoveryFolder(root.appendingPathComponent("Old"))
        XCTAssertEqual(report.imported, 1); XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(library.notebooks.count, 2); XCTAssertTrue(library.notebooks.contains { $0.id == existing.id })
        let copy = try XCTUnwrap(library.notebooks.first { $0.id != existing.id })
        XCTAssertNotEqual(copy.id, manifest.notebookID); XCTAssertNotEqual(copy.documentID, manifest.documentID)
        let pages = try await repo.workspace(id: copy.id).pages()
        XCTAssertEqual(pages.first?.texts.first?.text, "Dalla vecchia cartella")
        XCTAssertEqual(try Data(contentsOf: package.appendingPathComponent("manifest.json")), original)
    }

    @MainActor func testQuickNoteWithInitialTextPersistsInInboxAndInvalidInputCreatesNothing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root), library = LibraryViewModel(repository: repo)
        let result = await library.createQuickNote(title: "Da Comandi", initialText: "Testo della nota")
        let book = try XCTUnwrap(result), workspace = try library.workspace(book)
        let pages = try await workspace.pages(); XCTAssertEqual(pages.count, 1); XCTAssertEqual(pages[0].texts.first?.text, "Testo della nota")
        let catalog = try await workspace.catalog(); XCTAssertEqual(catalog.organization?.inbox, true)
        let invalid = await library.createQuickNote(title: "Non creare", initialText: String(repeating: "x", count: 100_001))
        XCTAssertNil(invalid); XCTAssertEqual(try repo.notebooks().count, 1)
    }
    @MainActor func testPinBeforeLoadingOrganizationAndUnpinFromStaleWindowPreserveInboxAndTags() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root)
        let first = LibraryViewModel(repository: repo), second = LibraryViewModel(repository: repo)
        let created = await first.createQuickNote(title: "Lezioni")
        let book = try XCTUnwrap(created)
        let initial = try XCTUnwrap(first.organization[book.id])
        var saved = initial
        saved.tags = ["fisica"]
        try await first.setOrganization(saved, replacing: initial, for: book)

        // The context menu is already usable before the library has read all catalogs.
        try second.reload()
        XCTAssertNil(second.organization[book.id])
        await second.setPinned(true, for: book)
        XCTAssertNil(second.errorMessage)
        saved.pinned = true
        XCTAssertEqual(second.organization[book.id], saved)
        second.scope = .inbox
        XCTAssertEqual(second.visibleNotebooks.map(\.id), [book.id])
        second.scope = .tag("fisica")
        XCTAssertEqual(second.visibleNotebooks.map(\.id), [book.id])

        // The other window edits the tags from its pre-pin snapshot.
        let old = try XCTUnwrap(first.organization[book.id])
        var edited = old
        edited.tags = ["fisica", "onde"]
        try await first.setOrganization(edited, replacing: old, for: book)
        XCTAssertEqual(first.organization[book.id]?.pinned, true)
        XCTAssertEqual(second.organization[book.id], saved)
        await second.setPinned(false, for: book)
        XCTAssertNil(second.errorMessage)
        XCTAssertEqual(second.organization[book.id], edited)
        let reopened = LibraryViewModel(repository: repo)
        try reopened.reload()
        await reopened.loadOrganization()
        XCTAssertEqual(reopened.organization[book.id], edited)
        reopened.query = "onde"
        XCTAssertEqual(reopened.visibleNotebooks.map(\.id), [book.id])
        reopened.scope = .pinned
        XCTAssertTrue(reopened.visibleNotebooks.isEmpty)
    }

    @MainActor func testQuickNoteInboxTagsAndPinnedOrderingSurviveLibraryRecreation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root), library = LibraryViewModel(repository: repo)
        try library.reload()
        let created = await library.createQuickNote(), quick = try XCTUnwrap(created)
        XCTAssertEqual(library.scope, .inbox); XCTAssertEqual(library.visibleNotebooks.map(\.id), [quick.id])
        let other = try repo.createNotebook(title: "Altro", folderID: nil, cover: .midnight)
        var value = NotebookOrganization(); value.tags = ["esame"]; value.pinned = true; value.inbox = true
        let original = try XCTUnwrap(library.organization[quick.id])
        try await library.setOrganization(value, replacing: original, for: quick)
        XCTAssertEqual(library.organization[quick.id], value)
        let reopened = LibraryViewModel(repository: repo); try reopened.reload(); await reopened.loadOrganization()
        reopened.scope = .all; XCTAssertEqual(reopened.visibleNotebooks.first?.id, quick.id)
        reopened.scope = .tag("esame"); XCTAssertEqual(reopened.visibleNotebooks.map(\.id), [quick.id])
        reopened.scope = .all; reopened.query = "esame"; XCTAssertEqual(reopened.visibleNotebooks.map(\.id), [quick.id])
        XCTAssertFalse(reopened.visibleNotebooks.contains(where: { $0.id == other.id }))
        let editor = EditorViewModel(workspace: try reopened.workspace(quick)); await editor.open(); editor.addText()
        let closed = await editor.close(); XCTAssertTrue(closed)
        let catalog = try await reopened.workspace(quick).catalog(); XCTAssertEqual(catalog.organization, value)
    }
    @MainActor
    func testPDFImportCreatesNotebookWithEditablePagesAndKeepsOriginalBytes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root)
        let source = root.appendingPathComponent("Lezione.pdf")
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400)).pdfData { context in
            context.beginPage(); context.beginPage()
        }
        try data.write(to: source)
        let notebook = try await repo.importNotebook(from: source, folderID: nil)
        XCTAssertEqual(notebook.title, "Lezione")
        let workspace = try repo.workspace(id: notebook.id)
        let pages = try await workspace.pages(); XCTAssertEqual(pages.count, 2); XCTAssertNotNil(pages[0].pdfFile)
        let editor = EditorViewModel(workspace: workspace); await editor.open(); editor.addText()
        let saved = await editor.close(); XCTAssertTrue(saved)
        let updated = try await workspace.pages(); XCTAssertEqual(updated[0].texts.count, 1)
        XCTAssertEqual(try Data(contentsOf: source), data)
    }

    @MainActor
    func testInvalidPDFDoesNotEnterBackupImporterOrLeaveAnEmptyNotebook() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root)
        let source = root.appendingPathComponent("Broken.pdf"), bytes = Data("broken PDF".utf8)
        try bytes.write(to: source)
        do { _ = try await repo.importNotebook(from: source, folderID: nil); XCTFail("Invalid PDF accepted") }
        catch { XCTAssertFalse(error is NativeArchiveFailure) }
        XCTAssertTrue(try repo.notebooks().isEmpty)
        let packages = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Notebooks"), includingPropertiesForKeys: nil)
        XCTAssertTrue(packages.isEmpty); XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    @MainActor
    func testEditorTouchDoesNotRevertARenameInAnotherWindow() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root)
        let old = try repo.createNotebook(title: "Vecchio titolo", folderID: nil, cover: .lagoon)
        try repo.updateNotebook(id: old.id, title: "Nuovo titolo", folderID: nil, cover: .sand)
        let library = LibraryViewModel(repository: repo); library.didEdit(old)
        XCTAssertEqual(library.notebooks.first?.title, "Nuovo titolo")
        XCTAssertEqual(library.notebooks.first?.cover, .sand)
    }
    @MainActor
    private func repository(at root: URL) throws -> SwiftDataLibraryRepository {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let schema = Schema(versionedSchema: LibrarySchemaV1.self)
        let config = ModelConfiguration("Test", schema: schema,
            url: root.appendingPathComponent("Library.store"), cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, migrationPlan: LibraryMigrationPlan.self,
                                           configurations: [config])
        return SwiftDataLibraryRepository(container: container,
            documents: try NativeDocumentStore(root: root.appendingPathComponent("Notebooks")))
    }

    @MainActor
    func testCreateRenameAndReopenFromDisk() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var first: SwiftDataLibraryRepository? = try repository(at: root)
        let notebook = try XCTUnwrap(first).createNotebook(title: "Fisica", folderID: nil, cover: .lagoon)
        try XCTUnwrap(first).updateNotebook(id: notebook.id, title: "Fisica II", folderID: nil, cover: .lavender)
        try XCTUnwrap(first).setFavorite(id: notebook.id, isFavorite: true)
        first = nil
        let reopened = try repository(at: root)
        let saved = try XCTUnwrap(reopened.notebooks().first)
        XCTAssertEqual(saved.id, notebook.id)
        XCTAssertEqual(saved.documentID, notebook.documentID)
        XCTAssertEqual(saved.title, "Fisica II")
        XCTAssertEqual(saved.cover, .lavender)
        XCTAssertTrue(saved.isFavorite)
        XCTAssertEqual(try reopened.openNotebook(id: saved.id).notebookID, saved.id)
        XCTAssertTrue(try reopened.integrityReport().isEmpty)
    }

    @MainActor
    func testFoldersDuplicationDeletionAndRestore() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root)
        try repo.createFolder(title: "Università", parentID: nil)
        let parent = try XCTUnwrap(repo.folders().first)
        try repo.createFolder(title: "Primo anno", parentID: parent.id)
        let child = try XCTUnwrap(repo.folders().first { $0.parentID == parent.id })
        let original = try repo.createNotebook(title: "Analisi", folderID: child.id, cover: .midnight)
        XCTAssertThrowsError(try repo.deleteFolder(id: parent.id))
        XCTAssertThrowsError(try repo.deleteFolder(id: child.id))
        let copy = try await repo.duplicateNotebook(id: original.id)
        XCTAssertNotEqual(copy.id, original.id)
        XCTAssertNotEqual(copy.documentID, original.documentID)
        XCTAssertEqual(copy.folderID, original.folderID)
        try repo.deleteNotebook(id: original.id)
        XCTAssertFalse(try repo.notebooks().contains { $0.id == original.id })
        try repo.restoreNotebook(id: original.id)
        XCTAssertNoThrow(try repo.openNotebook(id: original.id))
        try repo.deleteNotebook(id: original.id)
        try repo.deleteNotebook(id: copy.id)
        try repo.deleteFolder(id: child.id)
        try repo.deleteFolder(id: parent.id)
        try repo.restoreNotebook(id: original.id)
        XCTAssertNil(try repo.notebooks().first?.folderID)
        XCTAssertTrue(try repo.integrityReport().isEmpty)
    }

    @MainActor
    func testInvalidOperationsDoNotChangeSavedState() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root)
        let notebook = try repo.createNotebook(title: "Storia", folderID: nil, cover: .sand)
        XCTAssertThrowsError(try repo.updateNotebook(id: notebook.id, title: "", folderID: nil, cover: .midnight))
        XCTAssertThrowsError(try repo.updateNotebook(id: notebook.id, title: "Altro", folderID: UUID(), cover: .midnight))
        XCTAssertEqual(try repo.notebooks().first?.title, "Storia")
        XCTAssertEqual(try repo.notebooks().count, 1)
    }

    @MainActor
    func testFailedManifestWriteLeavesNoNotebookRecord() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root)
        let packages = root.appendingPathComponent("Notebooks")
        try FileManager.default.removeItem(at: packages)
        // Replace the parent directory with a file to simulate an IO failure reliably.
        try Data("blocked".utf8).write(to: packages)
        XCTAssertThrowsError(try repo.createNotebook(title: "Non salvato", folderID: nil, cover: .lagoon))
        XCTAssertTrue(try repo.notebooks().isEmpty)
    }

    @MainActor
    func testAnotherWindowCannotTrashAQuadernoWithAnActiveWriter() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root)
        let notebook = try repo.createNotebook(title: "Aperto", folderID: nil, cover: .lagoon)
        let editor = EditorViewModel(workspace: try repo.workspace(id: notebook.id))
        await editor.open()
        XCTAssertTrue(editor.hasLease)
        XCTAssertThrowsError(try repo.deleteNotebook(id: notebook.id))
        XCTAssertEqual(try repo.notebooks().count, 1)
        _ = await editor.close()
        XCTAssertNoThrow(try repo.deleteNotebook(id: notebook.id))
        XCTAssertTrue(try repo.notebooks().isEmpty)
    }

    @MainActor
    func testMissingPackageIsReportedWithoutResettingMetadata() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root)
        let notebook = try repo.createNotebook(title: "Da recuperare", folderID: nil, cover: .lagoon)
        let store = try NativeDocumentStore(root: root.appendingPathComponent("Notebooks"))
        try store.removeUncommitted(documentID: notebook.documentID)
        XCTAssertEqual(try repo.integrityReport().count, 1)
        XCTAssertEqual(try repo.notebooks().count, 1)
        XCTAssertThrowsError(try repo.openNotebook(id: notebook.id))
    }
}
