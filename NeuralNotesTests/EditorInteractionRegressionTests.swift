import XCTest
import UIKit
import PencilKit
import NeuralNotesCore
@testable import NeuralNotes

final class EditorInteractionRegressionTests: XCTestCase {
    @MainActor private func fixture(_ body: @MainActor (EditorViewModel, CanvasHost) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try NativeDocumentStore(root: root), manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        let model = EditorViewModel(workspace: DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID))
        await model.open()
        let host = CanvasHost(canvas: model.canvas); host.model = model; model.pagePresenter = host
        host.frame = CGRect(x: 0, y: 0, width: 1000, height: 800); host.synchronizePage(); host.layoutIfNeeded()
        host.interaction = CanvasInteraction(host: host, model: model)
        host.drawingAssistant = CanvasDrawingAssistant(host: host, model: model); model.drawingAssistant = host.drawingAssistant
        do { try await body(model, host); _ = await model.close() } catch { _ = await model.close(); throw error }
    }
    @MainActor private func ink() -> PKStroke {
        let controls = [CGPoint(x: 130, y: 150), CGPoint(x: 240, y: 180)].enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.1, size: .init(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: controls, creationDate: Date()))
    }
    func testInkRowsMatchLinearRenderingInOriginalOrderIncludingTallAndTransformedStrokes() {
        var index = InkRowIndex<Int>()
        var boxes: [CGRect] = []
        func insert(_ box: CGRect) {
            index.insert(boxes.count, in: box)
            boxes.append(box)
        }
        insert(CGRect(x: 0, y: -64, width: 20, height: 900))
        insert(CGRect(x: 8, y: 30, width: 25, height: 35))
        insert(CGRect(x: 1, y: -100, width: 14, height: 120))
        for i in 0..<1200 {
            insert(CGRect(x: CGFloat(i % 41) * 9, y: CGFloat((i * 43) % 1200) - 60,
                          width: 30, height: CGFloat(3 + i % 45)))
        }
        insert(CGRect(x: 4, y: -100_000, width: 25, height: 200_000))
        for y in stride(from: -100, through: 1200, by: 13) {
            let query = CGRect(x: 2, y: CGFloat(y), width: 48, height: 39)
            let expected = boxes.indices.filter { boxes[$0].intersects(query) }
            let matches = index.matches(query)
            XCTAssertEqual(matches.values, expected)
            XCTAssertEqual(index.intersects(query), !expected.isEmpty)
            XCTAssertLessThan(matches.examined, 220)
        }
        let whole = CGRect(x: -100, y: -500, width: 600, height: 3000)
        XCTAssertEqual(index.matches(whole).values, Array(boxes.indices))
        XCTAssertFalse(index.intersects(CGRect(x: 800, y: -30, width: 10, height: 40)))
        XCTAssertTrue(index.matches(.null).values.isEmpty)
    }

    @MainActor func testDensePageRepaintsOnlyNewOrChangedPenTailsAndNeverReusesThemAfterUndo() async throws {
        try await fixture { model, host in
            host.surface.package = model.workspace.package
            model.chooseTool(.pen); model.editShapePreferences { $0.mode = .off }
            let source = self.ink()
            let points = [CGPoint(x: 90, y: 165), CGPoint(x: 340, y: 165)].enumerated().map { i, point in
                PKStrokePoint(location: point, timeOffset: Double(i) * 0.1, size: .init(width: 24, height: 24),
                              opacity: 0.7, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            let marker = PKStroke(ink: PKInk(.marker, color: .yellow), path: PKStrokePath(controlPoints: points, creationDate: Date()))
            var baseline = [marker]
            for i in 0..<1000 {
                let t = CGAffineTransform(translationX: CGFloat(i % 25) * 12, y: 220 + CGFloat(i / 25) * 8)
                baseline.append(PKStroke(ink: source.ink, path: source.path, transform: t, mask: nil))
            }
            model.installNativeInk(PKDrawing(strokes: baseline))
            host.synchronizePage(); host.layoutIfNeeded()
            let overlay = host.markerReadability
            overlay.layer.displayIfNeeded()
            let visits = overlay.indexedStrokeVisits, builds = overlay.compositionBuilds
            XCTAssertGreaterThanOrEqual(visits, baseline.count)
            @MainActor func bluePixelCount() throws -> Int {
                let center = host.surface.convert(CGPoint(x: 185, y: 165), to: overlay)
                var rgba = [UInt8](repeating: 0, count: 32 * 24 * 4)
                try rgba.withUnsafeMutableBytes { bytes in
                    let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 32, height: 24,
                        bitsPerComponent: 8, bytesPerRow: 32 * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                    context.translateBy(x: 16 - center.x, y: 12 - center.y)
                    overlay.layer.render(in: context)
                }
                var count = 0
                for offset in stride(from: 0, to: rgba.count, by: 4) {
                    let red = Int(rgba[offset])
                    let blue = Int(rgba[offset + 2])
                    let alpha = rgba[offset + 3]
                    if blue > red + 60 && alpha > 160 { count += 1 }
                }
                return count
            }
            let delegate = PencilCanvas.Coordinator(model: model)
            delegate.canvasViewDidBeginUsingTool(model.canvas)
            model.canvas.drawing = PKDrawing(strokes: baseline + [source])
            delegate.canvasViewDrawingDidChange(model.canvas)
            overlay.layer.displayIfNeeded()
            let first = overlay.paintCount
            XCTAssertEqual(try bluePixelCount(), 0)
            XCTAssertEqual(overlay.lastPenCandidates, 1)
            XCTAssertEqual(overlay.indexedStrokeVisits, visits)
            // A second delivery at identical coordinates but with different
            // ink must update the pixels. The following identical commit must not.
            let blue = PKStroke(ink: PKInk(.pen, color: .blue), path: source.path, transform: source.transform,
                                mask: source.mask, randomSeed: source.randomSeed)
            model.canvas.drawing = PKDrawing(strokes: baseline + [blue])
            delegate.canvasViewDrawingDidChange(model.canvas)
            overlay.layer.displayIfNeeded()
            XCTAssertGreaterThan(overlay.paintCount, first)
            XCTAssertGreaterThan(try bluePixelCount(), 0)
            let delivered = overlay.paintCount
            delegate.canvasViewDidEndUsingTool(model.canvas)
            model.finishInkGesture(); overlay.layer.displayIfNeeded()
            XCTAssertEqual(overlay.paintCount, delivered)
            XCTAssertEqual(overlay.compositionBuilds, builds)
            XCTAssertEqual(overlay.indexedStrokeVisits, visits)
            XCTAssertEqual(overlay.lastPenCandidates, 1)
            // The next stroke has no live callback. Only the previous tail
            // joins the stable index. Confirm history still captures both.
            model.strokeBegan()
            model.canvas.drawing = PKDrawing(strokes: baseline + [blue, source])
            model.strokeEnded(); model.finishInkGesture(); overlay.layer.displayIfNeeded()
            XCTAssertGreaterThan(overlay.paintCount, delivered)
            XCTAssertEqual(overlay.indexedStrokeVisits, visits + 1)
            XCTAssertLessThanOrEqual(overlay.lastPenCandidates, 4)
            XCTAssertEqual(overlay.compositionBuilds, builds)
            await model.performUndo(); host.synchronizePage(); overlay.layer.displayIfNeeded()
            XCTAssertEqual(model.canvas.drawing.strokes.count, baseline.count + 1)
            XCTAssertGreaterThan(overlay.indexedStrokeVisits, visits + 1)
            await model.performUndo(); host.synchronizePage(); overlay.layer.displayIfNeeded()
            XCTAssertEqual(model.canvas.drawing.strokes.count, baseline.count)
            XCTAssertEqual(overlay.lastPenCandidates, 0)
            XCTAssertEqual(try bluePixelCount(), 0)
            await model.performRedo(); host.synchronizePage(); overlay.layer.displayIfNeeded()
            XCTAssertGreaterThan(try bluePixelCount(), 0)
            XCTAssertEqual(model.canvas.drawing.strokes.count, baseline.count + 1)
            XCTAssertGreaterThan(overlay.lastPenCandidates, 0)
        }
    }

    @MainActor func testPenReusesMarkerAndPhotoCompositionAndOnlyRepaintsIntersections() async throws {
        try await fixture { model, host in
            host.surface.package = model.workspace.package
            let file = "attachments/pen-photo.png"
            let image = UIGraphicsImageRenderer(size: CGSize(width: 500, height: 400)).image { output in
                UIColor.cyan.setFill(); output.fill(CGRect(x: 0, y: 0, width: 500, height: 400))
            }
            let url = try await model.workspace.url(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try XCTUnwrap(image.pngData()).write(to: url)
            model.page?.images = [ImageElement(file: file, width: 380, height: 400)]
            host.synchronizePage(); host.layoutIfNeeded()
            let paper = host.emptyInkCover
            paper.displayPaperIfNeeded()
            model.chooseTool(.marker)
            model.editWriting { $0.markerMode = .freehand; $0.markerOpacity = 0.85 }
            let highlight = try XCTUnwrap(MarkerWordSession(host: host, model: model))
            XCTAssertTrue(host.paperDetail === paper)
            highlight.move([CGPoint(x: 100, y: 165), CGPoint(x: 320, y: 165)])
            highlight.finish(cancelled: false)
            let marker = try XCTUnwrap(model.canvas.drawing.strokes.first)
            XCTAssertEqual(try XCTUnwrap(marker.path.first).opacity, 0.85, accuracy: 0.001)
            model.chooseTool(.pen); model.editShapePreferences { $0.mode = .off }
            host.synchronizePage()
            let overlay = host.markerReadability
            overlay.layer.displayIfNeeded()
            let builds = overlay.compositionBuilds, paints = overlay.paintCount
            XCTAssertGreaterThan(builds, 0)
            for i in 0..<12 {
                let source = ink()
                let stroke = PKStroke(ink: source.ink, path: source.path,
                    transform: CGAffineTransform(translationX: 0, y: CGFloat(180 + 4 * i)), mask: nil)
                model.strokeBegan()
                model.canvas.drawing = PKDrawing(strokes: model.canvas.drawing.strokes + [stroke])
                model.strokeEnded(); model.finishInkGesture()
                overlay.layer.displayIfNeeded()
            }
            XCTAssertEqual(overlay.paintCount, paints)
            overlay.beginPen(at: CGPoint(x: 130, y: 400), width: 3)
            XCTAssertNil(overlay.layer.mask)
            let dot = CGPoint(x: 130, y: 165)
            overlay.beginPen(at: dot, width: 3)
            let mask = try XCTUnwrap(overlay.layer.mask as? CAShapeLayer)
            let center = host.surface.convert(dot, to: overlay)
            XCTAssertFalse(try XCTUnwrap(mask.path).contains(center, using: .evenOdd))
            overlay.revealPen([dot, dot])
            XCTAssertTrue(overlay.layer.mask === mask)
            overlay.revealPen([CGPoint(x: 148, y: 165)])
            XCTAssertFalse(try XCTUnwrap(mask.path).contains(center, using: .evenOdd))
            overlay.endPen(); XCTAssertNil(overlay.layer.mask)
            XCTAssertEqual(overlay.paintCount, paints)
            XCTAssertEqual(overlay.compositionBuilds, builds)
            overlay.beginPen(at: CGPoint(x: 130, y: 140), width: 3)
            overlay.revealPen([CGPoint(x: 200, y: 185)])
            XCTAssertNotNil(overlay.layer.mask)
            overlay.endPen(); XCTAssertNil(overlay.layer.mask)
            model.strokeBegan()
            model.canvas.drawing = PKDrawing(strokes: model.canvas.drawing.strokes + [ink()])
            model.strokeEnded(); model.finishInkGesture()
            overlay.layer.displayIfNeeded()
            XCTAssertGreaterThan(overlay.paintCount, paints)
            XCTAssertEqual(overlay.compositionBuilds, builds)
            XCTAssertEqual(model.canvas.drawing.strokes.count, 14)
            await model.performUndo(); XCTAssertEqual(model.canvas.drawing.strokes.count, 13)
            await model.performRedo(); XCTAssertEqual(model.canvas.drawing.strokes.count, 14)
        }
    }

    @MainActor private func firstVisibleSearchMatch(_ host: CanvasHost, file: StaticString = #filePath, line: UInt = #line) throws -> CGPoint {
        let overlay = host.searchHighlight
        XCTAssertFalse(overlay.isResolving, file: file, line: line)
        XCTAssertFalse(overlay.isHidden, file: file, line: line)
        let box = try XCTUnwrap(overlay.highlightedRects.first, file: file, line: line)
        let point = CGPoint(x: box.midX, y: box.midY)
        XCTAssertTrue(host.bounds.contains(host.surface.convert(point, to: host)), file: file, line: line)
        return point
    }

    @MainActor func testGlobalAndDocumentSearchCenterTheChosenIdenticalTextBoxOnTheSamePage() async throws {
        try await fixture { model, host in
            let page = try XCTUnwrap(model.page)
            let top = TextElement(text: "Energia")
            var bottom = TextElement(text: top.text)
            bottom.y = page.height - 90
            model.editText([top, bottom])
            let saved = await model.flush()
            XCTAssertTrue(saved)
            host.synchronizePage(); host.layoutIfNeeded()

            let global = try XCTUnwrap(LibrarySearchRequest("energia"))
            let hits = try await global.results(in: model.workspace, limit: 200)
            XCTAssertEqual(hits.count, 2)
            let second = try XCTUnwrap(hits.dropFirst().first)
            XCTAssertEqual(second.locationDescription, "Pagina 1 · Testo · Risultato 2")
            model.enqueueGlobalSearch(EditorSearchDestination(result: second, query: global.text))
            await model.consumeGlobalSearch()
            host.alignSurface()
            let topArea = RichText.bounds(top, pageHeight: page.height)
            let bottomArea = RichText.bounds(bottom, pageHeight: page.height)
            XCTAssertTrue(bottomArea.contains(try firstVisibleSearchMatch(host)))
            XCTAssertFalse(host.bounds.intersects(host.surface.convert(topArea, to: host)))

            let local = try XCTUnwrap(LibrarySearchRequest(inDocument: "energia"))
            let localHits = try await local.results(in: model.workspace, limit: 200)
            let first = try XCTUnwrap(localHits.first)
            model.searchFocus = EditorSearchDestination(result: first, query: local.text).focus
            host.alignSurface()
            XCTAssertTrue(topArea.contains(try firstVisibleSearchMatch(host)))
            XCTAssertFalse(host.bounds.intersects(host.surface.convert(bottomArea, to: host)))
        }
    }

    @MainActor func testDocumentSearchCentersFirstMatchOfSelectedRepeatedLineAfterEmoji() async throws {
        try await fixture { model, host in
            let row = "👩🏽‍🔬 Energia e altra energia"
            let text = TextElement(text: row + String(repeating: "\n", count: 20) + row)
            model.editText([text])
            let saved = await model.flush()
            XCTAssertTrue(saved)
            host.synchronizePage(); host.layoutIfNeeded()
            let request = try XCTUnwrap(LibrarySearchRequest(inDocument: "energia"))
            let hits = try await request.results(in: model.workspace, limit: 200)
            XCTAssertEqual(hits.count, 2)
            let second = try XCTUnwrap(hits.dropFirst().first)
            model.searchFocus = EditorSearchDestination(result: second, query: request.text).focus
            host.alignSurface()

            // Each line contains two matches. Only the first starts with a capital E.
            let point = try firstVisibleSearchMatch(host)
            let height = try XCTUnwrap(model.page?.height)
            let index = try XCTUnwrap(RichText.characterIndex(at: point, text: text, pageHeight: height))
            let expected = (text.text as NSString).range(of: "Energia", options: .backwards)
            XCTAssertTrue(NSLocationInRange(index, expected))
        }
    }

    @MainActor func testDocumentSearchCentersSelectedPDFLineAfterTwoMatchesOnFirstLine() async throws {
        try await assertPDFSearchCentersBottomLine(after: ["Energia ed energia"], selecting: 1,
                                                   wordMatches: [[0], [2], [3]])
    }

    @MainActor func testFirstLiteralPDFResultSkipsEarlierHyphenatedWord() async throws {
        // The Lens joins the two words at the top. Only the bottom line matches the literal index.
        try await assertPDFSearchCentersBottomLine(after: ["ener-", "gia"], selecting: 0,
                                                   wordMatches: [[0, 1], [2]])
    }

    @MainActor private func assertPDFSearchCentersBottomLine(after lines: [String], selecting index: Int,
                                                            wordMatches: [[Int]], file: StaticString = #filePath,
                                                            line: UInt = #line) async throws {
        try await fixture { model, host in
            let page = try XCTUnwrap(model.page)
            let path = "attachments/repeated-search.pdf"
            let url = try await model.workspace.url(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let sheet = CGRect(x: 0, y: 0, width: page.width, height: page.height)
            let bottom = CGPoint(x: 110, y: sheet.maxY - 112)
            try UIGraphicsPDFRenderer(bounds: sheet).writePDF(to: url) { context in
                context.beginPage()
                let font = UIFont.systemFont(ofSize: 24)
                for (row, value) in lines.enumerated() {
                    let origin = CGPoint(x: 110, y: 64 + CGFloat(row) * 40)
                    (value as NSString).draw(at: origin, withAttributes: [.font: font])
                }
                ("Energia finale" as NSString).draw(at: bottom, withAttributes: [.font: font])
            }
            let text = try await PDFTextReader.shared.text(url: url, index: 0)
            let request = try XCTUnwrap(LibrarySearchRequest(inDocument: "energia", kind: .pdf))
            let words = try await PDFTextReader.shared.words(url: url, index: 0, pageWidth: page.width, pageHeight: page.height)
            XCTAssertEqual(PageWords.matches(request.text, in: words), wordMatches,
                           "Unexpected PDF text layer: \(text.debugDescription)", file: file, line: line)
            model.mutatePage("PDF") { $0.pdfFile = path; $0.pdfIndex = 0; $0.recognizedText = text }
            let saved = await model.flush()
            XCTAssertTrue(saved)
            host.surface.package = model.workspace.package
            let stored = try XCTUnwrap(model.page)
            await PDFRasterCache.shared.preparePreview(page: stored, package: model.workspace.package)
            host.synchronizePage(); host.layoutIfNeeded()
            let hits = try await request.results(in: model.workspace, limit: 200)
            XCTAssertEqual(hits.count, index + 1, file: file, line: line)
            let hit = try XCTUnwrap(hits.dropFirst(index).first, file: file, line: line)
            XCTAssertTrue(hit.chunk.text.localizedStandardContains("Energia finale"), file: file, line: line)
            model.searchFocus = EditorSearchDestination(result: hit, query: request.text).focus
            host.alignSurface()
            let deadline = Date().addingTimeInterval(5)
            while host.searchHighlight.isResolving && Date() < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            let point = try firstVisibleSearchMatch(host, file: file, line: line)
            XCTAssertTrue(CGRect(origin: bottom, size: CGSize(width: 130, height: 40)).contains(point), file: file, line: line)
            await PDFRasterCache.shared.waitUntilIdle()
        }
    }

    @MainActor func testSwitchingSearchSourceOnSamePageCentersOnlyTheSelectedPDFOrTypedWord() async throws {
        try await fixture { model, host in
            var page = try XCTUnwrap(model.page)
            let file = "attachments/search-source.pdf"
            let url = try await model.workspace.url(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let sheet = CGRect(x: 0, y: 0, width: page.width, height: page.height)
            let pdfPoint = CGPoint(x: 420, y: sheet.maxY - 112)
            try UIGraphicsPDFRenderer(bounds: sheet).writePDF(to: url) { output in
                output.beginPage()
                ("Energia" as NSString).draw(at: pdfPoint, withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
            }
            let typed = TextElement(text: "Energia")
            page.texts = [typed]; page.pdfFile = file; page.pdfIndex = 0
            model.page = page
            host.surface.package = model.workspace.package
            await PDFRasterCache.shared.preparePreview(page: page, package: model.workspace.package)
            host.synchronizePage(); host.layoutIfNeeded()

            let overlay = host.searchHighlight
            let pdfArea = CGRect(origin: pdfPoint, size: CGSize(width: 130, height: 40))
            let typedArea = RichText.bounds(typed, pageHeight: page.height)
            @MainActor func assertFocus(in expected: CGRect, awayFrom other: CGRect) throws {
                XCTAssertFalse(overlay.isResolving)
                XCTAssertFalse(overlay.isHidden)
                XCTAssertEqual(overlay.highlightedRects.count, 1)
                let box = try XCTUnwrap(overlay.highlightedRects.first)
                XCTAssertTrue(expected.intersects(box))
                XCTAssertTrue(host.bounds.contains(host.surface.convert(CGPoint(x: box.midX, y: box.midY), to: host)))
                XCTAssertFalse(host.bounds.intersects(host.surface.convert(other, to: host)))
            }

            model.searchFocus = SearchFocusRequest(pageID: page.id, query: "energia", kind: .pdf)
            host.alignSurface()
            let deadline = Date().addingTimeInterval(5)
            while (overlay.isResolving || overlay.highlightedRects.isEmpty) && Date() < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try assertFocus(in: pdfArea, awayFrom: typedArea)

            // Same page, revision and query. The source alone changes, and
            // native text geometry must not start another asynchronous search.
            let textHit = IndexedChunk(text: "Energia", reference: SourceReference(
                documentID: model.workspace.documentID, pageID: page.id), kind: .text)
            model.enqueueGlobalSearch(EditorSearchDestination(hit: textHit, query: "energia"))
            await model.consumeGlobalSearch()
            XCTAssertEqual(model.searchFocus?.kind, .text)
            host.alignSurface()
            try assertFocus(in: typedArea, awayFrom: pdfArea)
            host.canvas.setContentOffset(CGPoint(x: 0, y: 520), animated: false)
            let manualOffset = host.canvas.contentOffset
            host.alignSurface()
            XCTAssertEqual(host.canvas.contentOffset, manualOffset)

            // Reopening the same hit deliberately recenters. A PDF task
            // superseded before it can finish must not change this focus.
            model.searchFocus = SearchFocusRequest(pageID: page.id, query: "energia", kind: .pdf)
            host.alignSurface()
            XCTAssertTrue(overlay.isResolving)
            model.searchFocus = EditorSearchDestination(hit: textHit, query: "energia").focus
            host.alignSurface()
            await Task.yield()
            try assertFocus(in: typedArea, awayFrom: pdfArea)
            model.searchFocus = nil; host.alignSurface()
            XCTAssertTrue(overlay.isHidden)
            XCTAssertTrue(overlay.highlightedRects.isEmpty)
            await PDFRasterCache.shared.waitUntilIdle()
        }
    }

    @MainActor func testSearchOnOpeningANotebookSurvivesFirstPageFit() async throws {
        try await fixture { model, host in
            var page = try XCTUnwrap(model.page)
            var word = TextElement(text: "Motore"); word.y = page.height - 90
            page.texts = [word]; model.page = page
            host.resetPage()
            model.searchFocus = SearchFocusRequest(pageID: page.id, query: "motore", kind: .text)
            host.synchronizePage(); host.layoutIfNeeded()
            let box = try XCTUnwrap(host.searchHighlight.highlightedRects.first)
            XCTAssertTrue(host.bounds.contains(host.surface.convert(CGPoint(x: box.midX, y: box.midY), to: host)))
            XCTAssertGreaterThan(host.canvas.zoomScale, host.canvas.minimumZoomScale)
            XCTAssertFalse(host.bounds.contains(host.surface.convert(CGPoint(x: 350, y: 80), to: host)))
        }
    }

    @MainActor func testTextSearchSkipsHiddenAndTransparentLayersButFindsLockedText() async throws {
        try await fixture { model, host in
            defer { host.layeredScene.reset() }
            var page = try XCTUnwrap(model.page)
            let hidden = PageLayer(name: "Nascosto", isVisible: false)
            var transparent = PageLayer(name: "Trasparente"); transparent.opacity = 0
            let locked = PageLayer(name: "Bloccato", isLocked: true)
            page.layers = [PageLayer(id: page.id, name: "Base"), hidden, transparent, locked]
            var a = TextElement(text: "Energia"); a.layerID = hidden.id
            var b = TextElement(text: "Energia"); b.layerID = transparent.id; b.y = 310
            var c = TextElement(text: "Energia"); c.layerID = locked.id; c.y = 850
            page.texts = [a, b, c]; model.page = page
            host.surface.package = model.workspace.package
            host.synchronizePage()
            model.searchFocus = SearchFocusRequest(pageID: page.id, query: "energia", kind: .text)
            host.alignSurface()
            XCTAssertFalse(host.searchHighlight.isResolving)
            XCTAssertEqual(host.searchHighlight.highlightedRects.count, 1)
            let box = try XCTUnwrap(host.searchHighlight.highlightedRects.first)
            XCTAssertTrue(RichText.bounds(c, pageHeight: page.height).intersects(box))
        }
    }

    @MainActor func testAppendingDistantPDFWordKeepsFreehandOverlayUntilIntersection() async throws {
        try await fixture { model, host in
            let package = model.workspace.package
            let path = "attachments/words.pdf"
            let url = try await model.workspace.url(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 600, height: 800)).writePDF(to: url) { output in
                output.beginPage()
                ("Energia" as NSString).draw(at: CGPoint(x: 100, y: 390), withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            }
            host.surface.package = package
            model.page?.pdfFile = path
            model.page?.pdfIndex = 0
            let page = try XCTUnwrap(model.page)
            await PDFRasterCache.shared.preparePreview(page: page, package: package)
            host.synchronizePage(); host.layoutIfNeeded()
            model.chooseTool(.marker)
            model.editWriting { $0.markerMode = .freehand; $0.markerSnapWords = false }
            let session = try XCTUnwrap(MarkerWordSession(host: host, model: model))
            session.move([CGPoint(x: 100, y: 165)])
            session.move([CGPoint(x: 320, y: 165)])
            session.finish(cancelled: false)
            host.synchronizePage()
            await PDFRasterCache.shared.waitUntilIdle()
            let overlay = host.markerReadability
            overlay.layer.displayIfNeeded()
            let paints = overlay.paintCount, builds = overlay.compositionBuilds
            XCTAssertGreaterThan(builds, 0)
            var word = PDFMarkup(kind: .highlight, x: 110, y: 390, width: 80, height: 20, text: "Energia")
            word.wordHighlight = true
            model.page?.pdfMarkups = [word]
            host.synchronizePage(); overlay.layer.displayIfNeeded()
            XCTAssertEqual(overlay.paintCount, paints)
            XCTAssertEqual(overlay.compositionBuilds, builds)
            var near = PDFMarkup(kind: .highlight, x: 110, y: 155, width: 80, height: 20, text: "Vicino")
            near.wordHighlight = true
            model.page?.pdfMarkups = [word, near]
            host.synchronizePage(); overlay.layer.displayIfNeeded()
            XCTAssertGreaterThan(overlay.paintCount, paints)
            XCTAssertGreaterThan(overlay.compositionBuilds, builds)
            let after = overlay.paintCount
            model.page?.pdfMarkups = [word]
            host.synchronizePage(); overlay.layer.displayIfNeeded()
            XCTAssertGreaterThan(overlay.paintCount, after)
            XCTAssertEqual(model.canvas.drawing.strokes.count, 1)
        }
    }

    @MainActor func testZoomedPhotoWordUpdatesOnlyIntersectingMarkerPixels() async throws {
        try await fixture { model, host in
            let photo = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 320)).image { output in
                UIColor(red: 0.8, green: 0.9, blue: 1, alpha: 1).setFill()
                output.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
                let style: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 16), .foregroundColor: UIColor.black]
                ("Sole" as NSString).draw(at: CGPoint(x: 30, y: 25), withAttributes: style)
                ("Luce" as NSString).draw(at: CGPoint(x: 30, y: 250), withAttributes: style)
            }
            let file = try await model.workspace.storeImage(try XCTUnwrap(photo.pngData()))
            var image = ImageElement(file: file, width: 320, height: 320)
            image.x = 100; image.y = 130
            host.surface.package = model.workspace.package
            model.editWriting { $0.markerMode = .freehand; $0.markerSnapWords = false; $0.markerWidth = 24; $0.markerOpacity = 0.6 }
            model.chooseTool(.marker); model.ink = InkColor(0, 1, 1).color
            model.page?.images = [image]
            host.synchronizePage(); host.layoutIfNeeded()
            host.canvas.zoomScale = 2; host.canvas.contentOffset = CGPoint(x: 180, y: 240); host.alignSurface()
            let stroke = try XCTUnwrap(MarkerWordSession(host: host, model: model))
            stroke.move([CGPoint(x: 120, y: 165), CGPoint(x: 350, y: 165)])
            stroke.finish(cancelled: false)
            let paper = host.paperDetail, overlay = host.markerReadability
            @MainActor func display() {
                host.synchronizePage(); paper.displayPaperIfNeeded(); overlay.layer.displayIfNeeded()
            }
            @MainActor func pixel(_ view: UIView, y: CGFloat) throws -> [Int] {
                // Sample the opaque background inside the word box, clear of the glyphs.
                let local = host.surface.convert(CGPoint(x: 200, y: y), to: view)
                XCTAssertTrue(view.bounds.contains(local))
                var bytes = [UInt8](repeating: 0, count: 4)
                try bytes.withUnsafeMutableBytes { buffer in
                    let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                        bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                    context.translateBy(x: -local.x, y: -local.y)
                    view.layer.render(in: context)
                }
                XCTAssertEqual(bytes[3], 255)
                return bytes.map(Int.init)
            }
            display()
            XCTAssertFalse(paper.isHidden); XCTAssertFalse(overlay.isHidden)
            let original = try pixel(paper, y: 390), cyan = try pixel(overlay, y: 165)
            XCTAssertGreaterThan(original[2], 230); XCTAssertLessThan(original[0], 230)
            XCTAssertLessThan(cyan[0], original[0] - 40); XCTAssertGreaterThan(cyan[2], 220)
            let redraws = paper.redrawRequests, paints = overlay.paintCount, builds = overlay.compositionBuilds
            let words = [PageWord(text: "Luce", rect: CGRect(x: 130, y: 380, width: 90, height: 20)),
                         PageWord(text: "Sole", rect: CGRect(x: 130, y: 155, width: 90, height: 20))]
            let before = try XCTUnwrap(model.page)
            model.ink = InkColor(1, 1, 0).color
            model.highlightWords((words, [0])); display()
            var moved = try XCTUnwrap(model.page)
            let damage = try XCTUnwrap(moved.addedWordDamage(since: before))
            XCTAssertTrue(damage.contains(words[0].rect)); XCTAssertFalse(damage.intersects(words[1].rect))
            moved.images[0].x += 10
            XCTAssertNil(moved.addedWordDamage(since: before))
            let yellow = try pixel(paper, y: 390)
            XCTAssertLessThan(yellow[2], original[2] - 40)
            XCTAssertEqual(try pixel(overlay, y: 165), cyan)
            XCTAssertEqual(paper.redrawRequests, redraws)
            XCTAssertEqual(overlay.paintCount, paints); XCTAssertEqual(overlay.compositionBuilds, builds)

            model.highlightWords((words, [0, 1])); display()
            XCTAssertEqual(model.page?.pdfMarkups?.count, 2)
            XCTAssertEqual(paper.redrawRequests, redraws)
            XCTAssertGreaterThan(overlay.paintCount, paints); XCTAssertGreaterThan(overlay.compositionBuilds, builds)
            let mixed = try pixel(overlay, y: 165)
            XCTAssertLessThan(mixed[2], cyan[2] - 40)
            XCTAssertLessThan(mixed[0], yellow[0] - 40)
            XCTAssertEqual(try pixel(paper, y: 390), yellow)
            await model.performUndo(); display()
            XCTAssertEqual(try pixel(overlay, y: 165), cyan)
            XCTAssertEqual(try pixel(paper, y: 390), yellow)
            XCTAssertEqual(model.canvas.drawing.strokes.count, 1)
        }
    }

    @MainActor func testMixedSelectionMotionLeavesTheOriginalInkAndObjectsUntouchedUntilCommit() async throws {
        try await fixture { model, host in
            let shape = ShapeElement(kind: .rectangle, x: 90, y: 70, width: 230, height: 100)
            model.page?.shapes = [shape]
            model.installNativeInk(PKDrawing(strokes: [ink(), ink()]))
            model.chooseTool(.lasso); model.selectedIDs = [shape.id]
            model.selectionIncludesInk = true; model.selectedStrokeIndices = [0]
            host.synchronizePage()
            let before = model.canvas.drawing, page = model.page
            let preview = try XCTUnwrap(InkMotionPreview(host: host, model: model, box: model.selectionBounds, ids: [shape.id]))
            for i in 0..<120 { preview.apply(CGAffineTransform(translationX: CGFloat(i), y: 90)) }
            preview.apply(.init(rotationAngle: .pi / 4))
            XCTAssertTrue(host.surface.interactionHiddenObjectIDs.contains(shape.id))
            XCTAssertTrue(NativeInkComparison.equal(before, model.canvas.drawing))
            XCTAssertEqual(model.page, page)
            preview.remove()
            XCTAssertFalse(host.surface.interactionHiddenObjectIDs.contains(shape.id))
            XCTAssertTrue(NativeInkComparison.equal(before, model.canvas.drawing))
        }
    }

    @MainActor func testScrubImagesAreBoundedAndNeverCrossAPageEditOrAnUnsavedStroke() {
        let cache = ScrubThumbnailCache()
        var page = PageSnapshot()
        let generation = UUID(), image = UIImage()
        cache.store(image, for: page, live: generation)
        XCTAssertTrue(cache.lookup(page, live: generation) === image)
        XCTAssertNil(cache.lookup(page, live: UUID()))
        XCTAssertNil(cache.lookup(page, live: nil))
        page.revision += 1
        XCTAssertNil(cache.lookup(page, live: generation))
        cache.store(image, for: page, live: nil)
        for _ in 0..<8 { cache.store(UIImage(), for: PageSnapshot(), live: nil) }
        XCTAssertNil(cache.lookup(page, live: nil))
    }

    @MainActor func testDefaultLassoSelectsAllShapeKindsAndInkAndUsesOneStyleEditor() async throws {
        try await fixture { model, host in
            let shapes = ShapeKind.allCases.map { ShapeElement(kind: $0, x: 100, y: 100, width: 200, height: 180) }
            let locked = ShapeElement(kind: .triangle, x: 120, y: 120, width: 130, height: 130)
            model.page?.shapes = shapes + [locked]; model.page?.lockedObjects = [locked.id]
            model.installNativeInk(PKDrawing(strokes: [ink()]))
            let signatures = EditorInkSignatures.make(model.canvas.drawing)
            model.chooseTool(.lasso)
            XCTAssertEqual(model.tool, .objects); XCTAssertTrue(model.selectFreehand)
            XCTAssertFalse(model.canvas.drawingGestureRecognizer.isEnabled)
            let points = [CGPoint(x: 80, y: 80), CGPoint(x: 330, y: 80), CGPoint(x: 330, y: 310), CGPoint(x: 80, y: 310)]
            let path = UIBezierPath(); path.move(to: points[0]); points.dropFirst().forEach { path.addLine(to: $0) }; path.close()
            host.interaction?.selectDocumentArea(path, polygonPoints: points)
            XCTAssertEqual(model.selectedIDs, Set(shapes.map(\.id)))
            XCTAssertTrue(model.selectionIncludesInk); XCTAssertEqual(model.selectedStrokeIndices, [0])
            model.editSelection(); XCTAssertEqual(model.shapeStyleRequest, 1); XCTAssertEqual(model.objectEditorRequest, 0)
            var style = NeuralNotesCore.ShapeStyle(); style.color = .red; style.width = 9
            style.fill = .green; style.fillOpacity = 0.6; style.dash = .dotted; style.strokeOpacity = 0.8
            model.applyShapeStyleAndParameters(style, template: nil)
            XCTAssertTrue(model.selectedShapes.allSatisfy { $0.red == InkColor.red.red && $0.lineWidth == 9 && $0.fill == .green && $0.dash == .dotted })
            XCTAssertEqual(model.page?.shapes?.first { $0.id == locked.id }, locked)
            await model.performUndo(); XCTAssertEqual(model.page?.shapes, shapes + [locked])
            await model.performRedo(); XCTAssertEqual(model.page?.shapes?.first?.lineWidth, 9)
            XCTAssertEqual(EditorInkSignatures.make(model.canvas.drawing), signatures)
        }
    }
    @MainActor func testProtectedBaseInkRejectsLassoRectangleAndStaleCommandsWithoutBlockingNavigation() async throws {
        try await fixture { model, host in
            let interaction = try XCTUnwrap(host.interaction)
            let pan = try XCTUnwrap(host.gestureRecognizers?.first { $0 is UIPanGestureRecognizer && $0.delegate === interaction })
            let fit = try XCTUnwrap(host.canvas.gestureRecognizers?.first { $0.name == "pageFitGesture" })
            var base = try XCTUnwrap(model.page)
            var text = TextElement(text: "Prova")
            text.x = 170; text.y = 160; text.width = 90
            base.texts = [text]
            let protected = try [
                PageLayerEditing.lock(base.id, locked: true, in: base),
                PageLayerEditing.visibility(base.id, visible: false, in: base),
                PageLayerEditing.opacity(base.id, value: 0, in: base)
            ]
            let drawing = PKDrawing(strokes: [ink()])
            model.installNativeInk(drawing)
            let path = UIBezierPath(rect: CGRect(x: 80, y: 80, width: 240, height: 200))
            let points = [CGPoint(x: 80, y: 80), CGPoint(x: 320, y: 80), CGPoint(x: 320, y: 280), CGPoint(x: 80, y: 280)]
            for page in protected {
                model.page = base; model.multiSelection = false; model.chooseTool(.lasso)
                XCTAssertTrue(interaction.gestureRecognizerShouldBegin(pan))
                interaction.selectDocumentArea(path, polygonPoints: points)
                XCTAssertEqual(model.selectedIDs, [text.id])
                XCTAssertEqual(model.selectedStrokeIndices, [0])
                XCTAssertEqual(model.arrangementCount, 2)

                // Simulate a command delivered after the selection lost its editable owner.
                model.page = page; model.configureTool()
                let generation = model.inkDisplayGeneration
                XCTAssertFalse(model.canEditActiveLayer)
                XCTAssertNil(interaction.hit(CGPoint(x: 180, y: 165)))
                XCTAssertTrue(model.selectionBounds.isNull)
                XCTAssertEqual(model.arrangementCount, 0)
                XCTAssertFalse(model.copySelection())
                model.recolorSelection(.red); model.changeSelectionWidth(10)
                model.transformSelection(scale: 1.5, degrees: 30); model.arrangeSelection(.left)
                XCTAssertEqual(model.page, page)
                XCTAssertTrue(NativeInkComparison.equal(model.canvas.drawing, drawing))
                XCTAssertEqual(model.inkDisplayGeneration, generation)
                XCTAssertFalse(model.dirty); XCTAssertNil(model.history.undo)

                model.multiSelection = true
                for freehand in [true, false] {
                    model.selectFreehand = freehand; model.selectRectangle = !freehand
                    XCTAssertFalse(interaction.gestureRecognizerShouldBegin(pan))
                    XCTAssertTrue(host.canvas.panGestureRecognizer.isEnabled)
                    XCTAssertTrue(interaction.gestureRecognizerShouldBegin(fit))
                    interaction.selectDocumentArea(path, polygonPoints: points)
                    XCTAssertTrue(model.selectedIDs.isEmpty)
                    XCTAssertFalse(model.selectionIncludesInk); XCTAssertNil(model.selectedStrokeIndices)
                }
            }
        }
    }

    @MainActor func testLassoTapSelectsTheInteriorOfUnfilledClosedShapesAndAnArcContour() async throws {
        try await fixture { model, host in
            model.chooseTool(.lasso)
            for kind in [ShapeKind.triangle, .rectangle, .ellipse, .polygon, .star, .freePolygon] {
                let shape = ShapeElement(kind: kind, x: 100, y: 100, width: 200, height: 200)
                model.page?.shapes = [shape]; model.selectedObjectID = nil
                XCTAssertEqual(host.interaction?.hit(CGPoint(x: 200, y: 200)), shape.id, "\(kind)")
            }
            var arc = ShapeElement(kind: .arc, x: 100, y: 100, width: 200, height: 200)
            arc.arcStart = 0; arc.arcSweep = .pi; model.page?.shapes = [arc]; model.selectedObjectID = nil
            let line = try XCTUnwrap(ShapeGeometry.polylines(ShapeGeometry.path(for: arc)).first)
            let at = line[line.count / 2]
            XCTAssertEqual(host.interaction?.hit(CGPoint(x: at.x, y: at.y)), arc.id)
        }
    }
    @MainActor func testRotatedImageAndTextPickOnlyTheVisibleRectangleAboveAnotherObject() async throws {
        try await fixture { model, host in
            model.chooseTool(.lasso)
            let interaction = try XCTUnwrap(host.interaction)
            let back = ShapeElement(kind: .rectangle, x: 50, y: 50, width: 400, height: 400)
            model.page?.shapes = [back]
            var photo = ImageElement(file: "attachments/photo.png", width: 200, height: 40)
            photo.x = 150; photo.y = 230
            model.page?.objectOrder = [back.id, photo.id]
            for angle in [0.0, 90, 180, 270, -90] {
                // Image dimensions are already swapped in storage for quarter turns.
                photo.rotation = angle
                model.page?.images = [photo]
                XCTAssertEqual(interaction.hit(CGPoint(x: 330, y: 250)), photo.id, "Image at \(angle)°")
                XCTAssertEqual(interaction.hit(CGPoint(x: 250, y: 330)), back.id, "Image at \(angle)°")
            }
            photo.rotation = 45
            model.page?.images = [photo]
            XCTAssertEqual(interaction.hit(CGPoint(x: 300, y: 300)), photo.id)
            XCTAssertEqual(interaction.hit(CGPoint(x: 300, y: 200)), back.id)

            model.page?.images = []
            var text = TextElement(text: "Prova")
            text.x = 150; text.y = 235; text.width = 200; text.fontSize = 20
            model.page?.objectOrder = [back.id, text.id]
            let page = try XCTUnwrap(model.page)
            let box = RichText.bounds(text, pageHeight: page.height)
            for angle in [0.0, 90, 270, -45] {
                text.rotation = angle
                model.page?.texts = [text]
                let inside: CGPoint
                switch angle {
                case 0: inside = CGPoint(x: box.midX + 60, y: box.midY)
                case -45: inside = CGPoint(x: box.midX + 60, y: box.midY - 60)
                default: inside = CGPoint(x: box.midX, y: box.midY + 60)
                }
                XCTAssertEqual(interaction.hit(inside), text.id, "Text at \(angle)°")
                let outside = CGPoint(x: box.midX + 60, y: box.midY + 60)
                XCTAssertEqual(interaction.hit(outside), back.id, "Text at \(angle)°")
            }
        }
    }

    @MainActor func testRectangleSelectionRejectsEmptyRotatedCornersButKeepsEdgeCrossingsAndFreehandRules() async throws {
        try await fixture { model, host in
            let interaction = try XCTUnwrap(host.interaction)
            @MainActor func select(_ rect: CGRect) -> Set<UUID> {
                let points = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                              CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
                interaction.selectDocumentArea(UIBezierPath(rect: rect), polygonPoints: points)
                return model.selectedIDs
            }
            model.chooseTool(.objects); model.selectRectangle = true
            var back = ImageElement(file: "attachments/back.png", width: 40, height: 40)
            back.x = 280; back.y = 180
            var photo = ImageElement(file: "attachments/photo.png", width: 200, height: 40)
            photo.x = 150; photo.y = 230; photo.rotation = 45
            model.page?.images = [back, photo]
            XCTAssertEqual(select(CGRect(x: 295, y: 195, width: 10, height: 10)), [back.id])
            let inside = CGRect(x: 295, y: 295, width: 10, height: 10)
            XCTAssertEqual(select(inside), [photo.id])
            // Both rectangles cross even though neither contains a corner of the other.
            XCTAssertEqual(select(CGRect(x: 290, y: 160, width: 20, height: 180)), [back.id, photo.id])
            XCTAssertEqual(select(CGRect(x: 295, y: 258, width: 10, height: 10)), [photo.id])

            model.chooseTool(.lasso)
            XCTAssertTrue(select(inside).isEmpty)
            XCTAssertEqual(select(CGRect(x: 245, y: 245, width: 10, height: 10)), [photo.id])

            model.chooseTool(.objects); model.selectRectangle = true
            var text = TextElement(text: "Prova")
            text.x = 150; text.y = 235; text.width = 200; text.fontSize = 20; text.rotation = -45
            model.page?.images = []; model.page?.texts = [text]
            let page = try XCTUnwrap(model.page)
            let box = RichText.bounds(text, pageHeight: page.height)
            let corner = CGRect(x: box.midX + 55, y: box.midY + 55, width: 10, height: 10)
            XCTAssertTrue(select(corner).isEmpty)
            XCTAssertEqual(select(corner.offsetBy(dx: 0, dy: -120)), [text.id])
        }
    }

    @MainActor func testPhotoContextMenuKeepsSelectedObjectsAndInkUntilPressingAnUnselectedPhoto() async throws {
        try await fixture { model, host in
            let interaction = try XCTUnwrap(host.interaction)
            let menu = UIContextMenuInteraction(delegate: interaction)
            let photo = ImageElement(file: "attachments/photo.png", width: 120, height: 80)
            var other = ImageElement(file: photo.file, width: 120, height: 80)
            other.x = 400
            var text = TextElement(text: "Gruppo")
            text.y = 300
            model.page?.images = [photo, other]; model.page?.texts = [text]
            model.installNativeInk(PKDrawing(strokes: [ink(), ink()]))
            model.chooseTool(.lasso)
            host.synchronizePage()
            let first = host.surface.convert(CGPoint(x: photo.x + 30, y: photo.y + 30), to: host)
            let second = host.surface.convert(CGPoint(x: other.x + 30, y: other.y + 30), to: host)
            model.selectedIDs = [photo.id, text.id]
            XCTAssertNotNil(interaction.contextMenuInteraction(menu, configurationForMenuAtLocation: first))
            XCTAssertEqual(model.selectedIDs, [photo.id, text.id])
            model.selectionIncludesInk = true; model.selectedStrokeIndices = [1]
            XCTAssertNotNil(interaction.contextMenuInteraction(menu, configurationForMenuAtLocation: first))
            XCTAssertEqual(model.selectedIDs, [photo.id, text.id])
            XCTAssertTrue(model.selectionIncludesInk); XCTAssertEqual(model.selectedStrokeIndices, [1])
            model.selectedIDs = [photo.id]
            XCTAssertNotNil(interaction.contextMenuInteraction(menu, configurationForMenuAtLocation: first))
            XCTAssertTrue(model.selectionIncludesInk); XCTAssertEqual(model.selectedStrokeIndices, [1])
            XCTAssertNotNil(interaction.contextMenuInteraction(menu, configurationForMenuAtLocation: second))
            XCTAssertEqual(model.selectedIDs, [other.id])
            XCTAssertFalse(model.selectionIncludesInk); XCTAssertNil(model.selectedStrokeIndices)
        }
    }

    @MainActor func testOpeningGuideOptionsNeverTogglesItOffAndKeepsBothSquaresIndependent() async throws {
        try await fixture { model, host in
            let guide = RulerGuideView(host: host, model: model); host.rulerGuide = guide
            for tool in [WorkspaceTool.ruler, .square45, .square60] {
                model.openToolOptions(tool); guide.update()
                XCTAssertTrue(model.rulerActive); XCTAssertEqual(model.rulerGuide.kind, tool.draftingKind)
                let length = model.rulerGuide.length
                model.openToolOptions(tool); XCTAssertTrue(model.rulerActive)
                XCTAssertEqual(model.rulerGuide.length, length)
                guide.accessibilityIncrement(); XCTAssertGreaterThan(model.rulerGuide.length, length)
                guide.accessibilityDecrement(); XCTAssertEqual(model.rulerGuide.length, length, accuracy: 0.001)
                model.chooseTool(.objects); model.openToolOptions(tool)
                XCTAssertEqual(model.tool, .pen); XCTAssertTrue(model.rulerActive)
                XCTAssertFalse(guide.isUserInteractionEnabled)
                XCTAssertTrue(host.gestureRecognizers?.contains { ($0 as? UIPanGestureRecognizer)?.minimumNumberOfTouches == 1 && $0.isEnabled } == true)
            }
            model.openToolOptions(.protractor); model.openToolOptions(.protractor)
            XCTAssertTrue(model.protractorActive); XCTAssertFalse(model.rulerActive)
            model.chooseTool(.objects); model.openToolOptions(.protractor)
            XCTAssertEqual(model.tool, .pen); XCTAssertTrue(model.protractorActive)
        }
    }
    @MainActor func testSquareStrokeKeepsChosenEdgeWhenPencilMovesAwayAndUndoesOnce() async throws {
        try await fixture { model, host in
            model.chooseTool(.square60)
            model.rulerGuide.x = 380; model.rulerGuide.y = 500; model.rulerGuide.length = 250
            let corners = model.rulerGuide.vertices, a = corners[1], b = corners[2]
            let start = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let assistant = try XCTUnwrap(host.drawingAssistant)
            assistant.begin(at: start); assistant.move(samples: [.init(x: 100, y: 100), .init(x: 650, y: 900)])
            assistant.end(cancelled: false)
            let stroke = try XCTUnwrap(model.canvas.drawing.strokes.first)
            XCTAssertEqual(model.canvas.drawing.strokes.count, 1)
            for point in stroke.path {
                let cross = (Double(point.location.x) - a.x) * (b.y - a.y) - (Double(point.location.y) - a.y) * (b.x - a.x)
                // Cross products have square-point units. Assert the actual
                // perpendicular distance in page points after PK's Float storage.
                XCTAssertEqual(cross / hypot(b.x - a.x, b.y - a.y), 0, accuracy: 0.001)
            }
            await model.performUndo(); XCTAssertTrue(model.canvas.drawing.strokes.isEmpty)
            await model.performRedo(); XCTAssertEqual(model.canvas.drawing.strokes.count, 1)
        }
    }
    @MainActor func testBlankPageImmediatelyHidesOldNativeInkAndNewWritingMakesItVisible() async throws {
        try await fixture { model, host in
            model.page?.paper = .plain
            model.strokeBegan(); model.canvas.drawing = PKDrawing(strokes: [ink()]); model.strokeEnded(); model.finishInkGesture()
            host.synchronizePage(); XCTAssertEqual(model.canvas.layer.opacity, 1)
            let old = try XCTUnwrap(model.page)
            let oldCanvas = model.canvas
            let fitGesture = try XCTUnwrap(oldCanvas.gestureRecognizers?.first(where: { $0.name == "pageFitGesture" }))
            await model.addPage()
            XCTAssertNotEqual(model.page?.id, old.id); XCTAssertTrue(model.canvas.drawing.strokes.isEmpty)
            XCTAssertFalse(model.canvas === oldCanvas)
            XCTAssertNil(oldCanvas.superview)
            XCTAssertTrue(host.canvas === model.canvas)
            XCTAssertTrue(fitGesture.view === model.canvas)
            XCTAssertEqual(model.canvas.layer.opacity, 1)
            XCTAssertFalse(host.emptyInkCover.isHidden, "The current paper covers old tiles without hiding the touch responder")
            XCTAssertTrue(host.hitTest(CGPoint(x: 500, y: 400), with: nil)?.isDescendant(of: model.canvas) == true)
            XCTAssertEqual(host.surface.page.id, model.page?.id)
            model.strokeBegan(); model.canvas.drawing = PKDrawing(strokes: [ink()]); model.drawingChanged(); model.strokeEnded(); model.finishInkGesture()
            XCTAssertEqual(model.canvas.layer.opacity, 1); XCTAssertEqual(model.canvas.drawing.strokes.count, 1)
            XCTAssertTrue(host.emptyInkCover.isHidden)
            let savedOld = try await model.workspace.pageSnapshot(old.id)
            let original = try await model.workspace.drawing(savedOld)
            XCTAssertEqual(try PKDrawing(data: XCTUnwrap(original)).strokes.count, 1)
        }
    }
    @MainActor func testFirstPencilContactUncoversLiveInkBeforePencilKitPublishesAStroke() async throws {
        try await fixture { model, host in
            model.page?.paper = .plain; host.synchronizePage(); host.layoutIfNeeded()
            XCTAssertTrue(model.canvas.drawing.strokes.isEmpty)
            XCTAssertFalse(host.emptyInkCover.isHidden)
            model.strokeBegan()
            XCTAssertTrue(model.canvas.drawing.strokes.isEmpty, "A live Pencil contact has not yet published its stroke")
            XCTAssertTrue(host.emptyInkCover.isHidden, "The anti-residue cover must not hide the first live stroke until lift-off")
            host.alignSurface(); XCTAssertTrue(host.emptyInkCover.isHidden)
            model.canvas.drawing = PKDrawing(strokes: [ink()]); model.drawingChanged(); model.strokeEnded(); model.finishInkGesture()
            await model.performUndo()
            host.synchronizePage(); XCTAssertFalse(host.emptyInkCover.isHidden)
            model.strokeBegan(); XCTAssertTrue(host.emptyInkCover.isHidden)
            model.canvas.drawing = PKDrawing(strokes: [ink()]); model.drawingChanged(); model.strokeEnded(); model.finishInkGesture()
            XCTAssertEqual(model.canvas.drawing.strokes.count, 1)
        }
    }

    @MainActor func testEmptyInkCoverHidesTheOriginalObjectDuringDragWithoutChangingStoredObjects() async throws {
        try await fixture { model, host in
            var shape = ShapeElement(kind: .rectangle, x: 100, y: 100, width: 200, height: 150)
            shape.fill = .red; shape.fillOpacity = 1; model.page?.paper = .plain; model.page?.shapes = [shape]
            host.synchronizePage(); host.layoutIfNeeded()
            @MainActor func redPixels() throws -> Int {
                host.emptyInkCover.displayPaperIfNeeded()
                let format = UIGraphicsImageRendererFormat(); format.scale = 1
                let image = UIGraphicsImageRenderer(size: host.emptyInkCover.bounds.size, format: format).image { host.emptyInkCover.layer.render(in: $0.cgContext) }
                let source = try XCTUnwrap(image.cgImage)
                var bytes = [UInt8](repeating: 0, count: source.width * source.height * 4)
                return try bytes.withUnsafeMutableBytes { buffer in
                    let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: source.width, height: source.height, bitsPerComponent: 8,
                        bytesPerRow: source.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                    context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
                    let pixels = buffer.bindMemory(to: UInt8.self)
                    var count = 0
                    for i in stride(from: 0, to: pixels.count, by: 4) { if pixels[i] > 200 && pixels[i + 1] < 80 && pixels[i + 2] < 80 { count += 1 } }
                    return count
                }
            }
            XCTAssertGreaterThan(try redPixels(), 100)
            host.surface.hiddenObjectID = shape.id
            XCTAssertEqual(try redPixels(), 0, "A drag must not leave the source image/shape underneath its moving preview")
            XCTAssertEqual(model.page?.shapes, [shape])
            host.surface.hiddenObjectID = nil; XCTAssertGreaterThan(try redPixels(), 100)
        }
    }
    // Sample the complete on-screen stack. Inspecting LiveMarkerPreview alone
    // cannot catch an extra opaque shape drawn in front of it by the assistant.
    @MainActor private func markerPixels(_ host: CanvasHost, in area: CGRect) throws -> (dark: Int, yellow: Double) {
        let rect = host.surface.convert(area, to: host).integral
        XCTAssertTrue(host.bounds.contains(rect))
        let width = Int(rect.width), height = Int(rect.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        return try bytes.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.translateBy(x: -rect.minX, y: -rect.minY)
            host.layer.render(in: context)
            let pixels = raw.bindMemory(to: UInt8.self)
            var dark = 0, yellow = 0
            for i in stride(from: 0, to: pixels.count, by: 4) {
                if pixels[i + 3] > 240 && pixels[i] < 55 && pixels[i + 1] < 55 && pixels[i + 2] < 55 { dark += 1 }
                yellow += Int(min(pixels[i], pixels[i + 1])) - Int(pixels[i + 2])
            }
            return (dark, Double(yellow) / Double(width * height))
        }
    }

    @MainActor func testHeldMarkerStaysBehindPDFTextAndInkWhileResizingAndClearsOnCancelAndLift() async throws {
        try await fixture { model, host in
            let assistant = try XCTUnwrap(host.drawingAssistant)
            var page = try XCTUnwrap(model.page)
            let path = "attachments/marker-hold.pdf", url = try await model.workspace.url(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let sheet = CGRect(x: 0, y: 0, width: page.width, height: page.height)
            try UIGraphicsPDFRenderer(bounds: sheet).writePDF(to: url) { output in
                output.beginPage()
                ("Energia" as NSString).draw(at: CGPoint(x: 120, y: 184),
                    withAttributes: [.font: UIFont.boldSystemFont(ofSize: 26), .foregroundColor: UIColor.black])
            }
            page.pdfFile = path; page.pdfIndex = 0; model.page = page
            host.surface.package = model.workspace.package
            await PDFRasterCache.shared.preparePreview(page: page, package: model.workspace.package)
            let controls = [240, 260, 280].enumerated().map { index, x in
                PKStrokePoint(location: CGPoint(x: CGFloat(x), y: 200), timeOffset: Double(index) * 0.1,
                    size: CGSize(width: 8, height: 8), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            let pen = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: controls, creationDate: Date()))
            let original = PKDrawing(strokes: [pen])
            model.installNativeInk(original)
            model.chooseTool(.marker)
            model.editWriting { $0.markerMode = .freehand; $0.markerSnapWords = false; $0.markerWidth = 48; $0.markerOpacity = 0.85 }
            model.editShapePreferences { $0.mode = .hold }
            model.ink = InkColor(1, 1, 0).color
            host.synchronizePage(); host.layoutIfNeeded()
            host.canvas.zoomScale = 1.5; host.canvas.contentOffset = CGPoint(x: 30, y: 55); host.alignSurface()
            await PDFRasterCache.shared.waitUntilIdle()
            host.paperDetail.displayPaperIfNeeded()
            model.history.clear()
            let text = CGRect(x: 116, y: 182, width: 110, height: 36)
            let handwriting = CGRect(x: 244, y: 192, width: 32, height: 16)
            let paper = CGRect(x: 297, y: 194, width: 10, height: 12)
            let tail = CGRect(x: 398, y: 194, width: 16, height: 12)
            let samples = (0...50).map { CGPoint(x: 100 + CGFloat($0) * 5, y: 200 + sin(CGFloat($0))) }
            for cancel in [true, false] {
                assistant.begin(at: samples[0]); assistant.move(samples: Array(samples.dropFirst()))
                let preview = try XCTUnwrap(host.subviews.compactMap { $0 as? LiveMarkerPreview }.first)
                preview.layer.displayIfNeeded()
                let glyphs = try markerPixels(host, in: text).dark
                let written = try markerPixels(host, in: handwriting).dark
                let tint = try markerPixels(host, in: paper).yellow
                XCTAssertGreaterThan(glyphs, 100)
                XCTAssertGreaterThan(written, 30)
                XCTAssertGreaterThan(tint, 100)
                assistant.recognizeHold()
                XCTAssertEqual(model.pendingHeldShape?.kind, .line)
                for x in [350, 440, 315, 440] {
                    // Vertical movement must not tilt the line away from the words.
                    assistant.move(samples: [CGPoint(x: CGFloat(x), y: 250)])
                    preview.layer.displayIfNeeded()
                    XCTAssertEqual(host.subviews.filter { $0 is LiveMarkerPreview }.count, 1)
                    XCTAssertTrue(preview.superview === host)
                    XCTAssertEqual(model.canvas.layer.opacity, 1)
                    XCTAssertGreaterThanOrEqual(try markerPixels(host, in: text).dark, glyphs * 9 / 10)
                    XCTAssertGreaterThanOrEqual(try markerPixels(host, in: handwriting).dark, written * 9 / 10)
                    XCTAssertEqual(try markerPixels(host, in: paper).yellow, tint, accuracy: 3)
                    let endTint = try markerPixels(host, in: tail).yellow
                    if x == 440 { XCTAssertEqual(endTint, tint, accuracy: 3) }
                    else { XCTAssertEqual(endTint, 0, accuracy: 3) }
                }
                assistant.end(cancelled: cancel)
                XCTAssertNil(model.pendingHeldShape)
                XCTAssertFalse(model.hasActiveStroke)
                XCTAssertFalse(host.subviews.contains { $0 is LiveMarkerPreview })
                XCTAssertEqual(model.canvas.layer.opacity, 1)
                if cancel {
                    XCTAssertTrue(NativeInkComparison.equal(original, model.canvas.drawing))
                    XCTAssertFalse(model.canUndo)
                    XCTAssertEqual(try markerPixels(host, in: paper).yellow, 0, accuracy: 3)
                    XCTAssertEqual(try markerPixels(host, in: tail).yellow, 0, accuracy: 3)
                } else {
                    XCTAssertEqual(model.canvas.drawing.strokes.count, 2)
                    let marker = try XCTUnwrap(model.canvas.drawing.strokes.last)
                    XCTAssertEqual(marker.ink.inkType, .marker)
                    XCTAssertEqual(try XCTUnwrap(marker.path.last).location.x, 440, accuracy: 3)
                    host.markerReadability.layer.displayIfNeeded()
                    XCTAssertGreaterThan(try markerPixels(host, in: text).dark, 100)
                    XCTAssertGreaterThan(try markerPixels(host, in: handwriting).dark, 30)
                    XCTAssertGreaterThan(try markerPixels(host, in: tail).yellow, 100)
                }
            }
            // First undo restores the raw gesture. The second removes only the marker.
            await model.performUndo()
            XCTAssertEqual(model.canvas.drawing.strokes.count, 2)
            let raw = try XCTUnwrap(model.canvas.drawing.strokes.last)
            XCTAssertEqual(try XCTUnwrap(raw.path.last).location.x, 350, accuracy: 1)
            await model.performUndo()
            XCTAssertEqual(model.canvas.drawing.strokes.map(\.ink.inkType), [.pen])
            XCTAssertFalse(model.canUndo)
            XCTAssertFalse(host.subviews.contains { $0 is LiveMarkerPreview })
        }
    }
    @MainActor func testRulerMarkerKeepsTypedTextReadableUntilCancelledOrReleased() async throws {
        try await fixture { model, host in
            var word = TextElement(text: "Energia")
            word.x = 130; word.y = 184
            model.page?.paper = .plain; model.page?.texts = [word]
            model.chooseTool(.marker); model.chooseTool(.ruler)
            model.rulerGuide = RulerGuide(x: 300, y: 222)
            model.editWriting { $0.markerWidth = 56; $0.markerOpacity = 0.9 }
            model.ink = InkColor(1, 1, 0).color
            host.synchronizePage(); host.layoutIfNeeded()
            let assistant = try XCTUnwrap(host.drawingAssistant)
            for cancel in [true, false] {
                assistant.begin(at: CGPoint(x: 100, y: 200))
                assistant.move(samples: [CGPoint(x: 230, y: 240), CGPoint(x: 350, y: 190)])
                let preview = try XCTUnwrap(host.subviews.compactMap { $0 as? LiveMarkerPreview }.first)
                preview.layer.displayIfNeeded()
                XCTAssertGreaterThan(try markerPixels(host, in: CGRect(x: 120, y: 180, width: 120, height: 45)).dark, 50)
                XCTAssertGreaterThan(try markerPixels(host, in: CGRect(x: 280, y: 195, width: 18, height: 10)).yellow, 100)
                assistant.end(cancelled: cancel)
                XCTAssertNil(preview.superview)
                XCTAssertEqual(model.canvas.drawing.strokes.count, cancel ? 0 : 1)
            }
            await model.performUndo()
            XCTAssertTrue(model.canvas.drawing.strokes.isEmpty)
        }
    }

    @MainActor func testLiveMarkerKeepsAnObjectBroughtInFrontVisibleBeforeLift() async throws {
        try await fixture { model, host in
            model.chooseTool(.marker); model.editWriting { $0.markerSnapWords = false }; model.editShapePreferences { $0.mode = .off }
            var shape = ShapeElement(kind: .rectangle, x: 100, y: 150, width: 200, height: 100)
            shape.fill = .blue; shape.fillOpacity = 1
            model.page?.paper = .plain; model.page?.shapes = [shape]; model.page?.aboveInkObjects = [shape.id]
            host.synchronizePage(); host.layoutIfNeeded(); host.emptyInkCover.displayPaperIfNeeded(); host.foregroundObjects.layer.displayIfNeeded()
            @MainActor func bluePixels() throws -> Int {
                let format = UIGraphicsImageRendererFormat(); format.scale = 1
                let image = UIGraphicsImageRenderer(size: host.bounds.size, format: format).image { host.layer.render(in: $0.cgContext) }
                let source = try XCTUnwrap(image.cgImage)
                var bytes = [UInt8](repeating: 0, count: source.width * source.height * 4)
                return try bytes.withUnsafeMutableBytes { buffer in
                    let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: source.width, height: source.height, bitsPerComponent: 8,
                        bytesPerRow: source.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                    context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
                    let pixels = buffer.bindMemory(to: UInt8.self)
                    var count = 0
                    for i in stride(from: 0, to: pixels.count, by: 4) { if pixels[i] < 80 && pixels[i + 1] < 180 && pixels[i + 2] > 180 { count += 1 } }
                    return count
                }
            }
            let baseline = try bluePixels(); XCTAssertGreaterThan(baseline, 100)
            model.chooseMarkerWidth(60)
            let session = try XCTUnwrap(MarkerWordSession(host: host, model: model))
            session.move([CGPoint(x: 80, y: 200), CGPoint(x: 330, y: 200)])
            let preview = try XCTUnwrap(host.subviews.compactMap { $0 as? LiveMarkerPreview }.first)
            preview.layer.displayIfNeeded(); XCTAssertFalse(preview.isHidden)
            XCTAssertEqual(try bluePixels(), baseline, "Live marker must respect the same front-object order as saved ink")
            session.finish(cancelled: true)
            XCTAssertEqual(model.page?.aboveInkObjects, [shape.id]); XCTAssertTrue(model.canvas.drawing.strokes.isEmpty)
        }
    }
    @MainActor func testFreehandMarkerShowsItsFootprintBeforeLiftAndUsesWordOpacityAtEveryWidth() async throws {
        try await fixture { model, host in
            model.chooseTool(.marker); model.editWriting { $0.markerSnapWords = false }; model.editShapePreferences { $0.mode = .off }
            for width in [1.0, 12, 60] {
                model.chooseMarkerWidth(width)
                XCTAssertTrue(model.markerCustomInput); XCTAssertFalse(model.canvas.drawingGestureRecognizer.isEnabled)
                let session = try XCTUnwrap(MarkerWordSession(host: host, model: model))
                session.move([CGPoint(x: 100, y: 200), CGPoint(x: 260, y: 200)])
                let preview = try XCTUnwrap(host.subviews.compactMap { $0 as? LiveMarkerPreview }.first)
                XCTAssertFalse(preview.isHidden)
                preview.layer.displayIfNeeded()
                XCTAssertNotNil(preview.layer.contents, "The marker must be drawn while the Pencil is still down")
                session.finish(cancelled: false)
                let stroke = try XCTUnwrap(model.canvas.drawing.strokes.last)
                XCTAssertTrue(stroke.path.allSatisfy { abs($0.opacity - 0.60) < 0.0001 && abs($0.size.width - width) < 0.001 })
                XCTAssertFalse(host.subviews.contains { $0 is LiveMarkerPreview })
                await model.performUndo(); XCTAssertTrue(model.canvas.drawing.strokes.isEmpty)
            }
        }
    }
}
