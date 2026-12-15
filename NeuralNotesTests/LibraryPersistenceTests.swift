import XCTest
import SwiftData
import UIKit
import PDFKit
import NeuralNotesCore
@testable import NeuralNotes

final class LibraryPersistenceTests: XCTestCase {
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
    func testRecentNotebooksApplyScopeBeforeLimitAndRespectOpeningOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root), library = LibraryViewModel(repository: repo)
        let books = try (1...7).map { try repo.createNotebook(title: "Libro \($0)", folderID: nil, cover: .lagoon) }
        for book in books.suffix(2) { try repo.setFavorite(id: book.id, isFavorite: true) }
        try library.reload()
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
    @MainActor func testQuickNoteInboxTagsAndPinnedOrderingSurviveLibraryRecreation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(at: root), library = LibraryViewModel(repository: repo)
        try library.reload()
        let created = await library.createQuickNote(), quick = try XCTUnwrap(created)
        XCTAssertEqual(library.scope, .inbox); XCTAssertEqual(library.visibleNotebooks.map(\.id), [quick.id])
        let other = try repo.createNotebook(title: "Altro", folderID: nil, cover: .midnight)
        var value = NotebookOrganization(); value.tags = ["esame"]; value.pinned = true; value.inbox = true
        let saved = await library.setOrganization(value, for: quick); XCTAssertTrue(saved)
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
