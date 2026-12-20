import XCTest
import UIKit
import PencilKit
import NeuralNotesCore
import UniformTypeIdentifiers
@testable import NeuralNotes

final class SelectionTransferTests: XCTestCase {
    @MainActor func testSelectionDragTypeIsDeclaredAndConformsToDataInTheInstalledApp() {
        XCTAssertTrue(SelectionPageDragPayload.type.isDeclared)
        XCTAssertTrue(SelectionPageDragPayload.type.conforms(to: .data))
    }
    @MainActor private func fixture(_ body: (EditorViewModel) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try NativeDocumentStore(root: root), manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        let model = EditorViewModel(workspace: DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID))
        await model.open()
        do { try await body(model); _ = await model.close() } catch { _ = await model.close(); throw error }
    }
    @MainActor private func ink() -> PKDrawing {
        let controls = [CGPoint(x: 80, y: 100), CGPoint(x: 250, y: 140)].enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.1, size: CGSize(width: 3, height: 3), opacity: 1, force: 0.8, azimuth: 0, altitude: .pi / 2)
        }
        return PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: controls, creationDate: Date()))])
    }
    @MainActor func testMoveToNewPageAndUndoRestoreOrderImagesAndExactInkTogether() async throws {
        try await fixture { model in
            let picture = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 20)).image { item in UIColor.red.setFill(); item.fill(CGRect(x: 0, y: 0, width: 30, height: 20)) }
            let file = try await model.workspace.storeImage(try XCTUnwrap(picture.pngData()))
            var image = ImageElement(file: file, width: 160, height: 100)
            image.perspective = .full; image.photoQuarterTurns = 1; image.photoEnhanced = true
            model.page?.paper = .grid; model.page?.width = 600; model.page?.height = 800
            model.page?.images = [image]; model.canvas.drawing = ink(); model.drawingChanged()
            let flushed = await model.flush(); XCTAssertTrue(flushed)
            let origin = try XCTUnwrap(model.page), bytes = model.canvas.drawing.dataRepresentation(), order = model.pages.map(\.id)
            model.history.clear(); model.selectedIDs = [image.id]; model.selectionIncludesInk = true; model.selectedStrokeIndices = [0]
            await model.transferSelection(to: nil, copy: false)
            XCTAssertNil(model.error); XCTAssertEqual(model.pages.count, 2)
            let destination = try XCTUnwrap(model.page)
            XCTAssertNotEqual(destination.id, origin.id); XCTAssertEqual(destination.paper, .grid)
            XCTAssertEqual(destination.width, 600); XCTAssertNil(destination.pdfFile)
            XCTAssertEqual(destination.images.first?.perspective, .full); XCTAssertEqual(destination.images.first?.photoQuarterTurns, 1)
            XCTAssertNotEqual(destination.images.first?.id, image.id)
            XCTAssertEqual(model.selectedIDs, Set(destination.objectIDs))
            XCTAssertTrue(model.selectionIncludesInk); XCTAssertEqual(model.selectedStrokeIndices, [0])
            let sourceAfter = try await model.workspace.pageSnapshot(origin.id)
            XCTAssertTrue(sourceAfter.images.isEmpty); XCTAssertEqual(model.canvas.drawing.strokes.count, 1)
            _ = try await model.workspace.cleanUnusedFiles()
            await model.performUndo()
            XCTAssertNil(model.error); XCTAssertEqual(model.pages.map(\.id), order); XCTAssertEqual(model.page?.id, origin.id)
            XCTAssertEqual(model.page?.images, [image]); XCTAssertTrue(NativeInkComparison.equal(model.canvas.drawing, try PKDrawing(data: bytes)))
            XCTAssertFalse(model.canUndo)
            await model.performRedo()
            XCTAssertNil(model.error); XCTAssertEqual(model.page?.id, destination.id); XCTAssertEqual(model.pages.count, 2)
            await model.performUndo(); XCTAssertEqual(model.pages.map(\.id), order)
        }
    }
    @MainActor func testCopyToNewPageBeforeKeepsSourceAndRenewsNativeStrokeIdentities() async throws {
        try await fixture { model in
            let note = TextElement(text: "Conservare la fonte")
            model.page?.texts = [note]; model.canvas.drawing = ink(); model.drawingChanged()
            let flushed = await model.flush(); XCTAssertTrue(flushed)
            let origin = try XCTUnwrap(model.page), bytes = model.canvas.drawing.dataRepresentation()
            let signature = EditorInkSignatures.make(model.canvas.drawing)
            model.history.clear(); model.selectedIDs = [note.id]; model.selectionIncludesInk = true
            await model.transferSelection(to: nil, copy: true, newPageAfter: false)
            XCTAssertNil(model.error)
            let destination = try XCTUnwrap(model.page)
            XCTAssertEqual(model.pages.map(\.id), [destination.id, origin.id])
            XCTAssertNotEqual(destination.texts.first?.id, note.id); XCTAssertEqual(destination.texts.first?.text, note.text)
            XCTAssertNotEqual(EditorInkSignatures.make(model.canvas.drawing), signature)
            XCTAssertEqual(model.selectedIDs, Set(destination.objectIDs))
            XCTAssertTrue(model.selectionIncludesInk); XCTAssertEqual(model.selectedStrokeIndices, [0])
            let source = try await model.workspace.pageSnapshot(origin.id)
            XCTAssertEqual(source, origin, "Copia non scrive neppure una nuova intestazione sulla pagina di origine.")
            let sourceInk = try await model.workspace.drawing(source); XCTAssertEqual(sourceInk, bytes)
            await model.performUndo(); XCTAssertEqual(model.pages.map(\.id), [origin.id]); XCTAssertTrue(NativeInkComparison.equal(model.canvas.drawing, try PKDrawing(data: bytes)))
            XCTAssertFalse(model.canUndo)
            await model.performRedo(); XCTAssertEqual(model.page?.id, destination.id)
            XCTAssertEqual(model.pages.map(\.id), [destination.id, origin.id])
        }
    }
    @MainActor func testCopyBetweenDifferentSizesFitsRichTextAndDoesNotAlterTheSource() async throws {
        try await fixture { model in
            var text = TextElement(text: "Testo ricco da scalare"); text.x = 100; text.width = 500; text.fontSize = 32
            text.rtf = RichText.data(NSAttributedString(string: text.text, attributes: [.font: UIFont.boldSystemFont(ofSize: 32)]))
            model.page?.texts = [text]; model.drawingChanged()
            let flushed = await model.flush(); XCTAssertTrue(flushed)
            let source = try XCTUnwrap(model.page)
            var small = PageSnapshot(); small.width = 240; small.height = 320
            let target = try await model.workspace.addPage(small); model.pages = try await model.workspace.pages()
            model.selectedIDs = [text.id]; model.history.clear()
            await model.transferSelection(to: target.id, copy: true)
            XCTAssertNil(model.error)
            let copied = try XCTUnwrap(model.page?.texts.first)
            XCTAssertEqual(model.selectedIDs, [copied.id])
            XCTAssertFalse(model.selectionIncludesInk); XCTAssertNil(model.selectedStrokeIndices)
            XCTAssertLessThan(copied.width, 240); XCTAssertLessThan(copied.fontSize, 32); XCTAssertNotNil(copied.rtf)
            XCTAssertEqual(copied.text, text.text); XCTAssertNotEqual(copied.id, text.id)
            let unchanged = try await model.workspace.pageSnapshot(source.id); XCTAssertEqual(unchanged, source)
            await model.performUndo(); XCTAssertNil(model.error); XCTAssertEqual(model.page?.id, source.id)
            let restored = try await model.workspace.pageSnapshot(target.id); XCTAssertTrue(restored.texts.isEmpty)
            await model.performRedo(); XCTAssertEqual(model.page?.texts.first, copied)
        }
    }
    @MainActor func testTransferOntoExistingWorkKeepsOnlyInsertedStrokesAndObjectsSelected() async throws {
        for copy in [true, false] {
            try await fixture { model in
                let note = TextElement(text: "Fonte")
                model.page?.texts = [note]
                let original = PKDrawing(strokes: [ink().strokes[0], ink().strokes[0]])
                model.canvas.drawing = original; model.drawingChanged()
                let saved = await model.flush(); XCTAssertTrue(saved)
                let origin = try XCTUnwrap(model.page)
                let storedInk = try await model.workspace.drawing(origin)
                let sourceBytes = try XCTUnwrap(storedInk)
                let first = TextElement(text: "A"), second = TextElement(text: "B")
                let existingInk = ink()
                var target = PageSnapshot()
                target.texts = [first, second]; target.objectOrder = [second.id, first.id]
                target = try await model.workspace.addPage(target)
                target.revision += 1
                let targetBytes = existingInk.dataRepresentation()
                target = try await model.workspace.save(target, drawing: targetBytes)
                model.pages = try await model.workspace.pages()
                model.chooseTool(.lasso); model.history.clear()
                // Copy a mixed selection, then exercise the ink-only move path.
                model.selectedIDs = copy ? [note.id] : []
                model.selectionIncludesInk = true; model.selectedStrokeIndices = [0]
                await model.transferSelection(to: target.id, copy: copy)
                XCTAssertNil(model.error); XCTAssertEqual(model.page?.id, target.id)
                XCTAssertEqual(model.canvas.drawing.strokes.count, 2)
                XCTAssertTrue(model.selectionIncludesInk); XCTAssertEqual(model.selectedStrokeIndices, [1])
                let transferred = try XCTUnwrap(model.page)
                let added = transferred.texts.dropFirst(2).map(\.id)
                XCTAssertEqual(added.count, copy ? 1 : 0); XCTAssertFalse(added.contains(note.id))
                XCTAssertEqual(model.selectedIDs, Set(added))
                XCTAssertEqual(transferred.orderedObjectIDs, [second.id, first.id] + added)

                model.deleteSelectedObject()
                XCTAssertEqual(model.page?.texts, target.texts)
                XCTAssertTrue(NativeInkComparison.equal(model.canvas.drawing, try PKDrawing(data: targetBytes)))
                await model.performUndo()
                XCTAssertEqual(model.page?.texts, transferred.texts)
                XCTAssertEqual(model.canvas.drawing.strokes.count, 2)
                await model.performUndo()
                XCTAssertNil(model.error); XCTAssertEqual(model.page?.id, origin.id)
                XCTAssertEqual(model.page?.texts, origin.texts)
                XCTAssertTrue(NativeInkComparison.equal(model.canvas.drawing, try PKDrawing(data: sourceBytes)))
                XCTAssertFalse(model.canUndo)
            }
        }
    }

    @MainActor func testCopyRenewsInternalTargetsAndDetachesTheUnselectedExternalTarget() async throws {
        try await fixture { model in
            let a = ShapeElement(kind: .rectangle, x: 100, y: 100, width: 80, height: 60)
            let b = ShapeElement(kind: .ellipse, x: 300, y: 100, width: 80, height: 60)
            let outside = ShapeElement(kind: .rectangle, x: 300, y: 300, width: 80, height: 60)
            var internalEdge = ConnectorElement(from: .init(objectID: a.id, x: 0, y: 0), to: .init(objectID: b.id, x: 0, y: 0))
            internalEdge.label = "Interno"
            var externalEdge = ConnectorElement(from: .init(objectID: a.id, x: 0, y: 0), to: .init(objectID: outside.id, x: 0, y: 0))
            externalEdge.label = "Esterno"
            model.page?.shapes = [a, b, outside]; model.page?.connectors = [internalEdge, externalEdge]; model.drawingChanged()
            let saved = await model.flush(); XCTAssertTrue(saved)
            let origin = try XCTUnwrap(model.page)
            model.selectedIDs = [a.id, b.id, externalEdge.id]; model.history.clear()
            await model.transferSelection(to: nil, copy: true)
            XCTAssertNil(model.error)
            let copied = try XCTUnwrap(model.page), ids = Set((copied.shapes ?? []).map(\.id))
            XCTAssertEqual(copied.shapes?.count, 2); XCTAssertEqual(copied.connectors?.count, 2)
            XCTAssertTrue(ids.isDisjoint(with: [a.id, b.id, outside.id]))
            let inside = try XCTUnwrap(copied.connectors?.first { $0.label == "Interno" })
            XCTAssertTrue(ids.contains(try XCTUnwrap(inside.from.objectID))); XCTAssertTrue(ids.contains(try XCTUnwrap(inside.to.objectID)))
            let detached = try XCTUnwrap(copied.connectors?.first { $0.label == "Esterno" })
            XCTAssertTrue(ids.contains(try XCTUnwrap(detached.from.objectID))); XCTAssertNil(detached.to.objectID)
            XCTAssertGreaterThan(detached.to.x, 0); XCTAssertGreaterThan(detached.to.y, 0)
            let unchanged = try await model.workspace.pageSnapshot(origin.id); XCTAssertEqual(unchanged, origin)
            await model.performUndo(); XCTAssertEqual(model.page?.shapes, origin.shapes); XCTAssertEqual(model.page?.connectors, origin.connectors)
            await model.performRedo(); XCTAssertEqual(model.page?.connectors, copied.connectors)
        }
    }
    @MainActor func testNewPageAtTheEndIsIndependentOfTheCurrentPagePosition() async throws {
        try await fixture { model in
            model.addStickyNote("Da spostare alla fine")
            let first = try XCTUnwrap(model.page)
            await model.addPage(); await model.addPage()
            await model.select(first)
            let order = model.pages.map(\.id), text = try XCTUnwrap(model.page?.texts.first)
            model.selectedIDs = [text.id]; model.history.clear()
            await model.transferSelection(to: nil, copy: false, newPageAtEnd: true)
            XCTAssertNil(model.error); XCTAssertEqual(model.pages.count, 4)
            let destinationID = try XCTUnwrap(model.page?.id)
            XCTAssertEqual(model.pages.map(\.id), order + [destinationID])
            XCTAssertEqual(model.page?.texts.first?.text, text.text)
            await model.performUndo(); XCTAssertEqual(model.pages.map(\.id), order)
            XCTAssertEqual(model.page?.texts, [text]); XCTAssertFalse(model.canUndo)
            await model.performRedo(); XCTAssertEqual(model.pages.map(\.id), order + [destinationID])
        }
    }
    @MainActor func testPageDragTracksNewBoundsAndHidesWhenTheSelectionEmpties() async throws {
        try await fixture { model in
            let host = CanvasHost(canvas: model.canvas); host.model = model
            host.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
            let drag = SelectionPageDragController(host: host, model: model)
            let source = try XCTUnwrap(host.subviews.first { $0.accessibilityIdentifier == "selectionDragSource" })
            @MainActor func checkFrame(_ bounds: CGRect) {
                let expected = host.surface.convert(bounds, to: host)
                XCTAssertFalse(source.isHidden)
                XCTAssertEqual(source.frame.minX, expected.minX, accuracy: 0.01)
                XCTAssertEqual(source.frame.minY, expected.minY, accuracy: 0.01)
                XCTAssertEqual(source.frame.width, expected.width, accuracy: 0.01)
                XCTAssertEqual(source.frame.height, expected.height, accuracy: 0.01)
            }
            let text = TextElement(text: "Selezione")
            model.page?.texts = [text]; model.canvas.drawing = ink()
            model.chooseTool(.objects); model.selectedIDs = [text.id]; model.selectionPageDragMode = true
            host.synchronizePage(); host.layoutIfNeeded(); drag.update()
            let textBox = RichText.bounds(text, pageHeight: try XCTUnwrap(model.page?.height))
            checkFrame(textBox)

            model.selectedIDs = []; model.selectionIncludesInk = true; model.selectedStrokeIndices = [0]
            drag.update()
            checkFrame(model.selectedInkBounds)
            XCTAssertNotNil(model.makeSelectionPageDrag())

            model.selectedStrokeIndices = []
            drag.update()
            XCTAssertTrue(source.isHidden)
            XCTAssertNil(model.makeSelectionPageDrag())
        }
    }

    @MainActor func testDirectPageTransferAndCutCloseThumbnailsAndRetireTheirDragTickets() async throws {
        try await fixture { model in
            let note = TextElement(text: "Selezione modificabile")
            model.mutatePage("Nota") { $0.texts = [note] }
            let source = try XCTUnwrap(model.page)
            await model.addPage()
            let other = try XCTUnwrap(model.page)
            await model.select(source)
            model.chooseTool(.objects); model.selectedObjectID = note.id
            model.selectionPageDragMode = true
            let drag = try XCTUnwrap(model.makeSelectionPageDrag())

            // An alternative to dropping: choose "Altra pagina" while the rail is open.
            await model.transferSelection(to: nil, copy: false)
            XCTAssertNil(model.error)
            let destination = try XCTUnwrap(model.page)
            XCTAssertNotEqual(destination.id, source.id)
            XCTAssertNotEqual(destination.id, other.id)
            let inserted = try XCTUnwrap(destination.texts.first)
            XCTAssertEqual(inserted.text, note.text)
            XCTAssertEqual(model.selectedIDs, [inserted.id])
            XCTAssertFalse(model.selectionPageDragMode)
            XCTAssertNil(model.activeSelectionPageDrag)

            model.selectionPageDragMode = true
            let next = try XCTUnwrap(model.makeSelectionPageDrag())
            XCTAssertNotEqual(next.ticket, drag.ticket)
            model.cutSelection()
            XCTAssertFalse(model.selectionPageDragMode)
            XCTAssertNil(model.activeSelectionPageDrag)
            XCTAssertTrue(model.selectedIDs.isEmpty)
            await model.pasteSelection()
            let pasted = try XCTUnwrap(model.page?.texts.first)
            XCTAssertEqual(pasted.text, note.text)
            XCTAssertEqual(model.selectedIDs, [pasted.id])
            XCTAssertFalse(model.selectionPageDragMode)
        }
    }

    @MainActor func testPrivatePageDragMovesOrCopiesWithOneUndoAndRejectsReplay() async throws {
        for copy in [false, true] {
            try await fixture { model in
                let text = TextElement(text: "Trasferimento autentico")
                model.page?.texts = [text]; model.drawingChanged()
                let saved = await model.flush(); XCTAssertTrue(saved)
                let source = try XCTUnwrap(model.page)
                let destination = try await model.workspace.addPage(PageSnapshot())
                model.pages = try await model.workspace.pages(); model.history.clear()
                model.chooseTool(.objects); model.selectedIDs = [text.id]; model.selectionPageDragMode = true
                let payload = try XCTUnwrap(model.makeSelectionPageDrag())
                let data = try JSONEncoder().encode(payload)
                try await model.completeSelectionPageDrop(data, to: destination.id, copy: copy)
                XCTAssertNil(model.error); XCTAssertEqual(model.page?.id, destination.id)
                XCTAssertEqual(model.page?.texts.first?.text, text.text)
                XCTAssertNotEqual(model.page?.texts.first?.id, text.id)
                let originAfter = try await model.workspace.pageSnapshot(source.id)
                if copy { XCTAssertEqual(originAfter, source) } else { XCTAssertTrue(originAfter.texts.isEmpty) }
                XCTAssertNil(model.activeSelectionPageDrag); XCTAssertFalse(model.selectionPageDragMode)
                do { try await model.completeSelectionPageDrop(data, to: source.id, copy: copy); XCTFail("Un ticket si consuma una sola volta") }
                catch { XCTAssertTrue(error is SelectionPageDragFailure) }
                await model.performUndo(); XCTAssertNil(model.error); XCTAssertEqual(model.page?.id, source.id)
                XCTAssertEqual(model.page?.texts, [text]); XCTAssertFalse(model.canUndo)
                let cleared = try await model.workspace.pageSnapshot(destination.id); XCTAssertTrue(cleared.texts.isEmpty)
                await model.performRedo(); XCTAssertEqual(model.page?.id, destination.id)
                XCTAssertEqual(model.page?.texts.first?.text, text.text)
            }
        }
    }
    @MainActor func testPageDragRejectsStaleForgedAndCrossWindowPayloadsWithoutWriting() async throws {
        try await fixture { model in
            let text = TextElement(text: "Non spostare")
            model.page?.texts = [text]; model.drawingChanged()
            let saved = await model.flush(); XCTAssertTrue(saved)
            let source = try XCTUnwrap(model.page)
            let target = try await model.workspace.addPage(PageSnapshot())
            model.pages = try await model.workspace.pages(); model.history.clear(); model.chooseTool(.objects)
            for scenario in 0..<9 {
                model.selectedIDs = [text.id]; model.selectionPageDragMode = true
                let valid = try XCTUnwrap(model.makeSelectionPageDrag())
                var payload = valid
                switch scenario {
                case 0: model.selectedIDs = []
                case 1: model.inkDisplayGeneration = UUID()
                case 2: model.selectionPageDragMode = false
                case 3: payload = .init(ticket: valid.ticket, documentID: UUID(), pageID: valid.pageID, owner: valid.owner, generation: valid.generation, expires: valid.expires)
                case 4: payload = .init(ticket: valid.ticket, documentID: valid.documentID, pageID: valid.pageID, owner: UUID(), generation: valid.generation, expires: valid.expires)
                case 5:
                    payload = .init(ticket: valid.ticket, documentID: valid.documentID, pageID: valid.pageID, owner: valid.owner, generation: valid.generation, expires: 0)
                    model.activeSelectionPageDrag = .init(payload: payload, objects: [text.id], includesInk: false, strokeIndices: nil)
                case 6: model.activeSelectionPageDrag = nil
                case 7: model.selectedStrokeIndices = [0]
                default: break
                }
                let data = scenario == 8 ? Data(repeating: 0, count: 4097) : try JSONEncoder().encode(payload)
                do { try await model.completeSelectionPageDrop(data, to: target.id, copy: false); XCTFail("Scenario \(scenario) deve rifiutare il trasferimento") }
                catch { XCTAssertTrue(error is SelectionPageDragFailure) }
                model.selectedStrokeIndices = nil
                let unchanged = try await model.workspace.pageSnapshot(source.id)
                let empty = try await model.workspace.pageSnapshot(target.id)
                XCTAssertEqual(unchanged, source); XCTAssertEqual(empty, target)
                XCTAssertFalse(model.canUndo); XCTAssertEqual(model.page?.id, source.id)
            }
        }
    }
}
