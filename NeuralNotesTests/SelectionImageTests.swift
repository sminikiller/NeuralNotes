import XCTest
import UIKit
import PencilKit
import NeuralNotesCore
@testable import NeuralNotes

final class SelectionImageTests: XCTestCase {
    @MainActor private func fixture(_ body: (EditorViewModel) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try NativeDocumentStore(root: root), manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        let model = EditorViewModel(workspace: DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID))
        await model.open()
        do { try await body(model); _ = await model.close() } catch { _ = await model.close(); throw error }
    }
    @MainActor func testTransparentTwoTimesPNGExcludesPDFAndUnselectedObjects() async throws {
        try await fixture { model in
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("selection-\(UUID()).pdf")
            defer { try? FileManager.default.removeItem(at: file) }
            try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 600, height: 800)).writePDF(to: file) { item in
                item.beginPage(); ("PDF DA ESCLUDERE" as NSString).draw(at: CGPoint(x: 110, y: 140), withAttributes: [.font: UIFont.systemFont(ofSize: 20), .foregroundColor: UIColor.black])
            }
            await model.importPages(from: file); XCTAssertNil(model.error)
            let selected = ShapeElement(kind: .ellipse, x: 80, y: 100, width: 280, height: 200, red: 1, lineWidth: 4)
            var other = ShapeElement(kind: .rectangle, x: 150, y: 180, width: 60, height: 40, blue: 1)
            other.fill = InkColor(0, 0, 1)
            model.page?.shapes = [selected, other]; model.selectedIDs = [selected.id]
            let bounds = model.selectionBounds.insetBy(dx: -2, dy: -2)
            let image = try model.selectionImage(), cg = try XCTUnwrap(image.cgImage)
            XCTAssertEqual(image.scale, 2); XCTAssertEqual(cg.width, Int(ceil(bounds.width * 2)))
            XCTAssertEqual(cg.height, Int(ceil(bounds.height * 2)))
            let data = pixels(cg)
            var transparent = 0, red = 0, black = 0, blue = 0
            for i in stride(from: 0, to: data.count, by: 4) {
                if data[i + 3] == 0 { transparent += 1 }
                if data[i + 3] > 100 {
                    if data[i] > 150 && data[i + 1] < 50 && data[i + 2] < 50 { red += 1 }
                    if data[i] < 30 && data[i + 1] < 30 && data[i + 2] < 30 { black += 1 }
                    if data[i + 2] > 150 && data[i] < 50 { blue += 1 }
                }
            }
            XCTAssertGreaterThan(transparent, cg.width * cg.height / 2); XCTAssertGreaterThan(red, 100)
            XCTAssertEqual(black, 0); XCTAssertEqual(blue, 0)
            let decoded = try XCTUnwrap(UIImage(data: try XCTUnwrap(image.pngData()))?.cgImage)
            let decodedPixels = pixels(decoded)
            XCTAssertTrue(stride(from: 3, to: decodedPixels.count, by: 4).contains { decodedPixels[$0] == 0 })
        }
    }
    @MainActor func testSelectionExportsOnlyChosenInkAndIncludesSelectedTape() async throws {
        try await fixture { model in
            func stroke(_ color: UIColor, y: CGFloat) -> PKStroke {
                let controls = [CGPoint(x: 100, y: y), CGPoint(x: 300, y: y)].enumerated().map { index, point in
                    PKStrokePoint(location: point, timeOffset: Double(index) * 0.1, size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
                }
                return PKStroke(ink: PKInk(.pen, color: color), path: PKStrokePath(controlPoints: controls, creationDate: Date()))
            }
            model.canvas.drawing = PKDrawing(strokes: [stroke(.red, y: 140), stroke(.blue, y: 170)])
            let tape = StudyTape(x: 100, y: 200, width: 80, height: 40)
            model.page?.tapes = [tape]; model.selectedIDs = [tape.id]; model.selectionIncludesInk = true; model.selectedStrokeIndices = [0]
            let image = try XCTUnwrap(model.selectionImage().cgImage), data = pixels(image)
            var red = 0, blue = 0, yellow = 0
            for i in stride(from: 0, to: data.count, by: 4) where data[i + 3] > 100 {
                if data[i] > 150 && data[i + 1] < 50 && data[i + 2] < 50 { red += 1 }
                if data[i + 2] > 150 && data[i] < 50 { blue += 1 }
                if data[i] > 180 && data[i + 1] > 130 && data[i + 2] < 100 { yellow += 1 }
            }
            XCTAssertGreaterThan(red, 100); XCTAssertGreaterThan(yellow, 100); XCTAssertEqual(blue, 0)
        }
    }
    @MainActor private func insertCornerPhoto(in model: EditorViewModel) async throws -> ImageElement {
        let page = try XCTUnwrap(model.page)
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 16)).pngData { output in
            UIColor.blue.setFill(); output.fill(CGRect(x: 0, y: 0, width: 24, height: 16))
        }
        let file = try await model.workspace.storeImage(bytes)
        var photo = ImageElement(file: file, width: 120, height: 80)
        photo.x = page.width - photo.width - 4; photo.y = page.height - photo.height - 4
        model.addImage(photo)
        XCTAssertEqual(model.selectedIDs, [photo.id])
        return photo
    }

    @MainActor func testPastingCornerPhotoTwiceOnSmallerPageKeepsBothVisibleAndSeparatelyUndoable() async throws {
        try await fixture { model in
            let source = try await self.insertCornerPhoto(in: model)
            XCTAssertTrue(model.copySelection())
            let saved = await model.flush(); XCTAssertTrue(saved)
            var blank = PageSnapshot(); blank.width = 360; blank.height = 480
            let paper = CGRect(x: 0, y: 0, width: blank.width, height: blank.height)
            XCTAssertGreaterThan(CGFloat(source.x), paper.maxX)
            XCTAssertGreaterThan(CGFloat(source.y), paper.maxY)
            let destination = try await model.workspace.addPage(blank)
            model.pages = try await model.workspace.pages()
            await model.select(destination)
            XCTAssertEqual(model.page?.id, destination.id)
            model.history.clear()

            await model.pasteSelection()
            let first = try XCTUnwrap(model.page?.images.first)
            XCTAssertNotEqual(first.id, source.id)
            XCTAssertEqual(model.selectedIDs, [first.id])
            let firstBox = model.selectionBounds
            XCTAssertEqual(firstBox.size, CGSize(width: source.width, height: source.height))
            XCTAssertTrue(paper.contains(firstBox))

            await model.pasteSelection()
            let second = try XCTUnwrap(model.page?.images.last)
            XCTAssertEqual(model.page?.images, [first, second])
            XCTAssertNotEqual(second.id, first.id)
            XCTAssertEqual(model.selectedIDs, [second.id])
            XCTAssertTrue(paper.contains(model.selectionBounds))
            XCTAssertFalse(firstBox.intersects(model.selectionBounds))

            await model.performUndo()
            XCTAssertEqual(model.page?.images, [first])
            await model.performUndo()
            XCTAssertTrue(model.page?.images.isEmpty == true)
            XCTAssertFalse(model.canUndo)
        }
    }

    @MainActor func testPhotoAndSystemPasteOnNarrowPageKeepProportionsAndPersist() async throws {
        try await fixture { model in
            let photo = try await self.insertCornerPhoto(in: model)
            XCTAssertTrue(model.copySelection())
            let saved = await model.flush(); XCTAssertTrue(saved)
            var narrow = PageSnapshot(); narrow.width = 48; narrow.height = 400
            let destination = try await model.workspace.addPage(narrow)
            await model.select(destination)
            XCTAssertEqual(model.page?.id, destination.id)
            await model.pasteSelection()
            let copy = try XCTUnwrap(model.page?.images.first)
            XCTAssertEqual(copy.width, narrow.width, accuracy: 0.001)
            XCTAssertEqual(copy.width / copy.height, photo.width / photo.height, accuracy: 0.001)
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 48, height: 400).insetBy(dx: -0.001, dy: -0.001).contains(model.selectionBounds))

            UIPasteboard.general.string = "X"
            await model.pasteSelection(plainText: true)
            let text = try XCTUnwrap(model.page?.texts.first)
            XCTAssertGreaterThan(text.width, 0)
            XCTAssertLessThanOrEqual(text.x + text.width, narrow.width)
            let committed = await model.flush(); XCTAssertTrue(committed)
            let stored = try await model.workspace.pageSnapshot(destination.id)
            XCTAssertEqual(stored.images, [copy]); XCTAssertEqual(stored.texts, [text])
        }
    }

    @MainActor func testDuplicatingCornerPhotoFindsFreeSpaceWithoutMovingOriginal() async throws {
        try await fixture { model in
            let original = try await self.insertCornerPhoto(in: model)
            let page = try XCTUnwrap(model.page), before = model.selectionBounds
            model.history.clear()
            model.duplicateSelectedObject()
            let copy = try XCTUnwrap(model.page?.images.last)
            XCTAssertNotEqual(copy.id, original.id)
            XCTAssertEqual(model.page?.images, [original, copy])
            XCTAssertEqual(model.selectedIDs, [copy.id])
            XCTAssertEqual(model.selectionBounds.size, before.size)
            XCTAssertTrue(CGRect(x: 0, y: 0, width: page.width, height: page.height).contains(model.selectionBounds))
            XCTAssertFalse(before.intersects(model.selectionBounds))
            await model.performUndo()
            XCTAssertEqual(model.page?.images, [original])
            XCTAssertFalse(model.canUndo)
        }
    }

    @MainActor func testMixedDuplicateNearEdgeTranslatesPhotoTextAndInkTogetherInOneUndo() async throws {
        try await fixture { model in
            let photo = try await self.insertCornerPhoto(in: model)
            var text = TextElement(text: "Fig. 1")
            text.width = 90; text.x = photo.x - 110; text.y = photo.y + 10
            model.mutatePage("Didascalia") { $0.texts.append(text) }
            let points = [text.x, photo.x + 90].enumerated().map { index, x in
                PKStrokePoint(location: CGPoint(x: x, y: photo.y - 20), timeOffset: Double(index) * 0.1,
                    size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            let stroke = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
            model.installNativeInk(PKDrawing(strokes: [stroke]))
            model.selectedIDs = [photo.id, text.id]; model.selectionIncludesInk = true; model.selectedStrokeIndices = [0]
            let page = try XCTUnwrap(model.page)
            model.history.clear()
            model.duplicateSelectedObject()
            let photoCopy = try XCTUnwrap(model.page?.images.last), textCopy = try XCTUnwrap(model.page?.texts.last)
            XCTAssertNotEqual(photoCopy.id, photo.id); XCTAssertNotEqual(textCopy.id, text.id)
            XCTAssertEqual(model.selectedIDs, [photoCopy.id, textCopy.id])
            XCTAssertTrue(model.selectionIncludesInk); XCTAssertEqual(model.selectedStrokeIndices, [1])
            XCTAssertTrue(CGRect(x: 0, y: 0, width: page.width, height: page.height).contains(model.selectionBounds))
            let dx = photoCopy.x - photo.x, dy = photoCopy.y - photo.y
            XCTAssertEqual(textCopy.x - text.x, dx, accuracy: 0.01)
            XCTAssertEqual(textCopy.y - text.y, dy, accuracy: 0.01)
            let strokes = model.canvas.drawing.strokes
            XCTAssertEqual(strokes.count, 2)
            let inkCopy = try XCTUnwrap(strokes.last)
            XCTAssertEqual(inkCopy.renderBounds.midX - stroke.renderBounds.midX, CGFloat(dx), accuracy: 0.5)
            XCTAssertEqual(inkCopy.renderBounds.midY - stroke.renderBounds.midY, CGFloat(dy), accuracy: 0.5)
            await model.performUndo()
            XCTAssertEqual(model.page?.images, [photo]); XCTAssertEqual(model.page?.texts, [text])
            XCTAssertEqual(model.canvas.drawing.strokes.count, 1)
            XCTAssertFalse(model.canUndo)
        }
    }

    @MainActor func testQuarterTurnWithScalePreservesPhotoProportionsAndPivotThroughUndo() async throws {
        try await fixture { model in
            let picture = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 10)).image { output in
                UIColor.red.setFill(); output.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
            }
            let file = try await model.workspace.storeImage(try XCTUnwrap(picture.pngData()))
            var photo = ImageElement(file: file, width: 200, height: 100)
            photo.x = 100; photo.y = 200
            model.page?.images = [photo]; model.selectedIDs = [photo.id]
            model.transformSelection(scale: 1.5, degrees: 90, anchor: CGPoint(x: 200, y: 300))
            let bounds = model.selectionBounds
            XCTAssertEqual(bounds.midX, 275, accuracy: 0.01)
            XCTAssertEqual(bounds.midY, 300, accuracy: 0.01)
            XCTAssertEqual(bounds.width, 150, accuracy: 0.01)
            XCTAssertEqual(bounds.height, 300, accuracy: 0.01)
            let exported = try model.selectionImage()
            XCTAssertEqual(exported.size.width, 154, accuracy: 0.5)
            XCTAssertEqual(exported.size.height, 304, accuracy: 0.5)
            let rotated = try XCTUnwrap(model.page?.images.first)
            await model.performUndo()
            XCTAssertEqual(model.page?.images.first, photo)
            await model.performRedo()
            XCTAssertEqual(model.page?.images.first, rotated)

            model.selectedIDs = [photo.id]
            model.transformSelection(degrees: -15)
            XCTAssertEqual(model.page?.images.first?.rotation, 75)
            XCTAssertEqual(model.page?.images.first?.width, 300)
            XCTAssertEqual(model.page?.images.first?.height, 150)
            model.rotateSelectedImage()
            XCTAssertEqual(model.page?.images.first?.rotation, 165)
            XCTAssertEqual(model.page?.images.first?.width, 300)
            XCTAssertEqual(model.page?.images.first?.height, 150)
        }
    }

    @MainActor func testMixedRotationPreservesPlainAndFormattedTextWithoutRewritingRTF() async throws {
        try await fixture { model in
            let plain = TextElement(text: "Testo semplice")
            var rich = TextElement(text: "Evidenza")
            rich.y = 180
            rich.rtf = try XCTUnwrap(RichText.data(NSAttributedString(string: rich.text,
                attributes: [.font: UIFont.boldSystemFont(ofSize: 24), .foregroundColor: UIColor.red])))
            model.page?.texts = [plain, rich]; model.selectedIDs = [plain.id, rich.id]
            model.transformSelection(degrees: -90)
            let texts = try XCTUnwrap(model.page?.texts)
            XCTAssertEqual(texts[0].rotation, -90); XCTAssertEqual(texts[1].rotation, -90)
            XCTAssertNil(texts[0].rtf); XCTAssertEqual(texts[1].rtf, rich.rtf)
            await model.performUndo()
            XCTAssertEqual(model.page?.texts, [plain, rich])
        }
    }

    @MainActor func testRotatedImageBoundsMatchTheRendererAndLargeSelectionIsRefusedBeforeAllocation() async throws {
        try await fixture { model in
            var image = ImageElement(file: "images/not-needed.png", width: 200, height: 100)
            image.x = 100; image.y = 200; image.rotation = 90
            model.page?.images = [image]; model.selectedIDs = [image.id]
            XCTAssertEqual(model.selectionBounds.width, 200, accuracy: 0.01)
            XCTAssertEqual(model.selectionBounds.height, 100, accuracy: 0.01)
            image.rotation = 45; model.page?.images = [image]
            XCTAssertEqual(model.selectionBounds.width, 300 / sqrt(2), accuracy: 0.01)
            XCTAssertEqual(model.selectionBounds.midX, 200, accuracy: 0.01)
            image.width = 5000; image.height = 5000; model.page?.images = [image]
            XCTAssertThrowsError(try model.selectionImage())
        }
    }
    @MainActor private func pixels(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }
}
