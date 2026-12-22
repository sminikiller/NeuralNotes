import XCTest
@testable import NeuralNotesCore

final class CloudAndIndexTests: XCTestCase {
    private func fixture() throws -> (URL, NativeDocumentStore, DocumentWorkspace, Notebook) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try NativeDocumentStore(root: root), book = UUID(), doc = UUID()
        try store.create(DocumentManifest(documentID: doc, notebookID: book))
        let metadata = Notebook(id: book, documentID: doc, title: "Lezione", createdAt: Date(), updatedAt: Date(), folderID: nil, cover: .lagoon, isFavorite: false)
        return (root, store, DocumentWorkspace(package: store.packageURL(for: doc), documentID: doc, notebookID: book), metadata)
    }
    func testThreeWayCloudPolicyNeverOverwritesIndependentEdits() {
        let checkpoint = CloudSyncCheckpoint(local: "old", remote: "old")
        XCTAssertEqual(CloudSyncPolicy.action(local: "new", remote: nil, checkpoint: nil), .upload)
        XCTAssertEqual(CloudSyncPolicy.action(local: "same", remote: "same", checkpoint: nil), .unchanged)
        XCTAssertEqual(CloudSyncPolicy.action(local: "local", remote: "remote", checkpoint: nil), .conflict)
        XCTAssertEqual(CloudSyncPolicy.action(local: "new", remote: "old", checkpoint: checkpoint), .upload)
        XCTAssertEqual(CloudSyncPolicy.action(local: "old", remote: "new", checkpoint: checkpoint), .download)
        XCTAssertEqual(CloudSyncPolicy.action(local: "a", remote: "b", checkpoint: checkpoint), .conflict)
    }
    func testAutomaticOCRIsRevisionBoundAndDoesNotModifyTheNotebook() async throws {
        let (root, _, workspace, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        var page = try await workspace.addPage(); page.revision = 1; page = try await workspace.save(page, drawing: Data([1]))
        let stored = try await workspace.storeAutomaticOCR(pageID: page.id, revision: page.revision, text: "Teorema riconosciuto")
        XCTAssertTrue(stored)
        let chunks = try await workspace.indexedChunks(); XCTAssertTrue(chunks.contains { $0.text.contains("Teorema") })
        let header = try await workspace.pages().first; XCTAssertEqual(header?.lastEditedAt, page.lastEditedAt); XCTAssertEqual(header?.recognizedText, "")
        page.revision += 1; _ = try await workspace.save(page, drawing: Data([2]))
        let stale = try await workspace.storeAutomaticOCR(pageID: page.id, revision: 1, text: "Vecchio testo"); XCTAssertFalse(stale)
        let changed = try await workspace.indexedChunks(); XCTAssertTrue(changed.isEmpty)
    }
    func testLibrarySearchIdentityUsesTrimmedTextKindAndFolder() throws {
        XCTAssertNil(LibrarySearchRequest("   \n"))
        XCTAssertNil(LibrarySearchRequest(" x "))
        XCTAssertEqual(LibrarySearchRequest(inDocument: " x ", kind: .pdf)?.text, "x")
        XCTAssertNil(LibrarySearchRequest(inDocument: "   "))
        let folder = UUID()
        let request = try XCTUnwrap(LibrarySearchRequest("  algebra\n", kind: .text, folderID: folder))
        XCTAssertEqual(request.text, "algebra")
        XCTAssertEqual(request, LibrarySearchRequest("algebra", kind: .text, folderID: folder))
        XCTAssertNotEqual(request, LibrarySearchRequest("geometria", kind: .text, folderID: folder))
        XCTAssertNotEqual(request, LibrarySearchRequest("algebra", kind: .pdf, folderID: folder))
        XCTAssertNotEqual(request, LibrarySearchRequest("algebra", kind: .text, folderID: UUID()))
        XCTAssertNotEqual(request, LibrarySearchRequest("algebra", kind: .text))
    }

    func testLibrarySearchLimitsMatchingChunksAfterFilteringAndKeepsSource() async throws {
        let (root, _, workspace, book) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        var page = try await workspace.addPage()
        page.revision = 1
        page.texts = [TextElement(text: "Algebra nel testo")]
        page.recognizedText = "Geometria\nALGEBRA a mano\nAlgebra ancora"
        page = try await workspace.save(page, drawing: Data([1]))
        let request = try XCTUnwrap(LibrarySearchRequest("  algebra ", kind: .handwriting))
        let hits = try await request.matches(in: workspace, limit: 1)
        XCTAssertEqual(hits.map(\.text), ["ALGEBRA a mano"])
        XCTAssertEqual(hits.first?.reference, SourceReference(documentID: book.documentID, pageID: page.id, pageRevision: page.revision))
        let allKinds = try XCTUnwrap(LibrarySearchRequest("algebra"))
        let all = try await allKinds.matches(in: workspace, limit: 200)
        XCTAssertEqual(all.map(\.text), ["Algebra nel testo", "ALGEBRA a mano", "Algebra ancora"])
        let none = try await allKinds.matches(in: workspace, limit: 0)
        XCTAssertTrue(none.isEmpty)
    }

    func testSearchDestinationsSurviveReopeningAndTrackEmptyAndReorderedPages() async throws {
        let (root, _, workspace, book) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let first = TextElement(text: "Energia")
        let long = TextElement(text: "🧪\r\n\n" + String(repeating: "x", count: 1996) + " Energia")
        var page = PageSnapshot()
        page.texts = [first, long]
        _ = try await workspace.addPage(page)
        let empty = try await workspace.addPage()
        var last = PageSnapshot()
        let bottom = TextElement(text: "Energia")
        last.texts = [bottom]
        _ = try await workspace.addPage(last)
        let request = try XCTUnwrap(LibrarySearchRequest("energia"))
        let fragments = try await workspace.indexedChunks()
        XCTAssertTrue(fragments.allSatisfy { $0.text.count <= 2000 })
        let before = try await request.results(in: workspace, limit: 10)
        XCTAssertEqual(before.compactMap(\.pageNumber), [1, 1, 3])
        let reopened = DocumentWorkspace(package: workspace.package, documentID: book.documentID, notebookID: book.id)
        let hits = try await request.results(in: reopened, limit: 10)
        XCTAssertEqual(hits.map(\.positionOnPage), [1, 2, nil])
        XCTAssertEqual(hits.compactMap(\.target), [first, long, bottom].map {
            PageSearchTarget.text(objectID: $0.id, range: ($0.text as NSString).range(of: "Energia"))
        })
        try await reopened.reorderPages([last.id, page.id, empty.id])
        let moved = try await request.results(in: reopened, limit: 10)
        XCTAssertEqual(moved.compactMap(\.pageNumber), [1, 2, 2])
        XCTAssertEqual(moved.compactMap(\.chunk.reference.pageID), [last.id, page.id, page.id])
        XCTAssertEqual(moved.first?.target, hits.last?.target)
    }

    func testSearchIdentifiesHiddenTextWithoutChangingLayerVisibility() async throws {
        let (root, _, workspace, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        var page = PageSnapshot()
        let hidden = PageLayer(name: "Soluzioni", isVisible: false)
        page.layers = [PageLayer(id: page.id, name: "Base", isLocked: true), hidden]
        var answer = TextElement(text: "Energia")
        answer.layerID = hidden.id
        page.texts = [TextElement(text: answer.text), answer]
        _ = try await workspace.addPage(page)
        let request = try XCTUnwrap(LibrarySearchRequest("energia"))
        let hits = try await request.results(in: workspace, limit: 10)
        XCTAssertEqual(hits.map(\.hiddenLayer), [nil, "Soluzioni"])
        let stored = try await workspace.pages()
        XCTAssertEqual(stored.first?.layers?.last?.isVisible, false)
    }

    func testVisualSearchCountsAllMatchesBeforeTheChosenLineAndResetsBetweenPages() async throws {
        let (root, _, workspace, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        for index in 0...1 {
            var page = PageSnapshot()
            page.pdfFile = "attachments/search.pdf"; page.pdfIndex = index
            page.recognizedText = index == 0 ? "Energia ed energìa\n\nEnergia finale" : "Energia"
            _ = try await workspace.addPage(page)
        }
        let request = try XCTUnwrap(LibrarySearchRequest("energia", kind: .pdf))
        let hits = try await request.results(in: workspace, limit: 10)
        XCTAssertEqual(hits.compactMap(\.target), [.words(occurrence: 0), .words(occurrence: 2), .words(occurrence: 0)])
        let words = [
            PageWord(text: "ener-", rect: CGRect(x: 80, y: 0, width: 30, height: 10), hyphenated: true),
            PageWord(text: "gia", rect: CGRect(x: 0, y: 30, width: 25, height: 10)),
            PageWord(text: "Energia", rect: CGRect(x: 0, y: 70, width: 55, height: 10))
        ]
        XCTAssertEqual(PageWords.matchingRects("energia", in: words, occurrence: 0), [words[0].rect, words[1].rect])
        XCTAssertEqual(PageWords.matchingRects("energia", in: words, occurrence: 1), [words[2].rect])
        XCTAssertTrue(PageWords.matchingRects("energia", in: words, occurrence: 2).isEmpty)
        XCTAssertEqual(PageWords.matchingRects("energia", in: words, occurrence: nil), words.map(\.rect))
    }

    func testLibraryAudioSearchSeeksToFirstMatchingPhrasePerMinuteAfterReopening() async throws {
        let (root, _, workspace, book) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        var page = PageSnapshot()
        page.texts = [TextElement(text: "Velocità scritta")]
        _ = try await workspace.addPage(page)
        var session = AudioSession(title: "Cinematica")
        session.transcript = [
            .init(start: 52, duration: 1, text: "velocità media"),
            .init(start: 2, duration: 1, text: "Unità ⚡️ e 🚆"),
            .init(start: 45.25, duration: 2, text: "Velocità iniziale"),
            .init(start: 65, duration: 1, text: "Ripasso"),
            .init(start: 116.5, duration: 1, text: "velocità finale")
        ]
        try await workspace.saveSession(session)
        let request = try XCTUnwrap(LibrarySearchRequest(" VELOCITA ", kind: .audio))
        let first = try await request.matches(in: workspace, limit: 1)
        XCTAssertEqual(first.map(\.reference), [SourceReference(documentID: book.documentID, audioSessionID: session.id, seconds: 45.25)])
        let indexed = try await workspace.indexedChunks().filter { $0.kind == .audio }
        XCTAssertEqual(indexed.compactMap(\.reference.seconds), [0, 60])
        XCTAssertEqual(indexed.map(\.text), TranscriptText.minutes(session.readableTranscript).map(\.text))
        let reopened = DocumentWorkspace(package: workspace.package, documentID: book.documentID, notebookID: book.id)
        let hits = try await request.matches(in: reopened, limit: 20)
        XCTAssertEqual(hits.compactMap(\.reference.seconds), [45.25, 116.5])
        XCTAssertEqual(hits.map(\.text), indexed.map(\.text))
        let emoji = try XCTUnwrap(LibrarySearchRequest(inDocument: "🚆"))
        let symbols = try await emoji.matches(in: reopened, limit: 1)
        XCTAssertEqual(symbols.first?.reference.seconds, 2)
    }

    func testAudioSearchJoinsAdjacentMinutesWithoutDuplicatingOrCrossingLessons() async throws {
        let (root, _, workspace, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        _ = try await workspace.addPage()
        var session = AudioSession(title: "Prima lezione")
        session.transcript = [
            .init(start: 12, duration: 1, text: "Attività"),
            .init(start: 59.5, duration: 0.5, text: "Impulso"),
            .init(start: 60, duration: 2, text: "elettrico del cuore")
        ]
        try await workspace.saveSession(session)
        var other = AudioSession(title: "Seconda lezione")
        other.transcript = [.init(start: 121, duration: 1, text: "umano")]
        try await workspace.saveSession(other)
        let crossing = try XCTUnwrap(LibrarySearchRequest(inDocument: "impulso elettrico"))
        let hits = try await crossing.matches(in: workspace, limit: 20)
        XCTAssertEqual(hits.compactMap(\.reference.seconds), [59.5])
        XCTAssertEqual(hits.first?.text, "Attività Impulso elettrico del cuore")
        let second = try XCTUnwrap(LibrarySearchRequest("del cuore"))
        let isolated = try await second.matches(in: workspace, limit: 20)
        XCTAssertEqual(isolated.compactMap(\.reference.seconds), [60])
        let unrelated = try XCTUnwrap(LibrarySearchRequest("cuore umano"))
        let none = try await unrelated.matches(in: workspace, limit: 20)
        XCTAssertTrue(none.isEmpty)
    }

    func testLibraryAudioSearchFollowsCorrectionsRetriedCheckpointsAndTrash() async throws {
        let (root, _, workspace, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        _ = try await workspace.addPage()
        var session = AudioSession(title: "Fisica")
        session.state = "finished"
        session.revision = 1
        session.transcriptionChunks = [
            .init(file: "audio/lezione.caf", window: .init(start: 30, duration: 30), language: "it-IT",
                  segments: [.init(start: 45, duration: 2, text: "Errore")])
        ]
        try await workspace.saveSession(session)
        let old = try XCTUnwrap(LibrarySearchRequest("errore"))
        let initial = try await old.matches(in: workspace, limit: 20)
        XCTAssertEqual(initial.first?.reference.seconds, 45)
        session.revision = 2
        session.transcriptCorrections = [.init(start: 0, text: "Massa corretta", coveredChunkCount: 1)]
        session.transcriptionChunks?.append(
            .init(file: "audio/lezione.caf", window: .init(start: 0, duration: 30), language: "it-IT",
                  segments: [.init(start: 3.5, duration: 2, text: "Punto recuperato")]))
        try await workspace.saveSession(session)
        let stale = try await old.matches(in: workspace, limit: 20)
        XCTAssertTrue(stale.isEmpty)
        let corrected = try XCTUnwrap(LibrarySearchRequest("massa"))
        let retried = try XCTUnwrap(LibrarySearchRequest("recuperato"))
        let revised = try await corrected.matches(in: workspace, limit: 20)
        let recovered = try await retried.matches(in: workspace, limit: 20)
        XCTAssertEqual(revised.first?.reference.seconds, 45)
        XCTAssertEqual(recovered.first?.reference.seconds, 3.5)
        try await workspace.changeAudioSession(session.id, expectedRevision: 2, action: .trash)
        let hidden = try await corrected.matches(in: workspace, limit: 20)
        XCTAssertTrue(hidden.isEmpty)
        try await workspace.changeAudioSession(session.id, expectedRevision: 3, action: .restore)
        let restored = try await corrected.matches(in: workspace, limit: 20)
        XCTAssertEqual(restored.first?.reference.seconds, 45)
    }

    func testCancelledLibrarySearchStopsEvenWithAWarmIndex() async throws {
        let (root, _, workspace, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        _ = try await workspace.addPage()
        _ = try await workspace.indexedChunks()
        let request = try XCTUnwrap(LibrarySearchRequest("algebra"))
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await request.matches(in: workspace, limit: 200)
        }
        do { _ = try await job.value; XCTFail("Cancelled search completed") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    func testCloudSnapshotReplacementRetainsBackupAndRejectsConcurrentLocalChange() async throws {
        let (root, _, workspace, book) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        var page = try await workspace.addPage(); page.revision = 1; page.texts = [TextElement(text: "Originale")]
        page = try await workspace.save(page, drawing: Data([1]))
        let snapshot = try await workspace.cloudSnapshot(metadata: book)
        defer { try? FileManager.default.removeItem(at: snapshot.archive.deletingLastPathComponent()) }
        let incoming = root.appendingPathComponent("incoming.nnbook")
        try NativeArchive.extract(from: snapshot.archive, to: incoming)
        let remote = DocumentWorkspace(package: incoming, documentID: book.documentID, notebookID: book.id)
        var modified = page; modified.revision += 1; modified.texts[0].text = "Remoto"
        _ = try await remote.save(modified, drawing: Data([2]))
        page.revision += 1; page.texts[0].text = "Modifica locale"; _ = try await workspace.save(page, drawing: Data([3]))
        do { try await workspace.installCloudSnapshot(incoming, metadata: book, expectedLocal: snapshot.digest); XCTFail("Concurrent edit overwritten") }
        catch WorkspaceFailure.staleRevision { }
        let local = try await workspace.pages(); XCTAssertEqual(local.first?.texts.first?.text, "Modifica locale")
        let current = try SnapshotDigest.package(workspace.package, metadata: book)
        try await workspace.installCloudSnapshot(incoming, metadata: book, expectedLocal: current)
        let replaced = try await workspace.pages(); XCTAssertEqual(replaced.first?.texts.first?.text, "Remoto")
        let backups = try await workspace.automaticBackups(); XCTAssertEqual(backups.count, 1)
        let recovered = root.appendingPathComponent("restored.nnbook")
        try NativeArchive.extract(from: try XCTUnwrap(backups.first?.url), to: recovered)
        let previous = DocumentWorkspace(package: recovered, documentID: book.documentID, notebookID: book.id)
        let old = try await previous.pages(); XCTAssertEqual(old.first?.texts.first?.text, "Modifica locale")
    }
    func testStoreRecoversAnInterruptedCloudDirectoryReplacement() async throws {
        let (root, store, workspace, book) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        _ = try await workspace.addPage()
        let previous = root.appendingPathComponent("\(book.documentID).cloudPrevious", isDirectory: true)
        try FileManager.default.moveItem(at: workspace.package, to: previous)
        _ = try NativeDocumentStore(root: root)
        XCTAssertNoThrow(try store.read(documentID: book.documentID, notebookID: book.id))
    }
    func testInterruptedCloudInstallRetainsPartialDestinationAndRestoresCompletePrevious() async throws {
        let (root, store, workspace, book) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let page = try await workspace.addPage()
        let previous = root.appendingPathComponent("\(book.documentID).cloudPrevious", isDirectory: true)
        try FileManager.default.moveItem(at: workspace.package, to: previous)
        try FileManager.default.createDirectory(at: workspace.package, withIntermediateDirectories: false)
        try Data("partial incoming data".utf8).write(to: workspace.package.appendingPathComponent("partial.bin"))
        _ = try NativeDocumentStore(root: root)
        let manifest = try store.read(documentID: book.documentID, notebookID: book.id)
        XCTAssertEqual(manifest.pageIDs, [page.id])
        let retained = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { $0.pathExtension == "cloudInterrupted" }
        XCTAssertEqual(retained.count, 1)
        XCTAssertEqual(try Data(contentsOf: retained[0].appendingPathComponent("partial.bin")), Data("partial incoming data".utf8))
    }
    func testConversationCloningRemapsSourcesAndPreservesQuestions() async throws {
        let (root, store, workspace, book) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let page = try await workspace.addPage()
        let answer = AIArtifact(text: "Risposta", references: [SourceReference(documentID: book.documentID, pageID: page.id)], provider: "Fixture")
        try await workspace.saveConversationTurn(AIConversationTurn(question: "Domanda", answer: answer))
        try await workspace.saveGlossaryEntry(GlossaryEntry(term: "Termine", definition: "Definizione", references: answer.references))
        let doc = UUID(), id = UUID(); try await workspace.clone(to: store, documentID: doc, notebookID: id)
        let copy = DocumentWorkspace(package: store.packageURL(for: doc), documentID: doc, notebookID: id)
        let pages = try await copy.pages(), catalog = try await copy.catalog()
        XCTAssertEqual(catalog.conversation?.first?.question, "Domanda")
        XCTAssertEqual(catalog.conversation?.first?.answer.references.first?.documentID, doc)
        XCTAssertEqual(catalog.conversation?.first?.answer.references.first?.pageID, pages.first?.id)
        XCTAssertEqual(catalog.glossary?.first?.references.first?.documentID, doc)
        XCTAssertEqual(catalog.glossary?.first?.references.first?.pageID, pages.first?.id)
        let appended = try await copy.appendNative(from: workspace.package)
        let merged = try await copy.catalog()
        XCTAssertEqual(merged.conversation?.count, 2)
        XCTAssertEqual(merged.conversation?.last?.question, "Domanda")
        XCTAssertEqual(merged.conversation?.last?.answer.references.first?.documentID, doc)
        XCTAssertEqual(merged.conversation?.last?.answer.references.first?.pageID, appended.first?.id)
        XCTAssertEqual(merged.glossary?.last?.references.first?.pageID, appended.first?.id)
    }
    func testInterruptedCloudRecoveryDoesNotAcceptAnUnrelatedDestinationIdentity() async throws {
        let (root, store, workspace, book) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let page = try await workspace.addPage()
        let previous = root.appendingPathComponent("\(book.documentID).cloudPrevious", isDirectory: true)
        try FileManager.default.moveItem(at: workspace.package, to: previous)
        let foreignID = UUID(); try store.create(DocumentManifest(documentID: foreignID, notebookID: UUID()))
        try FileManager.default.moveItem(at: store.packageURL(for: foreignID), to: workspace.package)
        _ = try NativeDocumentStore(root: root)
        XCTAssertEqual(try store.read(documentID: book.documentID, notebookID: book.id).pageIDs, [page.id])
        let retained = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { $0.pathExtension == "cloudInterrupted" }
        XCTAssertEqual(try NativePackageInspector.inspect(XCTUnwrap(retained.first)).manifest.documentID, foreignID)
    }
}
