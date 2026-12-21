import XCTest
import UIKit
import PDFKit
import WebKit
import PencilKit
import NeuralNotesCore
@testable import NeuralNotes

// Model a synchronous page save or index rebuild already running on the writer.
// The timeout is only a safety release. A passing insertion must finish while
// the gate is still closed, without depending on test-machine speed.
private extension DocumentWorkspace {
    func holdWriterForSnippet(_ ready: AsyncStream<Void>.Continuation, until gate: DispatchSemaphore) -> Bool {
        ready.yield()
        ready.finish()
        return gate.wait(timeout: .now() + 10) == .success
    }
}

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
            let target = CGSize(width: request.pageSize.width * 2 + 60, height: request.pageSize.height * 2)
            let transform = try XCTUnwrap(PDFStudyController.notebookTransform(for: reference, size: target))
            let fitted = CGRect(x: 50, y: 470, width: 100, height: 60).applying(transform)
            XCTAssertEqual(fitted.minX, request.bounds.minX * 2 + 30, accuracy: 0.01)
            XCTAssertEqual(fitted.minY, request.bounds.minY * 2, accuracy: 0.01)
            XCTAssertEqual(fitted.width, request.bounds.width * 2, accuracy: 0.01)
            XCTAssertEqual(fitted.height, request.bounds.height * 2, accuracy: 0.01)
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
        XCTAssertLessThanOrEqual(bounded.width * bounded.height, 2_004_096)
    }

    @MainActor func testVisibleSnippetDoesNotReopenTheDocumentOrDecodeItsPNGOnInsertion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try NativeDocumentStore(root: root), manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        let workspace = DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID)
        let model = EditorViewModel(workspace: workspace)
        await model.open()
        let original = try XCTUnwrap(model.page)
        let generation = model.inkDisplayGeneration
        let absent = root.appendingPathComponent("not-downloaded.pdf")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 128, height: 80), format: format).image { result in
            UIColor.blue.setFill()
            result.fill(CGRect(x: 0, y: 0, width: 128, height: 80))
        }
        let bitmap = try XCTUnwrap(image.cgImage)
        let request = PDFSnippetRequest(url: absent, index: 1499, bounds: CGRect(x: 16, y: 64, width: 64, height: 40),
                                        pageSize: CGSize(width: 600, height: 800), source: .visible(.init(image: bitmap)))
        try await model.insertPDFSnippet(request)
        XCTAssertFalse(FileManager.default.fileExists(atPath: absent.path))
        let page = try XCTUnwrap(model.page)
        let inserted = try XCTUnwrap(page.images.first)
        let file = workspace.package.appendingPathComponent(inserted.file)
        let preview = try XCTUnwrap(DocumentRenderCache.shared.displayImage(file, edit: .init(), pixels: 350))
        XCTAssertTrue(preview.cgImage === bitmap, "The new PNG must not be re-decoded for the first display")
        let saved = try XCTUnwrap(UIImage(contentsOfFile: file.path)?.cgImage)
        XCTAssertEqual(saved.width, 128)
        XCTAssertEqual(saved.height, 80)
        XCTAssertEqual(model.inkDisplayGeneration, generation)
        let damage = try XCTUnwrap(page.appendedPaperDamage(since: original))
        XCTAssertTrue(damage.contains(CGRect(x: inserted.x, y: inserted.y, width: inserted.width, height: inserted.height)))
        XCTAssertLessThan(damage.width, page.width)
        XCTAssertNil(original.appendedPaperDamage(since: page))
        var rotated = page
        rotated.images[0].rotation = 45
        XCTAssertNil(rotated.appendedPaperDamage(since: original))
        var differentPage = original
        differentPage.id = UUID()
        XCTAssertNil(page.appendedPaperDamage(since: differentPage))
        _ = await model.close()
    }

    @MainActor func testAutosaveDuringSnippetStagingReusesOnlyUnchangedHistoryCost() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        let store = try NativeDocumentStore(root: root); try store.create(manifest)
        let model = EditorViewModel(workspace: DocumentWorkspace(package: store.packageURL(for: manifest.documentID),
            documentID: manifest.documentID, notebookID: manifest.notebookID))
        var original = PageSnapshot()
        original.layers = [PageLayer(id: original.id, name: "Base"), PageLayer(name: "Note")]
        original.texts = [TextElement(text: String(repeating: "Appunti ", count: 4000))]
        var saved = original
        saved.revision += 1
        saved.drawingFile = "drawings/base.drawing"
        saved.layers?[1].drawingFile = "drawings/ink.drawing"
        saved.lastEditedAt = 123456
        var live = PageLayers.rebasingDrawingReferences(original, from: saved)
        let bytes = try JSONEncoder().encode(original).count
        model.cacheHistoryBytes(bytes, for: original)
        XCTAssertNotEqual(bytes, try JSONEncoder().encode(live).count)
        XCTAssertEqual(model.historyMetadataBytes(live), bytes)
        XCTAssertNil(model.cachedHistoryBytes(for: live))
        live.texts.append(TextElement(text: "Altra modifica durante il salvataggio"))
        XCTAssertEqual(model.historyMetadataBytes(live), try JSONEncoder().encode(live).count)
    }

    @MainActor func testVisibleSnippetCommitsWhileWriterIsBusyThenSurvivesReopening() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        let store = try NativeDocumentStore(root: root)
        try store.create(manifest)
        let workspace = DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID)
        let model = EditorViewModel(workspace: workspace)
        await model.open()
        let page = try XCTUnwrap(model.page)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 1200), format: format).image {
            UIColor.systemIndigo.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 1600, height: 1200))
        }
        let request = PDFSnippetRequest(url: root.appendingPathComponent("not-opened.pdf"), index: 169,
            bounds: CGRect(x: 30, y: 40, width: 400, height: 300), pageSize: CGSize(width: 600, height: 800),
            source: .visible(.init(image: try XCTUnwrap(image.cgImage))))
        let gate = DispatchSemaphore(value: 0)
        let (ready, signal) = AsyncStream<Void>.makeStream()
        let occupied = Task.detached { await workspace.holdWriterForSnippet(signal, until: gate) }
        for await _ in ready { break }
        do {
            defer { gate.signal() }
            try await model.insertPDFSnippet(request)
            XCTAssertEqual(model.page?.images.count, 1)
            XCTAssertTrue(model.canUndo)
            XCTAssertEqual(model.selectedObjectID, model.page?.images.first?.id)
            XCTAssertEqual(model.cachedHistoryBytes(for: page), try JSONEncoder().encode(page).count)
        }
        let released = await occupied.value
        XCTAssertTrue(released, "The crop waited behind unrelated work on the document writer")
        let inserted = try XCTUnwrap(model.page?.images.first)
        let saved = try XCTUnwrap(UIImage(contentsOfFile: workspace.package.appendingPathComponent(inserted.file).path)?.cgImage)
        XCTAssertEqual(saved.width, 1600); XCTAssertEqual(saved.height, 1200)
        await model.performUndo(); XCTAssertEqual(model.page?.images, [])
        await model.performRedo(); XCTAssertEqual(model.page?.images, [inserted])
        let closed = await model.close(); XCTAssertTrue(closed)
        let next = EditorViewModel(workspace: workspace)
        await next.open()
        XCTAssertEqual(next.page?.id, page.id)
        XCTAssertEqual(next.page?.images, [inserted])
        let finished = await next.close(); XCTAssertTrue(finished)
    }

    @MainActor func testTwoVisibleSnippetsAvoidExistingPhotoTitleAndHandwritingAndUndoSeparately() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        let store = try NativeDocumentStore(root: root); try store.create(manifest)
        let workspace = DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let original = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 180), format: format).image {
            UIColor.darkGray.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        }
        let bytes = try XCTUnwrap(original.pngData())
        let file = try await workspace.storeImage(bytes)
        var photo = ImageElement(file: file, width: 160, height: 90)
        photo.x = 48; photo.y = 96; photo.photoEnhanced = true
        var title = TextElement(text: "Appunti della lezione")
        title.x = 224; title.y = 118
        var page = PageSnapshot(); page.width = 768; page.height = 1024; page.paper = .ruled
        page.images = [photo]; page.aboveInkObjects = [photo.id]; page.texts = [title]
        // Same four rows as external-snippet-170. The bottom slot looks empty
        // to an image/text-only placement pass, but contains all 80 strokes.
        let strokes = (0..<80).map { i -> PKStroke in
            let x = 56 + CGFloat(i % 20) * 32, y = 832 + CGFloat(i / 20) * 32
            let points = [0, 1, 2].map { n in
                PKStrokePoint(location: CGPoint(x: x + CGFloat(n) * 12, y: y + (n == 1 ? 12 : 0)),
                    timeOffset: Double(n) / 30, size: CGSize(width: 3, height: 3),
                    opacity: 1, force: 0.8, azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: Double(i))))
        }
        page = try await workspace.addPage(page); page.revision += 1
        _ = try await workspace.save(page, drawing: PKDrawing(strokes: strokes).dataRepresentation())
        let model = EditorViewModel(workspace: workspace)
        await model.open()
        let ink = model.canvas.drawing
        XCTAssertEqual(ink.strokes.count, 80)
        let visible = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 158), format: format).image {
            UIColor.yellow.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 200, height: 158))
            UIColor.blue.setFill(); $0.fill(CGRect(x: 200, y: 0, width: 200, height: 158))
        }
        let request = PDFSnippetRequest(url: root.appendingPathComponent("reference.pdf"), index: 169,
            bounds: CGRect(x: 100, y: 320, width: 400, height: 158), pageSize: CGSize(width: 600, height: 800),
            source: .visible(.init(image: try XCTUnwrap(visible.cgImage))))
        var occupied = [CGRect(x: photo.x, y: photo.y, width: photo.width, height: photo.height),
                        RichText.bounds(title, pageHeight: page.height)] + ink.strokes.map(\.renderBounds)
        var expected = [photo]
        for _ in 1...2 {
            try await model.insertPDFSnippet(request)
            let inserted = try XCTUnwrap(model.page?.images.last)
            let frame = CGRect(x: inserted.x, y: inserted.y, width: inserted.width, height: inserted.height)
            XCTAssertTrue(CGRect(x: 0, y: 0, width: page.width, height: page.height).contains(frame))
            XCTAssertFalse(occupied.contains(where: { $0.intersects(frame) }), "Overlapping snippet at \(frame)")
            occupied.append(frame); expected.append(inserted)
            XCTAssertEqual(model.page?.images, expected)
            XCTAssertEqual(model.page?.texts, [title])
            XCTAssertTrue(NativeInkComparison.equal(ink, model.canvas.drawing))
        }
        await model.performUndo(); XCTAssertEqual(model.page?.images, Array(expected.dropLast()))
        await model.performUndo(); XCTAssertEqual(model.page?.images, [photo])
        XCTAssertEqual(model.page?.texts, [title])
        XCTAssertEqual(model.page?.aboveInkObjects, [photo.id])
        XCTAssertTrue(NativeInkComparison.equal(ink, model.canvas.drawing))
        XCTAssertEqual(try Data(contentsOf: workspace.package.appendingPathComponent(file)), bytes)
        let closed = await model.close(); XCTAssertTrue(closed)
    }

    @MainActor func testStagedSnippetCancellationLeavesNoPartialImageOrReference() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        let store = try NativeDocumentStore(root: root)
        try store.create(manifest)
        let package = store.packageURL(for: manifest.documentID)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 64)).image { _ in }
        let request = PDFSnippetRequest(url: root.appendingPathComponent("unused.pdf"), index: 1,
            bounds: CGRect(x: 0, y: 0, width: 100, height: 64), pageSize: CGSize(width: 600, height: 800),
            source: .visible(.init(image: try XCTUnwrap(image.cgImage))))
        let staged = try await PDFSnippetRenderer().stage(request, package: package, page: PageSnapshot(), cachedBytes: nil)
        defer { staged.discard() }
        XCTAssertFalse(staged.directory.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(package.standardizedFileURL.resolvingSymlinksInPath().path + "/"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.temporaryURL.path))
        let operation = Task { @MainActor in try staged.install(in: package) }
        operation.cancel()
        do {
            _ = try await operation.value
            XCTFail("Cancelled clip was moved to the notebook")
        } catch is CancellationError { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: package.appendingPathComponent(staged.file).path))
        staged.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.directory.path))
    }

    @MainActor func testUnavailableAndCancelledViewportClipsCannotInsertAGhostOrFallBackToTheFile() async throws {
        let url = try source(), root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: url) }
        let store = try NativeDocumentStore(root: root), manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        let workspace = DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID)
        let model = EditorViewModel(workspace: workspace)
        await model.open()
        let page = try XCTUnwrap(model.page)
        let pdf = try XCTUnwrap(CGPDFDocument(url as CFURL)), reference = try XCTUnwrap(pdf.page(at: 1))
        let fileRequest = try XCTUnwrap(PDFSnippetRequest.make(url: url, index: 0, page: reference,
            selection: CGRect(x: 50, y: 470, width: 100, height: 60)))
        var unavailable = fileRequest
        unavailable.source = .visible(nil)
        do {
            try await model.insertPDFSnippet(unavailable)
            XCTFail("No fallback to opening the entire PDF after an incomplete capture")
        } catch PDFSnippetError.unavailable { }
        let pending = Task { @MainActor in try await model.insertPDFSnippet(fileRequest) }
        pending.cancel()
        do {
            try await pending.value
            XCTFail("A cancelled insertion must never reach the editor")
        } catch is CancellationError { }
        XCTAssertEqual(model.page, page)
        XCTAssertFalse(model.canUndo)
        try await model.insertPDFSnippet(fileRequest)
        XCTAssertEqual(model.page?.images.count, 1)
        _ = await model.close()
    }
    @MainActor func testPowerPointRebuildsACorruptCacheAndSeparatesAnimationModesAndSourceRevisions() async throws {
        let manager = FileManager.default
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let original = project.appendingPathComponent("Tests/Fixtures/SlideStudy/SlideIsolation.pptx")
        let file = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pptx")
        try manager.copyItem(at: original, to: file)
        defer { try? manager.removeItem(at: file) }
        let cache = try XCTUnwrap(SlideDocumentRenderer.cachedFile(for: file, showAnimatedObjects: false))
        defer { try? manager.removeItem(at: cache) }
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 720, height: 540)).writePDF(to: cache) { $0.beginPage() }
        let incomplete = await SlideDocumentRenderer.validCachedFile(for: file, showAnimatedObjects: false)
        XCTAssertNil(incomplete)
        try Data("%PDF-1.4\ntruncated".utf8).write(to: cache)
        let invalid = await SlideDocumentRenderer.validCachedFile(for: file, showAnimatedObjects: false)
        XCTAssertNil(invalid)

        let finished = expectation(description: "Rebuilt local slide cache")
        var result: Result<URL, Error>?
        let coordinator = SlideDocumentRenderer.Coordinator(source: file, showAnimatedObjects: false) {
            result = $0; finished.fulfill()
        }
        let reader = SlideDocumentRenderer.makeWebView(coordinator: coordinator)
        defer { reader.stopLoading(); coordinator.cancel() }
        await fulfillment(of: [finished], timeout: 45)
        let rebuilt = try XCTUnwrap(result).get()
        XCTAssertEqual(rebuilt, cache)
        let hit = await SlideDocumentRenderer.validCachedFile(for: file, showAnimatedObjects: false)
        XCTAssertEqual(hit, cache)
        let pdf = try XCTUnwrap(PDFDocument(url: cache))
        XCTAssertEqual(pdf.pageCount, 13)
        XCTAssertTrue(pdf.page(at: 12)?.string?.contains("Tredicesima slide") == true)
        let view = ConceptPDFView(frame: .zero)
        view.slideScroll = StudySlideScrollPosition()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        let controller = PDFStudyController()
        controller.attach(view)
        defer { controller.detach() }
        controller.load(file: file.absoluteString, package: manager.temporaryDirectory, index: 6, external: cache)
        view.frame = CGRect(x: 0, y: 0, width: 380, height: 630)
        view.setNeedsLayout(); view.layoutIfNeeded()
        let visible = try XCTUnwrap(view.page(for: CGPoint(x: 190, y: 315), nearest: true))
        let displayed = try XCTUnwrap(view.document)
        XCTAssertEqual(displayed.index(for: visible), 6)
        XCTAssertEqual(controller.currentIndex, 6)
        XCTAssertEqual(controller.outline.count, 13)
        let found = displayed.findString("Tredicesima", withOptions: .caseInsensitive)
        let match = try XCTUnwrap(found.first?.pages.first)
        XCTAssertEqual(displayed.index(for: match), 12)
        // The narrow reader shows several slides at each end of the deck.
        // Neither the outline nor the search should report the centre neighbour.
        controller.openOutline(try XCTUnwrap(controller.outline.first?.destination))
        controller.capturePosition()
        XCTAssertEqual(controller.currentIndex, 0)
        controller.submitSearch("Tredicesima")
        let deadline = Date().addingTimeInterval(10)
        while controller.finding && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(controller.finding)
        XCTAssertEqual(controller.matchIndex, 0)
        XCTAssertTrue(view.currentSelection?.pages.first === match)
        controller.capturePosition()
        XCTAssertEqual(controller.currentIndex, 12)
        XCTAssertTrue(view.bounds.intersects(view.convert(match.bounds(for: view.displayBox), from: match)))
        let slide = try XCTUnwrap(match.pageRef)
        let request = try XCTUnwrap(PDFSnippetRequest.make(url: cache, index: 12, page: slide,
            selection: CGRect(x: 496, y: 333, width: 8, height: 8)))
        let data = try await PDFSnippetRenderer.shared.render(request)
        let pixel = try XCTUnwrap(UIImage(data: data)?.cgImage)
        XCTAssertEqual(pixel.width, 16); XCTAssertEqual(pixel.height, 16)
        let otherMode = await SlideDocumentRenderer.validCachedFile(for: file, showAnimatedObjects: true)
        XCTAssertNil(otherMode)
        try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 123456789)], ofItemAtPath: file.path)
        let changed = await SlideDocumentRenderer.validCachedFile(for: file, showAnimatedObjects: false)
        XCTAssertNil(changed)
    }

    @MainActor func testSlideConversionRejectsChangingSourceBeforePublishingCachedPages() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pptx")
        try Data("first version".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let first = try XCTUnwrap(SlideDocumentRenderer.cachedFile(for: file, showAnimatedObjects: false))
        defer { try? FileManager.default.removeItem(at: first) }
        let worker = SlideDocumentRenderer.Conversion(source: file, showAnimatedObjects: false)
        let hit = await worker.lookup()
        XCTAssertNil(hit)
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 720, height: 540)).pdfData { output in
            output.beginPage()
        }
        try await worker.append(data.base64EncodedString(), size: data.count, offset: 0, length: data.count)
        try await worker.addPages(start: 0, count: 1)
        let time = try XCTUnwrap(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        try Data("other version".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: file.path)
        let latest = try XCTUnwrap(SlideDocumentRenderer.cachedFile(for: file, showAnimatedObjects: false))
        defer { try? FileManager.default.removeItem(at: latest) }
        XCTAssertNotEqual(first, latest)
        do {
            _ = try await worker.finish(slides: 1)
            XCTFail("Do not cache pages from a replaced presentation")
        } catch { XCTAssertTrue(error.localizedDescription.contains("modificata durante la conversione")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: latest.path))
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

    @MainActor private func shortSlideReader(height: CGFloat) throws -> (PDFStudyController, ConceptPDFView, UIScrollView, PDFDocument) {
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 300)).pdfData { output in
            for _ in 0..<6 { output.beginPage() }
        }
        let document = try XCTUnwrap(PDFDocument(data: data))
        let view = ConceptPDFView(frame: CGRect(x: 0, y: 0, width: 420, height: height))
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = false
        view.autoScales = false
        let controller = PDFStudyController()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        controller.preparedExternal = (url, document)
        controller.attach(view)
        controller.load(file: url.absoluteString, package: url.deletingLastPathComponent(), index: 0, external: url)
        view.scaleFactor = 1
        view.setNeedsLayout(); view.layoutIfNeeded()
        return (controller, view, try XCTUnwrap(StudySlideScrollPosition.scrollView(in: view)), document)
    }

    @MainActor func testSlideThumbRemembersBothEdgesWhenSeveralSlidesShareTheViewport() async throws {
        let (controller, view, scroll, document) = try shortSlideReader(height: 1050)
        defer { controller.detach() }
        let position = StudySlideScrollPosition()
        view.slideScroll = position
        position.bind(to: view)
        var saved: Int?
        controller.didReadPage = { _, index in saved = index }
        controller.go(to: 2)
        for index in [5, 0] {
            let progress: CGFloat = index == 0 ? 0 : 1
            controller.seekSlide(to: progress, in: position, finished: false)
            XCTAssertEqual(controller.currentIndex, index)
            controller.seekSlide(to: progress, in: position)
            await Task.yield()
            controller.capturePosition()
            let target = try XCTUnwrap(document.page(at: index))
            XCTAssertTrue(view.bounds.intersects(view.convert(target.bounds(for: view.displayBox), from: target)))
            XCTAssertEqual(controller.currentIndex, index)
            XCTAssertEqual(saved, index)
            let top = -scroll.adjustedContentInset.top
            let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            XCTAssertEqual(scroll.contentOffset.y, index == 0 ? top : bottom, accuracy: 1)
        }
        // An invalid input or a gesture left over from an older deck does nothing.
        controller.seekSlide(to: .nan, in: position)
        controller.seekSlide(to: 1, in: StudySlideScrollPosition())
        XCTAssertEqual(controller.currentIndex, 0)
        XCTAssertEqual(saved, 0)
        XCTAssertEqual(scroll.contentOffset.y, -scroll.adjustedContentInset.top, accuracy: 1)
    }

    @MainActor func testSmallScrollReleasesExplicitJumpWithoutAPDFKitPageChange() async throws {
        let (controller, view, scroll, document) = try shortSlideReader(height: 1050)
        defer { controller.detach() }
        // Both first slides clamp to the top. Pick one other than the page
        // PDFKit reports, without depending on its tie-break for visible pages.
        let centre = document.index(for: try XCTUnwrap(view.currentPage))
        let target = centre == 0 ? 1 : 0
        controller.go(to: target)
        XCTAssertEqual(controller.currentIndex, target)
        XCTAssertEqual(document.index(for: try XCTUnwrap(view.currentPage)), centre)
        var saved: Int?
        controller.didReadPage = { _, index in saved = index }
        scroll.contentOffset.y += 8
        let deadline = ContinuousClock.now + .seconds(2)
        while saved == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(document.index(for: try XCTUnwrap(view.currentPage)), centre)
        XCTAssertEqual(controller.currentIndex, centre)
        XCTAssertEqual(saved, centre)
    }

    @MainActor func testShrinkingTheSidebarReleasesAnOffscreenSlideAtTheSameOffset() async throws {
        let (controller, view, scroll, document) = try shortSlideReader(height: 750)
        defer { controller.detach() }
        let last = try XCTUnwrap(document.page(at: 5))
        controller.go(to: 5)
        let offset = scroll.contentOffset
        XCTAssertEqual(controller.currentIndex, 5)
        XCTAssertTrue(view.bounds.intersects(view.convert(last.bounds(for: view.displayBox), from: last)))
        var saved: Int?
        controller.didReadPage = { _, index in saved = index }
        view.frame.size.height = 420
        view.layoutIfNeeded()
        // Keep the same top edge even if PDFKit tries to recenter the document.
        scroll.setContentOffset(offset, animated: false)
        view.layoutIfNeeded()
        let deadline = ContinuousClock.now + .seconds(2)
        while saved == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(scroll.contentOffset.y, offset.y, accuracy: 0.1)
        XCTAssertFalse(view.bounds.intersects(view.convert(last.bounds(for: view.displayBox), from: last)))
        let visible = document.index(for: try XCTUnwrap(view.currentPage))
        XCTAssertNotEqual(visible, 5)
        XCTAssertEqual(controller.currentIndex, visible)
        XCTAssertEqual(saved, visible)
    }

    @MainActor func testSidebarManualNavigationWinsWhilePDFKitFindsTextAndKeepsMatchesUsable() async throws {
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 600)).pdfData { output in
            for index in 0..<8 {
                output.beginPage()
                let label = index == 6 ? "Termine unico" : "Pagina \(index + 1)"
                (label as NSString).draw(at: CGPoint(x: 34, y: 92), withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        let view = ConceptPDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 510))
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        let controller = PDFStudyController()
        let document = try XCTUnwrap(PDFDocument(data: data))
        controller.preparedExternal = (url, document)
        controller.attach(view)
        defer { controller.detach() }
        controller.load(file: url.absoluteString, package: url.deletingLastPathComponent(), index: 0, external: url)
        view.scaleFactor = 1
        view.setNeedsLayout(); view.layoutIfNeeded()
        let hit = try XCTUnwrap(document.page(at: 6))
        var saved: Int?
        controller.didReadPage = { _, index in saved = index }
        @MainActor func finishSearch() async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while controller.finding && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertFalse(controller.finding)
            XCTAssertEqual(controller.matches.count, 1)
            XCTAssertEqual(view.highlightedSelections?.count, 1)
            XCTAssertTrue(controller.matches.first?.pages.first === hit)
        }

        // Return and an explicit page choice in the same main actor turn.
        controller.submitSearch("Termine")
        controller.go(to: 1)
        try await finishSearch()
        controller.capturePosition()
        XCTAssertEqual(controller.currentIndex, 1)
        XCTAssertEqual(saved, 1)
        XCTAssertNil(controller.matchIndex)
        XCTAssertNil(view.currentSelection)
        controller.showMatch(.next)
        XCTAssertEqual(controller.currentIndex, 6)
        XCTAssertTrue(view.currentSelection?.pages.first === hit)
        controller.go(to: 6)
        XCTAssertEqual(controller.matchIndex, 0)
        XCTAssertTrue(view.currentSelection?.pages.first === hit)
        controller.go(to: 2)
        XCTAssertNil(controller.matchIndex)
        XCTAssertNil(view.currentSelection)
        XCTAssertFalse(controller.hasSelection)
        XCTAssertEqual(controller.matches.count, 1)

        // Invalid navigation cannot cancel a valid request.
        controller.submitSearch("unico")
        controller.go(to: document.pageCount)
        try await finishSearch()
        XCTAssertEqual(controller.matchIndex, 0)
        XCTAssertTrue(view.currentSelection?.pages.first === hit)

        // Manual selection on the requested page belongs to the reader.
        let other = try XCTUnwrap(document.page(at: 1))
        view.currentSelection = try XCTUnwrap(other.selection(for: NSRange(location: 0, length: 6)))
        controller.go(to: 1)
        XCTAssertNil(controller.matchIndex)
        XCTAssertEqual(view.currentSelection?.string, "Pagina")

        // Native PDF outlines use their own point and zoom, without a slide conversion.
        let outlinePage = try XCTUnwrap(document.page(at: 3))
        controller.submitSearch("Termine")
        controller.openOutline(PDFDestination(page: outlinePage, at: CGPoint(x: 0, y: 590)))
        try await finishSearch()
        XCTAssertNil(controller.matchIndex)
        XCTAssertFalse(view.currentSelection?.pages.first === hit)

        // PowerPoint page commands and the thumb also supersede a pending Return.
        let position = StudySlideScrollPosition()
        view.slideScroll = position
        position.bind(to: view)
        controller.submitSearch("unico")
        controller.openOutline(PDFDestination(page: other, at: .zero))
        try await finishSearch()
        XCTAssertNil(controller.matchIndex)
        XCTAssertEqual(controller.currentIndex, 1)
        controller.submitSearch("Termine")
        controller.seekSlide(to: 0, in: position)
        try await finishSearch()
        controller.capturePosition()
        XCTAssertNil(controller.matchIndex)
        XCTAssertEqual(controller.currentIndex, 0)
        XCTAssertEqual(saved, 0)
        let scroll = try XCTUnwrap(StudySlideScrollPosition.scrollView(in: view))
        XCTAssertEqual(scroll.contentOffset.y, -scroll.adjustedContentInset.top, accuracy: 1)
        let first = try XCTUnwrap(document.page(at: 0))
        XCTAssertTrue(view.bounds.intersects(view.convert(first.bounds(for: view.displayBox), from: first)))
        controller.showMatch(.previous)
        XCTAssertEqual(controller.currentIndex, 6)
        XCTAssertTrue(view.currentSelection?.pages.first === hit)
    }

    @MainActor func testSideSearchTracksThePageNotTheMatchNumberAndReleasesItOnScroll() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 300)).writePDF(to: url) { context in
            for index in 0..<6 {
                context.beginPage()
                if index == 3 {
                    let style: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14)]
                    ("Termine" as NSString).draw(at: CGPoint(x: 12, y: 22), withAttributes: style)
                    ("Termine" as NSString).draw(at: CGPoint(x: 320, y: 246), withAttributes: style)
                }
            }
        }
        let view = ConceptPDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 760))
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        let controller = PDFStudyController()
        var saved: Int?
        controller.didReadPage = { _, index in saved = index }
        controller.attach(view)
        defer { controller.detach() }
        controller.load(file: url.lastPathComponent, package: url.deletingLastPathComponent(), index: 0)
        view.setNeedsLayout(); view.layoutIfNeeded()
        let document = try XCTUnwrap(view.document)
        let page = try XCTUnwrap(document.page(at: 3))
        controller.submitSearch("Termine")
        let deadline = Date().addingTimeInterval(10)
        while controller.finding && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(controller.finding)
        XCTAssertEqual(controller.matches.count, 2)
        XCTAssertEqual(controller.matchIndex, 0)
        controller.capturePosition()
        XCTAssertEqual(controller.currentIndex, 3)
        XCTAssertEqual(saved, 3)

        view.scaleFactor = 2
        view.layoutIfNeeded()
        controller.showMatch(.next)
        let selected = try XCTUnwrap(view.currentSelection)
        XCTAssertEqual(controller.matchIndex, 1)
        XCTAssertTrue(selected.pages.first === page)
        XCTAssertTrue(view.bounds.contains(view.convert(selected.bounds(for: page), from: page)))
        controller.capturePosition()
        XCTAssertEqual(controller.currentIndex, 3)
        XCTAssertEqual(saved, 3)

        let scroll = try XCTUnwrap(StudySlideScrollPosition.scrollView(in: view))
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top), animated: false)
        view.layoutIfNeeded()
        controller.capturePosition()
        let visible = document.index(for: try XCTUnwrap(view.currentPage))
        XCTAssertNotEqual(visible, 3)
        XCTAssertEqual(controller.currentIndex, visible)
        XCTAssertEqual(saved, visible)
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
    @MainActor func testSidebarSkipsRepeatedIndexingAndRebuildsAfterReplacingTheDocumentOrView() throws {
        let url = try source(), other = try source()
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: other) }
        let controller = PDFStudyController(), view = PDFView()
        defer { controller.detach() }
        let file = url.lastPathComponent, folder = url.deletingLastPathComponent()
        controller.attach(view); controller.load(file: file, package: folder, index: 0)
        var pages = (0..<1500).map { index in
            var page = PageSnapshot(); page.pdfFile = file; page.pdfIndex = index; return page
        }
        pages[0].pdfMarkups = [PDFMarkup(kind: .highlight, x: 40, y: 60, width: 100, height: 20, text: "Studio")]
        let active = pages[0].id
        for _ in 0..<50 { controller.syncMarkups(pages, revision: 1, activePageID: active) }
        XCTAssertEqual(controller.referenceIndexBuilds, 1)
        XCTAssertEqual(controller.markupPageVisits, 1)
        XCTAssertEqual(controller.referencePageID(at: 0), active)
        let original = try XCTUnwrap(view.document?.page(at: 0)?.annotations.first)
        pages[0].pdfMarkups?.append(PDFMarkup(kind: .underline, x: 20, y: 90, width: 60, height: 18, text: "Riga"))
        controller.syncMarkups(pages, revision: 2, activePageID: active)
        XCTAssertEqual(view.document?.page(at: 0)?.annotations.count, 2)
        XCTAssertTrue(view.document?.page(at: 0)?.annotations.contains { $0 === original } == true)

        controller.detach(); controller.attach(view); controller.load(file: file, package: folder, index: 0)
        controller.syncMarkups(pages, revision: 2, activePageID: active)
        XCTAssertEqual(view.document?.page(at: 0)?.annotations.count, 2)
        let replacement = PDFView()
        controller.attach(replacement); controller.load(file: file, package: folder, index: 0)
        controller.syncMarkups(pages, revision: 2, activePageID: active)
        XCTAssertEqual(replacement.document?.page(at: 0)?.annotations.count, 2)
        controller.load(file: other.lastPathComponent, package: folder, index: 0)
        controller.syncMarkups(pages, revision: 2, activePageID: active)
        XCTAssertNil(controller.referencePageID(at: 0))
        XCTAssertEqual(replacement.document?.page(at: 0)?.annotations.count, 0)
    }

    @MainActor func testSidebarUsesOneActiveCopyForItsAnnotationGeometryLinksAndTextSelections() throws {
        let url = try source(); defer { try? FileManager.default.removeItem(at: url) }
        let controller = PDFStudyController(), view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        controller.attach(view); defer { controller.detach() }
        controller.load(file: url.lastPathComponent, package: url.deletingLastPathComponent(), index: 0)
        let pdfPage = try XCTUnwrap(view.document?.page(at: 0))
        var first = PageSnapshot(); first.pdfFile = url.lastPathComponent; first.pdfIndex = 0
        first.width = 400; first.height = 600
        var copy = first; copy.id = UUID()
        let layer = PageLayer(name: "Evidenziazioni")
        copy.layers = [PageLayer(id: copy.id, name: "Base"), layer]
        var mark = PDFMarkup(kind: .highlight, x: 40, y: 60, width: 100, height: 20, text: "Studio")
        mark.layerID = layer.id
        copy.pdfMarkups = [mark]
        controller.syncMarkups([first, copy], revision: 1)
        XCTAssertEqual(controller.referencePageID(at: 0), first.id)
        XCTAssertTrue(pdfPage.annotations.isEmpty)
        controller.syncMarkups([first, copy], revision: 1, activePageID: copy.id)
        XCTAssertEqual(controller.referencePageID(at: 0), copy.id)
        XCTAssertEqual(pdfPage.annotations.count, 1)
        XCTAssertEqual(try XCTUnwrap(pdfPage.annotations.first).bounds.width, 100, accuracy: 0.1)
        view.currentSelection = pdfPage.selection(for: NSRange(location: 0, length: 5))
        let marks = controller.markups(kind: .underline, pages: [first, copy])
        XCTAssertEqual(try XCTUnwrap(marks.first).0, copy.id)
        copy.width = 800; copy.height = 1200
        controller.syncMarkups([first, copy], revision: 2, activePageID: copy.id)
        XCTAssertEqual(pdfPage.annotations.count, 1)
        XCTAssertEqual(try XCTUnwrap(pdfPage.annotations.first).bounds.width, 50, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(pdfPage.annotations.first).bounds.minX, 20, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(pdfPage.annotations.first).bounds.minY, 560, accuracy: 0.1)
        let resized = controller.markups(kind: .underline, pages: [first, copy])
        let firstMark = try XCTUnwrap(marks.first).1
        let resizedMark = try XCTUnwrap(resized.first).1
        XCTAssertEqual(resizedMark.width, firstMark.width * 2, accuracy: 0.1)
        XCTAssertEqual(resizedMark.y, firstMark.y * 2, accuracy: 0.1)
        copy.layers?[1].isVisible = false
        controller.syncMarkups([first, copy], revision: 3, activePageID: copy.id)
        XCTAssertTrue(pdfPage.annotations.isEmpty)
        copy.layers?[1].isVisible = true; copy.layers?[1].opacity = 0
        controller.syncMarkups([first, copy], revision: 4, activePageID: copy.id)
        XCTAssertTrue(pdfPage.annotations.isEmpty)
        copy.layers?[1].opacity = 1
        copy.layers?[1].composition = LayerComposition(opacity: 0, markups: [mark.id])
        controller.syncMarkups([first, copy], revision: 5, activePageID: copy.id)
        XCTAssertTrue(pdfPage.annotations.isEmpty)
        copy.layers?[1].composition = nil
        controller.syncMarkups([first, copy], revision: 6, activePageID: copy.id)
        XCTAssertEqual(pdfPage.annotations.count, 1)
        controller.syncMarkups([first, copy], revision: 6, activePageID: first.id)
        XCTAssertTrue(pdfPage.annotations.isEmpty)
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
    @MainActor func testCropPreviewAndOutputStayOnTheStartingSlideAfterResizeAndReverseDrag() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("slides-\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 300)).writePDF(to: url) { context in
            context.beginPage(); context.beginPage()
        }
        let document = try XCTUnwrap(PDFDocument(url: url))
        let a = try XCTUnwrap(document.page(at: 0)), b = try XCTUnwrap(document.page(at: 1))
        let view = ConceptPDFView(frame: CGRect(x: 0, y: 0, width: 460, height: 760))
        view.displayMode = .singlePageContinuous; view.displayDirection = .vertical
        view.document = document; view.snippetURL = url; view.snippetMode = true
        view.scaleFactor = 1; view.setNeedsLayout(); view.layoutIfNeeded()
        let overlay = try XCTUnwrap(view.subviews.compactMap { $0 as? PDFSnippetOverlay }.first)
        var requests: [PDFSnippetRequest] = []
        view.onSnippet = { requests.append($0) }
        overlay.begin(at: view.convert(CGPoint(x: 100, y: 180), from: a))
        view.frame.size.width = 380; view.scaleFactor = 0.8; view.layoutIfNeeded()
        let end = view.convert(CGPoint(x: 360, y: 260), from: b)
        let preview = try XCTUnwrap(overlay.update(to: end))
        let expected = view.convert(CGRect(x: 100, y: 0, width: 260, height: 180), from: a)
        XCTAssertEqual(preview.minX, expected.minX, accuracy: 1)
        XCTAssertEqual(preview.minY, expected.minY, accuracy: 1)
        XCTAssertEqual(preview.maxX, expected.maxX, accuracy: 1)
        XCTAssertEqual(preview.maxY, expected.maxY, accuracy: 1)
        overlay.update(to: end, finish: true)
        let first = try XCTUnwrap(requests.first)
        XCTAssertEqual(first.index, 0)
        XCTAssertEqual(first.bounds.minY, 120, accuracy: 1)
        XCTAssertEqual(first.bounds.maxY, 300, accuracy: 1)
        XCTAssertFalse(view.snippetMode)

        view.snippetMode = true
        overlay.begin(at: view.convert(CGPoint(x: 340, y: 240), from: b))
        overlay.update(to: view.convert(CGPoint(x: 40, y: 40), from: b), finish: true)
        XCTAssertEqual(requests.count, 2)
        let last = try XCTUnwrap(requests.last)
        XCTAssertEqual(last.index, 1)
        XCTAssertEqual(last.bounds.minX, 40, accuracy: 1)
        XCTAssertEqual(last.bounds.minY, 60, accuracy: 1)
        XCTAssertEqual(last.bounds.width, 300, accuracy: 1)
        XCTAssertEqual(last.bounds.height, 200, accuracy: 1)
    }

    @MainActor func testRepeatedAndTallSnippetsFitTheZoomedNotebookViewportWithoutMovingIt() async throws {
        let url = try source(), root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: url) }
        let store = try NativeDocumentStore(root: root), manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        let workspace = DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID)
        let model = EditorViewModel(workspace: workspace); await model.open()
        let page = try XCTUnwrap(model.page)
        let host = CanvasHost(canvas: model.canvas); host.model = model; model.pagePresenter = host
        host.frame = CGRect(x: 0, y: 0, width: 560, height: 700)
        host.synchronizePage(); host.layoutIfNeeded()
        host.centerWritingArea(CGPoint(x: page.width * 0.8, y: page.height * 0.8))
        let visible = host.surface.convert(host.bounds, from: host)
        XCTAssertGreaterThan(visible.minY, 120)
        let zoom = model.canvas.zoomScale, offset = model.canvas.contentOffset
        let pdf = try XCTUnwrap(CGPDFDocument(url as CFURL)), reference = try XCTUnwrap(pdf.page(at: 1))
        let small = try XCTUnwrap(PDFSnippetRequest.make(url: url, index: 0, page: reference,
            selection: CGRect(x: 50, y: 470, width: 40, height: 25)))
        try await model.insertPDFSnippet(small)
        let first = model.selectionBounds
        XCTAssertTrue(visible.contains(first))
        let image = try XCTUnwrap(model.page?.images.first)
        let stored = try XCTUnwrap(UIImage(contentsOfFile: workspace.package.appendingPathComponent(image.file).path)?.cgImage)
        XCTAssertEqual(stored.width, 80); XCTAssertEqual(stored.height, 50)
        try await model.insertPDFSnippet(small)
        XCTAssertTrue(visible.contains(model.selectionBounds))
        XCTAssertFalse(first.intersects(model.selectionBounds))

        let tall = try XCTUnwrap(PDFSnippetRequest.make(url: url, index: 0, page: reference,
            selection: CGRect(x: 20, y: 50, width: 45, height: 470)))
        try await model.insertPDFSnippet(tall)
        let last = try XCTUnwrap(model.page?.images.last)
        XCTAssertTrue(visible.contains(model.selectionBounds))
        XCTAssertEqual(last.width / last.height, 45.0 / 470.0, accuracy: 0.001)
        XCTAssertEqual(model.canvas.zoomScale, zoom); XCTAssertEqual(model.canvas.contentOffset, offset)
        XCTAssertEqual(model.selectedIDs, [last.id]); XCTAssertEqual(model.tool, .objects)
        await model.performUndo(); XCTAssertEqual(model.page?.images.count, 2)
        await model.performRedo(); XCTAssertEqual(model.page?.images.last, last)
        _ = await model.close()
    }

    @MainActor func testExcerptIsPlacedAndSelectedOnTheActiveLayerAndRetainsItsSourceOnUndoRedo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try NativeDocumentStore(root: root), manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        let workspace = DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID)
        let model = EditorViewModel(workspace: workspace); await model.open()
        let page = try XCTUnwrap(model.page), layer = PageLayer(name: "Estratti")
        model.page?.layers = [PageLayer(id: page.id, name: "Base"), layer]
        model.activeLayerID = layer.id
        let source = try await workspace.addPage()
        model.pages = try await workspace.pages()
        XCTAssertTrue(model.insertPDFExcerpt(TextElement(text: "Prima citazione")))
        let first = model.selectionBounds
        var second = TextElement(text: "Seconda citazione")
        second.pageLink = PageLinkTarget(documentID: workspace.documentID, pageID: source.id)
        XCTAssertTrue(model.insertPDFExcerpt(second))
        XCTAssertEqual(model.tool, .objects); XCTAssertEqual(model.selectedIDs, [second.id])
        XCTAssertFalse(first.intersects(model.selectionBounds))
        XCTAssertEqual(model.page?.texts.last?.layerID, layer.id)
        await model.performUndo(); XCTAssertEqual(model.page?.texts.count, 1)
        await model.performRedo(); XCTAssertEqual(model.page?.texts.last?.pageLink, second.pageLink)
        model.page?.layers?[1].isLocked = true
        XCTAssertFalse(model.insertPDFExcerpt(TextElement(text: "Da non inserire")))
        XCTAssertEqual(model.page?.texts.count, 2)
        _ = await model.close()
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
