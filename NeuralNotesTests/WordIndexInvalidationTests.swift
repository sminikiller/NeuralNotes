import XCTest
import UIKit
import NeuralNotesCore
@testable import NeuralNotes

private actor DeferredWordReader {
    private(set) var started = false
    private(set) var calls = 0
    private var released = false
    private var resume: CheckedContinuation<Void, Never>?
    func read(_ bitmap: OCRBitmap) async -> [PageWord] {
        started = true; calls += 1; let call = calls
        if !released { await withCheckedContinuation { resume = $0 } }
        return [PageWord(text: call == 1 ? "VECCHIO" : "NUOVO", rect: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.1))]
    }
    func release() { released = true; resume?.resume(); resume = nil }
}

final class WordIndexInvalidationTests: XCTestCase {
    @MainActor func testLateWordsOfferOneExplicitHighlightAndNeverEditAnotherPage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try NativeDocumentStore(root: root), manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        let model = EditorViewModel(workspace: DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID))
        await model.open()
        let gate = DeferredWordReader()
        defer { Task { await gate.release() } }
        do {
            model.chooseTool(.marker)
            let page = try XCTUnwrap(model.page)
            let index = PageWordIndex { await gate.read($0) }
            let trace = [CGPoint(x: page.width * 0.15, y: page.height * 0.15)]
            index.prepare(page, model: model)
            model.offerMarkerRecovery(trace, index: index)
            let request = try XCTUnwrap(model.markerRecovery)
            XCTAssertEqual(request.state, .reading)
            model.acceptMarkerRecovery(request.id)
            XCTAssertEqual(model.markerRecovery?.id, request.id)
            await gate.release()
            let deadline = Date().addingTimeInterval(10)
            while index.isPreparing(page), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(model.markerRecovery?.state, .ready("VECCHIO"))
            XCTAssertTrue(model.page?.pdfMarkups?.isEmpty ?? true)
            model.acceptMarkerRecovery(request.id)
            model.acceptMarkerRecovery(request.id)
            XCTAssertEqual(model.page?.pdfMarkups?.map(\.text), ["VECCHIO"])
            XCTAssertNil(model.markerRecovery)
            await model.performUndo()
            XCTAssertTrue(model.page?.pdfMarkups?.isEmpty ?? true)
            model.offerMarkerRecovery(trace, index: index)
            let stale = try XCTUnwrap(model.markerRecovery)
            model.chooseTool(.pen)
            XCTAssertNil(model.markerRecovery)
            model.chooseTool(.marker)
            model.offerMarkerRecovery(trace, index: index)
            let last = try XCTUnwrap(model.markerRecovery)
            model.acceptMarkerRecovery(stale.id)
            XCTAssertEqual(model.markerRecovery?.id, last.id)
            await model.addPage()
            model.acceptMarkerRecovery(last.id)
            XCTAssertNotEqual(model.page?.id, page.id)
            XCTAssertNil(model.markerRecovery)
            XCTAssertTrue(model.page?.pdfMarkups?.isEmpty ?? true)
            _ = await model.close()
        } catch { _ = await model.close(); throw error }
    }

    @MainActor func testAnExplicitNewEpochRequestWaitsForTheOldReadThenPublishesOnlyFreshWords() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try NativeDocumentStore(root: root), manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        let model = EditorViewModel(workspace: DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID))
        await model.open()
        do {
            let file = root.appendingPathComponent("queued-scan.pdf"), bounds = CGRect(x: 0, y: 0, width: 600, height: 800)
            try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: file) { renderer in renderer.beginPage(); UIColor.white.setFill(); renderer.cgContext.fill(bounds) }
            await model.importPages(from: file)
            let page = try XCTUnwrap(model.page), gate = DeferredWordReader()
            defer { Task { await gate.release() } }
            let index = PageWordIndex { data in await gate.read(data) }
            index.prepare(page, model: model)
            let start = Date().addingTimeInterval(10)
            while !(await gate.started), Date() < start { try await Task.sleep(for: .milliseconds(20)) }
            let started = await gate.started; XCTAssertTrue(started)
            index.invalidate(page); index.prepare(page, model: model)
            let before = await gate.calls; XCTAssertEqual(before, 1, "Non avviare due letture dello stesso PDF in parallelo")
            await gate.release()
            let done = Date().addingTimeInterval(10)
            while index.isPreparing(page), Date() < done { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(index.isReady(page))
            XCTAssertEqual(index.groups(for: page).first?.first?.text, "NUOVO")
            let calls = await gate.calls; XCTAssertEqual(calls, 2)
            _ = await model.close()
        } catch { _ = await model.close(); throw error }
    }
    @MainActor func testReopeningALayeredNotebookDuringOCRRetriesForTheNewEditorWithoutTouchingLockedText() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try NativeDocumentStore(root: root), manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        let workspace = DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID)
        let first = EditorViewModel(workspace: workspace), second = EditorViewModel(workspace: workspace)
        let gate = DeferredWordReader()
        defer { Task { await gate.release() } }
        let index = PageWordIndex { data in await gate.read(data) }
        await first.open()
        do {
            let added = await first.performLayerOperation(.add("Appunti"))
            XCTAssertTrue(added)
            var label = TextElement(text: "Protetto")
            label.layerID = try XCTUnwrap(first.drawingLayerID)
            first.page?.texts = [label]
            first.page?.lockedObjects = [label.id]; first.page?.objectOrder = [label.id]
            first.drawingChanged()
            let saved = await first.flush()
            XCTAssertTrue(saved)
            let page = try XCTUnwrap(first.page)
            try PageValidation.validate(page)
            index.prepare(page, model: first)
            let start = Date().addingTimeInterval(10)
            while index.isPreparing(page), !(await gate.started), Date() < start {
                try await Task.sleep(for: .milliseconds(20))
            }
            let started = await gate.started
            XCTAssertTrue(started, "La copia per OCR non deve contenere riferimenti a oggetti rimossi.")
            let closed = await first.close()
            XCTAssertTrue(closed)
            await second.open()
            let reopened = try XCTUnwrap(second.page)
            XCTAssertEqual(reopened.id, page.id)
            second.chooseTool(.marker)
            second.editWriting { $0.markerMode = .words; $0.markerSnapWords = true }
            index.prepare(reopened, model: second)
            second.offerMarkerRecovery([CGPoint(x: reopened.width * 0.15, y: reopened.height * 0.15)], index: index)
            XCTAssertEqual(second.markerRecovery?.state, .reading)
            let concurrent = await gate.calls
            XCTAssertEqual(concurrent, 1)
            await gate.release()
            let done = Date().addingTimeInterval(10)
            while index.isPreparing(reopened), Date() < done { try await Task.sleep(for: .milliseconds(20)) }
            let calls = await gate.calls
            XCTAssertEqual(calls, 2)
            XCTAssertEqual(index.groups(for: reopened).first?.first?.text, "NUOVO")
            XCTAssertEqual(second.markerRecovery?.state, .ready("NUOVO"))
            XCTAssertEqual(second.page?.texts, [label])
            XCTAssertEqual(second.page?.lockedObjects, [label.id])
            XCTAssertEqual(second.page?.objectOrder, [label.id])
            XCTAssertTrue(second.page?.pdfMarkups?.isEmpty ?? true)
            _ = await second.close()
        } catch {
            if first.hasLease { _ = await first.close() }
            if second.hasLease { _ = await second.close() }
            throw error
        }
    }

    @MainActor func testMetadataSaveRetainsNoteOCRButNewInkEpochCannotReuseIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try NativeDocumentStore(root: root), manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        let model = EditorViewModel(workspace: DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID))
        await model.open()
        let gate = DeferredWordReader(); defer { Task { await gate.release() } }
        let index = PageWordIndex { data in await gate.read(data) }
        let page = try XCTUnwrap(model.page)
        index.prepare(page, model: model)
        let startedDeadline = Date().addingTimeInterval(10)
        while !(await gate.started), Date() < startedDeadline { try await Task.sleep(for: .milliseconds(20)) }
        let started = await gate.started; XCTAssertTrue(started)
        // Simulate a disk revision advancing while OCR is still running.
        var saved = page; saved.revision += 1; model.page = saved
        index.didSave(page, as: saved); await gate.release()
        let done = Date().addingTimeInterval(10)
        while index.isPreparing(page), Date() < done { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(index.isReady(saved)); XCTAssertEqual(index.groups(for: saved).first?.first?.text, "VECCHIO")
        index.invalidate(saved, preservingRecognizedWords: true)
        var next = saved; next.revision += 1; index.didSave(saved, as: next)
        XCTAssertTrue(index.isReady(next)); XCTAssertEqual(index.groups(for: next).first?.first?.text, "VECCHIO")
        index.invalidate(next); XCTAssertFalse(index.isReady(next))
        var changed = next; changed.revision += 1; index.didSave(next, as: changed)
        XCTAssertFalse(index.isReady(changed))
        _ = await model.close()
    }
    @MainActor func testLateScanOCRCannotPublishWordsAfterInkWasChanged() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try NativeDocumentStore(root: root), manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        let model = EditorViewModel(workspace: DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID))
        await model.open()
        do {
        let file = root.appendingPathComponent("scan.pdf"), bounds = CGRect(x: 0, y: 0, width: 600, height: 800)
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: file) { renderer in renderer.beginPage(); UIColor.white.setFill(); renderer.cgContext.fill(bounds) }
        await model.importPages(from: file)
        let page = try XCTUnwrap(model.page), gate = DeferredWordReader()
        XCTAssertNotNil(page.pdfFile)
        defer { Task { await gate.release() } }
        let index = PageWordIndex { data in await gate.read(data) }
        index.prepare(page, model: model)
        let startDeadline = Date().addingTimeInterval(10)
        while !(await gate.started), Date() < startDeadline { try await Task.sleep(for: .milliseconds(20)) }
        let started = await gate.started; XCTAssertTrue(started)
        index.invalidate(page)
        await gate.release()
        let finishDeadline = Date().addingTimeInterval(10)
        while index.isPreparing(page), Date() < finishDeadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(index.isPreparing(page)); XCTAssertFalse(index.isReady(page))
        XCTAssertTrue(index.markerWords(page).isEmpty)
        _ = await model.close()
        } catch { _ = await model.close(); throw error }
    }
}
