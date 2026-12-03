import XCTest
import UIKit
import PDFKit
import WebKit
import PencilKit
import NeuralNotesCore
@testable import NeuralNotes

final class PDFStudySnippetTests: XCTestCase {
    @MainActor private func source() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("snippet-\(UUID()).pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 600)).writePDF(to: url) { output in
            output.beginPage()
            UIColor.red.setFill(); output.cgContext.fill(CGRect(x: 40, y: 60, width: 120, height: 80))
            ("Estratto di studio" as NSString).draw(at: CGPoint(x: 45, y: 200), withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
        }
        return url
    }
    @MainActor func testSnippetUsesCropAndAllRotationsWithoutChangingPDFAndLimitsPixels() async throws {
        let url = try source(); defer { try? FileManager.default.removeItem(at: url) }
        let document = try XCTUnwrap(PDFDocument(url: url)), page = try XCTUnwrap(document.page(at: 0))
        for rotation in [0, 90, 180, 270] {
            page.rotation = rotation
            XCTAssertTrue(document.write(to: url))
            let original = try Data(contentsOf: url)
            let pdf = try XCTUnwrap(CGPDFDocument(url as CFURL)), reference = try XCTUnwrap(pdf.page(at: 1))
            let request = try XCTUnwrap(PDFSnippetRequest.make(url: url, index: 0, page: reference,
                selection: CGRect(x: 50, y: 470, width: 100, height: 60)))
            let data = try await PDFSnippetRenderer.shared.render(request)
            let image = try XCTUnwrap(UIImage(data: data)?.cgImage)
            XCTAssertEqual(image.width, Int(ceil(request.bounds.width * 2)))
            XCTAssertEqual(image.height, Int(ceil(request.bounds.height * 2)))
            var pixel = [UInt8](repeating: 0, count: 4)
            pixel.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            XCTAssertGreaterThan(pixel[0], 240); XCTAssertLessThan(pixel[1], 15); XCTAssertLessThan(pixel[2], 15)
            XCTAssertEqual(try Data(contentsOf: url), original)
            XCTAssertNil(PDFSnippetRequest.make(url: url, index: 0, page: reference, selection: CGRect(x: -500, y: -500, width: 10, height: 10)))
        }
        let huge = PDFSnippetRequest(url: url, index: 0, bounds: CGRect(x: 0, y: 0, width: 5000, height: 6000), pageSize: CGSize(width: 5000, height: 6000))
        let large = try await PDFSnippetRenderer.shared.render(huge)
        let bounded = try XCTUnwrap(UIImage(data: large)?.cgImage)
        XCTAssertLessThanOrEqual(bounded.width, 2048); XCTAssertLessThanOrEqual(bounded.height, 2048)
    }
    @MainActor func testPowerPointRendererKeepsContentAndColorsOnEachOriginalSlide() async throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let file = project.appendingPathComponent("Tests/Fixtures/SlideStudy/SlideIsolation.pptx")
        let finished = expectation(description: "DeckCraft returned the local PDF")
        var conversion: Result<URL, Error>?
        let coordinator = SlideDocumentRenderer.Coordinator(source: file, showAnimatedObjects: false) {
            conversion = $0; finished.fulfill()
        }
        let reader = SlideDocumentRenderer.makeWebView(coordinator: coordinator)
        defer { reader.stopLoading(); coordinator.cancel() }
        await fulfillment(of: [finished], timeout: 45)
        let url = try XCTUnwrap(conversion).get()
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(document.pageCount, 13)
        let opening = try XCTUnwrap(document.page(at: 0))
        let second = try XCTUnwrap(document.page(at: 1))
        let blank = try XCTUnwrap(document.page(at: 2))
        let last = try XCTUnwrap(document.page(at: 12))
        XCTAssertEqual(opening.bounds(for: .mediaBox).size, CGSize(width: 720, height: 540))
        XCTAssertTrue(opening.string?.contains("Prima slide") == true)
        XCTAssertFalse(opening.string?.contains("Seconda slide") == true)
        XCTAssertFalse(opening.string?.contains("Commento da non visualizzare") == true)
        XCTAssertTrue(opening.annotations.isEmpty)
        XCTAssertTrue(second.string?.contains("Seconda slide") == true)
        XCTAssertFalse(second.string?.contains("Prima slide") == true)
        XCTAssertTrue(blank.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        XCTAssertTrue(last.string?.contains("Tredicesima slide") == true)
        let red = try slidePixel(opening, at: CGPoint(x: 500, y: 337))
        let green = try slidePixel(second, at: CGPoint(x: 500, y: 337))
        let empty = try slidePixel(blank, at: CGPoint(x: 500, y: 337))
        let blue = try slidePixel(last, at: CGPoint(x: 500, y: 337))
        XCTAssertGreaterThan(red[0], 160); XCTAssertLessThan(red[1], 70)
        XCTAssertGreaterThan(green[1], 110); XCTAssertLessThan(green[0], 90)
        XCTAssertTrue(empty.prefix(3).allSatisfy { $0 > 240 })
        XCTAssertGreaterThan(blue[2], 160); XCTAssertLessThan(blue[0], 80)
    }

