import XCTest
import UIKit
import PDFKit
import PencilKit
import NeuralNotesCore
@testable import NeuralNotes

final class LargePDFDocumentTests: XCTestCase {
    @MainActor func testActualFifteenHundredPagePDFImportsWithoutEagerTextAndRemainsReadable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NN-large-PDF-\(UUID())")
        let store = try NativeDocumentStore(root: root); defer { try? FileManager.default.removeItem(at: root) }
        let manifest = DocumentManifest(documentID: UUID(), notebookID: UUID()); try store.create(manifest)
        let workspace = DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID)
        let source = root.appendingPathComponent("1500-pages.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 600, height: 800)).writePDF(to: source) { renderer in
            for number in 1...1500 {
                renderer.beginPage()
                ("Pagina \(number)" as NSString).draw(at: CGPoint(x: 50, y: 80), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
            }
        }
        let pages = try await DocumentServices.importPDF(from: source, into: workspace)
        XCTAssertEqual(pages.count, 1500); XCTAssertEqual(pages.last?.pdfIndex, 1499)
        XCTAssertTrue(pages.allSatisfy { $0.recognizedText.isEmpty && $0.texts.isEmpty && $0.drawingFile == nil })
        let text = try await DocumentServices.pdfText(page: pages.last!, workspace: workspace)
        XCTAssertTrue(text.contains("Pagina 1500"))
        let firstText = try await DocumentServices.pdfText(page: pages[0], workspace: workspace)
        XCTAssertTrue(firstText.contains("Pagina 1"))
        let words = try await PDFTextReader.shared.words(url: source, index: 1499, pageWidth: 600, pageHeight: 800)
        let word = try XCTUnwrap(words.first { $0.text == "1500" })
        XCTAssertTrue(CGRect(x: 0, y: 0, width: 600, height: 800).contains(word.rect))
        let picked = try XCTUnwrap(PageWords.word(at: CGPoint(x: word.rect.midX, y: word.rect.midY), in: words))
        XCTAssertEqual(words[picked].text, "1500")
        let marks = try await PDFTextReader.shared.matches("Pagina 1500", url: source, index: 1499, pageWidth: 600, pageHeight: 800)
        XCTAssertFalse(marks.isEmpty)
        let count = DocumentRenderCache.shared.pdfOpens
        for page in [pages[0], pages[1499]] {
            let image = DocumentServices.image(page: page, drawing: PKDrawing(), workspace: workspace, maxDimension: 800)
            XCTAssertNotNil(image.cgImage)
        }
        XCTAssertEqual(DocumentRenderCache.shared.pdfOpens - count, 1)
        XCTAssertEqual(PDFDocument(url: source)?.pageCount, 1500)
        try await checkWritingBesideReader(workspace: workspace, first: pages[0], last: pages[1499])
    }

    // Exercise the real save path. Passing the same artificial revision to
    // syncMarkups in a loop cannot catch invalidation in EditorViewModel.flush.
    @MainActor private func checkWritingBesideReader(workspace: DocumentWorkspace, first: PageSnapshot,
                                                     last: PageSnapshot) async throws {
        let model = EditorViewModel(workspace: workspace)
        defer {
            UserDefaults.standard.removeObject(forKey: "editor.navigation.\(workspace.documentID)")
            UserDefaults.standard.removeObject(forKey: "editor.page.\(workspace.documentID)")
        }
        await model.open()
        model.pageNavigation = .vertical
        await model.select(first)
        let host = CanvasHost(canvas: model.canvas)
        let flow = ContinuousCanvasFlow(host: host, model: model)
        let controller = PDFStudyController(), view = PDFView()
        controller.attach(view); defer { controller.detach() }
        let file = try XCTUnwrap(first.pdfFile)
        controller.load(file: file, package: workspace.package, index: 0)
        controller.syncMarkups(from: model)
        XCTAssertEqual(controller.pageCount, 1500)
        XCTAssertEqual(controller.referencePageID(at: 1499), last.id)
        let identity = model.pageOrder.identity
        let revision = model.studyPagesRevision
        XCTAssertEqual(model.studyPDFFiles, [file])
        await model.select(last)
        XCTAssertEqual(model.page?.id, last.id)
        XCTAssertEqual(model.pageOrder[last.id], 1499)
        for i in 1...3 {
            let y = CGFloat(60 * i)
            let points = [CGFloat(30), 120].map { x in
                PKStrokePoint(location: CGPoint(x: x, y: y), timeOffset: Double(x / 300),
                    size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            let stroke = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
            model.strokeBegan()
            model.canvas.drawing = PKDrawing(strokes: model.canvas.drawing.strokes + [stroke])
            model.strokeEnded(); model.finishInkGesture()
            let saved = await model.flush()
            XCTAssertTrue(saved)
            controller.syncMarkups(from: model)
            _ = flow.updateSource()
            XCTAssertEqual(model.studyPagesRevision, revision)
            XCTAssertEqual(model.pageOrder.identity, identity)
            XCTAssertEqual(model.storedPage(last.id)?.revision, last.revision + i)
            XCTAssertEqual(controller.referenceIndexBuilds, 1)
            XCTAssertEqual(controller.markupPageVisits, 0)
            XCTAssertEqual(flow.layoutBuilds, 1)
        }
        let persisted = try await workspace.pageSnapshot(last.id)
        let data = try await workspace.drawing(persisted)
        XCTAssertEqual(try PKDrawing(data: XCTUnwrap(data)).strokes.count, 3)

        let mark = PDFMarkup(kind: .highlight, x: 45, y: 80, width: 90, height: 20, text: "Pagina")
        let applied = await model.addPDFMarkups([(last.id, mark)])
        XCTAssertTrue(applied)
        controller.syncMarkups(from: model)
        let sheet = try XCTUnwrap(view.document?.page(at: 1499))
        XCTAssertEqual(sheet.annotations.count, 1)
        await model.performUndo()
        controller.syncMarkups(from: model)
        XCTAssertTrue(sheet.annotations.isEmpty)
        await model.performRedo()
        controller.syncMarkups(from: model)
        XCTAssertEqual(sheet.annotations.count, 1)
        XCTAssertEqual(controller.markupPageVisits, 3)
        XCTAssertEqual(controller.referenceIndexBuilds, 1)
        XCTAssertEqual(model.canvas.drawing.strokes.count, 3)
        XCTAssertEqual(model.pageOrder.identity, identity)
        XCTAssertEqual(flow.layout.frame(last.id)?.id, last.id)
        let closed = await model.close()
        XCTAssertTrue(closed)
    }
}