    private func slidePixel(_ page: PDFPage, at point: CGPoint) throws -> [UInt8] {
        let ref = try XCTUnwrap(page.pageRef)
        var bytes = [UInt8](repeating: 0, count: 4)
        bytes.withUnsafeMutableBytes { pixels in
            guard let context = CGContext(data: pixels.baseAddress, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return }
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            context.translateBy(x: -point.x, y: -point.y)
            context.drawPDFPage(ref)
        }
        return bytes
    }

    @MainActor func testSlideScrubberTracksScrollOffsetsAndReplacesTheNativeIndicator() async throws {
        let frame = CGRect(x: 0, y: 0, width: 400, height: 420)
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 300)).pdfData { output in
            for _ in 0..<12 { output.beginPage() }
        }
        let view = ConceptPDFView(frame: frame)
        let position = StudySlideScrollPosition()
        view.slideScroll = position
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = try XCTUnwrap(PDFDocument(data: data))
        view.setNeedsLayout()
        view.layoutIfNeeded()

        var ancestor = view.documentView?.superview
        while let candidate = ancestor, !(candidate is UIScrollView) { ancestor = candidate.superview }
        let scroll = try XCTUnwrap(ancestor as? UIScrollView)
        XCTAssertFalse(scroll.showsVerticalScrollIndicator)
        let top = -scroll.adjustedContentInset.top
        let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        let distance = bottom - top
        XCTAssertGreaterThan(distance, 0)

        func checkProgress(_ fraction: CGFloat) async throws {
            let deadline = ContinuousClock.now + .seconds(2)
            while abs((position.progress ?? -1) - fraction) > 0.001, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(try XCTUnwrap(position.progress), fraction, accuracy: 0.001)
        }

        scroll.contentOffset.y = top + distance * 0.02
        try await checkProgress(0.02)
        let visiblePage = try XCTUnwrap(view.currentPage)
        scroll.contentOffset.y += distance * 0.01
        try await checkProgress(0.03)
        XCTAssertTrue(view.currentPage === visiblePage, "The thumb must travel even within a single slide.")

        position.seek(to: 0.75)
        XCTAssertEqual(scroll.contentOffset.y, top + distance * 0.75, accuracy: 1)
        try await checkProgress(0.75)
        position.seek(to: 2)
        XCTAssertEqual(scroll.contentOffset.y, bottom, accuracy: 1)
        try await checkProgress(1)

        let pdf = ConceptPDFView(frame: frame)
        pdf.document = try XCTUnwrap(PDFDocument(data: data))
        pdf.layoutIfNeeded()
        ancestor = pdf.documentView?.superview
        while let candidate = ancestor, !(candidate is UIScrollView) { ancestor = candidate.superview }
        XCTAssertTrue(try XCTUnwrap(ancestor as? UIScrollView).showsVerticalScrollIndicator)
    }

    @MainActor func testSidePDFResumesOnSavedPageUsingANewController() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 600)).writePDF(to: url) { output in
            for _ in 0..<5 { output.beginPage() }
        }
        let reader = PDFStudyController(), view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        var saved = -1
        reader.didReadPage = { _, page in saved = page }
        reader.attach(view); reader.load(file: url.lastPathComponent, package: url.deletingLastPathComponent(), index: 0)
        reader.go(to: 3); XCTAssertEqual(reader.pageCount, 5); XCTAssertEqual(reader.currentIndex, 3); reader.detach()
        XCTAssertEqual(saved, 3)
        let next = PDFStudyController(), reopened = PDFView(frame: view.frame)
        next.attach(reopened); next.load(file: url.lastPathComponent, package: url.deletingLastPathComponent(), index: saved)
        let document = try XCTUnwrap(reopened.document)
        XCTAssertEqual(document.index(for: try XCTUnwrap(reopened.currentPage)), 3)
        next.detach()
    }
    @MainActor func testSidebarDoesNotVisitAllPDFPagesOnEveryPenRevision() throws {
        let url = try source(); defer { try? FileManager.default.removeItem(at: url) }
        let controller = PDFStudyController(), view = PDFView()
        controller.attach(view); controller.load(file: url.absoluteString, package: url.deletingLastPathComponent(), index: 0, external: url)
        var pages = (0..<1500).map { index in
            var page = PageSnapshot(); page.pdfFile = url.absoluteString; page.pdfIndex = index; return page
        }
        controller.syncMarkups(pages); XCTAssertEqual(controller.markupPageVisits, 0)
        pages[0].revision += 1; controller.syncMarkups(pages); XCTAssertEqual(controller.markupPageVisits, 0)
        pages[0].pdfMarkups = [PDFMarkup(kind: .highlight, x: 40, y: 60, width: 100, height: 20, text: "Studio")]
        controller.syncMarkups(pages); XCTAssertEqual(controller.markupPageVisits, 1)
        XCTAssertEqual(view.document?.page(at: 0)?.annotations.count, 1)
        pages[0].revision += 1; controller.syncMarkups(pages); XCTAssertEqual(controller.markupPageVisits, 1)
        pages[0].pdfMarkups = []; controller.syncMarkups(pages)
        XCTAssertEqual(controller.markupPageVisits, 2); XCTAssertEqual(view.document?.page(at: 0)?.annotations.count, 0)
        pages[0].pdfMarkups = [PDFMarkup(kind: .highlight, x: 40, y: 60, width: 100, height: 20, text: "Studio")]
        controller.syncMarkups(pages)
        pages.removeFirst(); controller.syncMarkups(pages)
        XCTAssertEqual(view.document?.page(at: 0)?.annotations.count, 0, "Deleting a notebook page must also remove its owned sidebar markup")
        controller.detach()
    }
    @MainActor func testSnippetImportIsOneUndoAndPersistsWithoutImportingPDFPages() async throws {
        let url = try source(), root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: url) }
        let store = try NativeDocumentStore(root: root), manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        let workspace = DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID)
        let model = EditorViewModel(workspace: workspace); await model.open()
        let id = try XCTUnwrap(model.page?.id), count = model.pages.count
        let pdf = try XCTUnwrap(CGPDFDocument(url as CFURL)), page = try XCTUnwrap(pdf.page(at: 1))
        let request = try XCTUnwrap(PDFSnippetRequest.make(url: url, index: 0, page: page, selection: CGRect(x: 50, y: 470, width: 100, height: 60)))
        try await model.insertPDFSnippet(request)
        XCTAssertEqual(model.page?.images.count, 1); XCTAssertEqual(model.pages.count, count)
        let inserted = try XCTUnwrap(model.page?.images.first)
        await model.performUndo(); XCTAssertEqual(model.page?.images.count, 0)
        await model.performRedo(); XCTAssertEqual(model.page?.images.first, inserted)
        let flushed = await model.flush(); XCTAssertTrue(flushed)
        let saved = try await workspace.pageSnapshot(id)
        XCTAssertEqual(saved.images.first, inserted); XCTAssertNil(saved.pdfFile)
        let closed = await model.close(); XCTAssertTrue(closed)
    }
}
