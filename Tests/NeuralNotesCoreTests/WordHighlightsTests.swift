import XCTest
import Foundation
@testable import NeuralNotesCore

final class WordHighlightsTests: XCTestCase {
    func testPreparedDensePageMatchesLensForUnderlinesLoopsAndSourcePriority() {
        var dense: [PageWord] = []
        for y in 0..<90 {
            for x in 0..<12 {
                let box = CGRect(x: x * 50, y: y * 22, width: 42, height: y % 9 == 0 ? 20 : 13)
                dense.append(PageWord(text: String(dense.count), rect: box))
            }
        }
        let groups = [dense, [PageWord(text: "typed", rect: CGRect(x: 670, y: 120, width: 70, height: 20))]]
        let traces: [[CGPoint]] = [
            [CGPoint(x: 540, y: 45), CGPoint(x: 5, y: 48), CGPoint(x: 24, y: 185)],
            [CGPoint(x: 6, y: -24), CGPoint(x: 595, y: 1978), CGPoint(x: 380, y: 2000)],
            [CGPoint(x: 675, y: 123), CGPoint(x: 712, y: 125)],
            [CGPoint(x: -26, y: 0), CGPoint(x: 132, y: 0), CGPoint(x: 135, y: 95),
             CGPoint(x: -25, y: 96), CGPoint(x: -26, y: 1)]
        ]
        let source = PageWords.StrokePicker.Source(words: dense)
        for trace in traces {
            let picker = PageWords.StrokePicker(groups: groups, start: trace[0])
            let reused = PageWords.StrokePicker(base: source, groups: [groups[1]], start: trace[0])
            var box = CGRect.null, path: [CGPoint] = []
            for point in trace {
                box = box.union(CGRect(origin: point, size: .zero)); path.append(point)
                let expected = PageWords.selection(trace: path, groups: groups)
                let result = picker.selection(trace: path, bounds: box)
                XCTAssertEqual(result?.indices, expected?.indices)
                XCTAssertEqual(result?.words, expected?.words)
                let cached = reused.match(trace: path, bounds: box)
                XCTAssertEqual(cached?.indices, expected?.indices)
                XCTAssertEqual(cached?.words, expected?.words)
            }
        }
    }

    func testMovingInsideAWordKeepsTheSamePreviewUntilRangeOrSourceChanges() throws {
        let base = PageWords.StrokePicker.Source(words: words)
        let start = CGPoint(x: 125, y: 58)
        func match(_ source: PageWords.StrokePicker.Source, _ end: CGPoint) throws -> PageWords.StrokePicker.Match {
            let picker = PageWords.StrokePicker(base: source, groups: [], start: start)
            let bounds = CGRect(origin: start, size: .zero).union(CGRect(origin: end, size: .zero))
            return try XCTUnwrap(picker.match(trace: [start, end], bounds: bounds))
        }
        let first = try match(base, start)
        XCTAssertEqual(first.indices, [1])
        XCTAssertEqual(try match(base, CGPoint(x: 100, y: 70)), first)
        let backwards = try match(base, CGPoint(x: 40, y: 60))
        XCTAssertEqual(backwards.indices, [0, 1])
        XCTAssertNotEqual(backwards, first)
        let nextLine = try match(base, CGPoint(x: 40, y: 82))
        XCTAssertEqual(nextLine.indices, [1, 2])
        XCTAssertNotEqual(nextLine, backwards)
        XCTAssertNotEqual(try match(.init(words: words), start), first)
    }

    private var words: [PageWord] {
        [PageWord(text: "Energia", rect: CGRect(x: 20, y: 50, width: 60, height: 16)),
         PageWord(text: "conservata", rect: CGRect(x: 86, y: 50, width: 80, height: 16)),
         PageWord(text: "Seconda", rect: CGRect(x: 20, y: 75, width: 60, height: 16))]
    }
    func testIntensityIsPersistedAcrossToolsWithoutChangingEarlierMarks() throws {
        var settings = try JSONDecoder().decode(WritingOptions.self, from: JSONEncoder().encode(WritingOptions()))
        XCTAssertNil(settings.markerOpacity)
        XCTAssertEqual(settings.effectiveMarkerOpacity, 0.60)
        let old = try WordHighlights.appending(words: words, indices: [0], to: [], color: .green,
                                               width: 600, height: 800, opacity: 0.25)
        for value in [0.1, 0.6, 1.0] {
            settings.markerOpacity = value
            XCTAssertTrue(settings.isValid)
            let saved = try JSONDecoder().decode(WritingOptions.self, from: JSONEncoder().encode(settings))
            XCTAssertEqual(saved.effectiveMarkerOpacity, value)
            let marks = try WordHighlights.appending(words: words, indices: [1], to: old, color: .green,
                                                     width: 600, height: 800, opacity: value)
            XCTAssertEqual(marks.first, old.first)
            XCTAssertEqual(marks.last?.opacity, value)
            XCTAssertEqual(RectangularMarker.make(words[1].rect, color: .green, opacity: value)?.fillOpacity, value)
        }
        for invalid in [0.0, -1, 1.01, .infinity, .nan] as [Double] {
            settings.markerOpacity = invalid
            XCTAssertFalse(settings.isValid)
            XCTAssertNil(RectangularMarker.make(words[0].rect, color: .red, opacity: invalid))
        }
    }

    func testLensAndMarkerShareSourcePriorityAndExactUnderlineSelection() throws {
        let trace = [CGPoint(x: 24, y: 68), CGPoint(x: 100, y: 68), CGPoint(x: 150, y: 68)]
        let other = [PageWord(text: "Altro riquadro", rect: words[0].rect)]
        let selected = try XCTUnwrap(PageWords.selection(trace: trace, groups: [[], words, other]))
        XCTAssertEqual(selected.words, words); XCTAssertEqual(selected.indices, [0, 1])
        XCTAssertEqual(selected.indices, PageWords.pick(trace: trace, in: words, area: false))
        let reversed = try XCTUnwrap(PageWords.selection(trace: Array(trace.reversed()), groups: [words]))
        XCTAssertEqual(reversed.indices, selected.indices)
        XCTAssertNil(PageWords.selection(trace: [CGPoint(x: 500, y: 500)], groups: [words]))
        let marks = try WordHighlights.appending(words: selected.words, indices: selected.indices, to: [], color: .yellow, width: 600, height: 800)
        XCTAssertEqual(marks.map(\.text), ["Energia", "conservata"])
        XCTAssertTrue(marks.allSatisfy { $0.wordHighlight == true && $0.opacity == 0.60 && $0.color == .yellow })
        XCTAssertLessThan(marks.last!.y + marks.last!.height, Double(words[2].rect.minY))
    }
    func testRepeatPassDoesNotAddMarksOrDarkenButAChosenDifferentColorDoes() throws {
        let first = try WordHighlights.appending(words: words, indices: [0, 1, 1, -1, 99], to: [], color: .green, width: 600, height: 800)
        XCTAssertEqual(first.count, 2)
        let repeated = try WordHighlights.appending(words: words, indices: [1, 0], to: first, color: .green, width: 600, height: 800)
        XCTAssertEqual(repeated, first)
        let recolored = try WordHighlights.appending(words: words, indices: [0], to: first, color: .orange, width: 600, height: 800)
        XCTAssertEqual(recolored.count, 3); XCTAssertEqual(recolored.last?.color, .orange)
        XCTAssertEqual(Set(recolored.map(\.id)).count, 3)
    }
    func testSameWordCanBelongToDifferentLayersButBaseHasOneCanonicalOwner() throws {
        let pageID = UUID(), second = UUID()
        func pass(_ marks: [PDFMarkup], _ layerID: UUID?) throws -> [PDFMarkup] {
            try WordHighlights.appending(words: words, indices: [0], to: marks, color: .yellow,
                width: 600, height: 800, pageID: pageID, layerID: layerID)
        }
        let base = try pass([], pageID)
        XCTAssertEqual(base.count, 1)
        XCTAssertNil(base.first?.layerID)
        XCTAssertEqual(try pass(base, nil), base)
        var explicit = try XCTUnwrap(base.first)
        explicit.layerID = pageID
        XCTAssertEqual(try pass([explicit], nil), [explicit])
        let both = try pass([explicit], second)
        let added = try XCTUnwrap(both.last)
        XCTAssertEqual(both.count, 2)
        XCTAssertEqual(both.first, explicit)
        XCTAssertEqual(added.layerID, second)
        XCTAssertNotEqual(added.id, explicit.id)
        XCTAssertEqual(try pass(both, second), both)
        XCTAssertEqual(try pass(both, nil), both)
    }
    func testClipsToPageSkipsInvalidWordsAndEnforcesMetadataLimit() throws {
        let source = [PageWord(text: "Bordo", rect: CGRect(x: -2, y: -1, width: 20, height: 12)),
                      PageWord(text: "Fuori", rect: CGRect(x: 700, y: 0, width: 20, height: 12)),
                      PageWord(text: "Non finito", rect: CGRect(x: Double.nan, y: 0, width: 20, height: 12))]
        let marks = try WordHighlights.appending(words: source, indices: [0, 1, 2], to: [], color: .yellow, width: 600, height: 800)
        XCTAssertEqual(marks.count, 1); XCTAssertEqual(marks[0].x, 0); XCTAssertEqual(marks[0].y, 0)
        XCTAssertTrue(try WordHighlights.appending(words: words, indices: [0], to: [], color: InkColor(-1, 0, 0), width: 600, height: 800).isEmpty)
        let full = (0..<20_000).map { _ in PDFMarkup(kind: .highlight, x: 300, y: 400, width: 10, height: 10, text: "Preesistente") }
        XCTAssertThrowsError(try WordHighlights.appending(words: words, indices: [0], to: full, color: .yellow, width: 600, height: 800))
    }
    func testLegacyMarkupAndNewMetadataRoundTripAndValidation() throws {
        let legacy = PDFMarkup(kind: .underline, x: 1, y: 2, width: 3, height: 4, text: "Vecchio PDF")
        let decoded = try JSONDecoder().decode(PDFMarkup.self, from: JSONEncoder().encode(legacy))
        XCTAssertEqual(decoded, legacy); XCTAssertNil(decoded.wordHighlight); XCTAssertNil(decoded.color); XCTAssertNil(decoded.opacity)
        var page = PageSnapshot()
        page.pdfMarkups = try WordHighlights.appending(words: words, indices: [0], to: [legacy], color: .blue, width: page.width, height: page.height)
        try PageValidation.validate(page)
        XCTAssertEqual(try JSONDecoder().decode(PageSnapshot.self, from: JSONEncoder().encode(page)), page)
        var invalid = page; invalid.pdfMarkups?[1].opacity = 1.1; XCTAssertThrowsError(try PageValidation.validate(invalid))
        invalid = page; invalid.pdfMarkups?[1].color = InkColor(0, -1, 0); XCTAssertThrowsError(try PageValidation.validate(invalid))
        invalid = page; invalid.pdfMarkups?[1].kind = .underline; XCTAssertThrowsError(try PageValidation.validate(invalid))
        invalid = page; invalid.pdfMarkups?.append(page.pdfMarkups![1]); XCTAssertThrowsError(try PageValidation.validate(invalid))
        XCTAssertEqual(try JSONDecoder().decode(PDFMarkupKind.self, from: Data("\"future-mark\"".utf8)), .highlight)
    }
    func testEraserObjectOptOutIsOptionalAndSurvivesWorkspaceRoundTrip() throws {
        var options = WritingOptions(); XCTAssertTrue(options.erasesObjects)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(options)) as? [String: Any])
        json.removeValue(forKey: "eraseObjects")
        let old = try JSONDecoder().decode(WritingOptions.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.eraseObjects); XCTAssertTrue(old.erasesObjects)
        options.eraseObjects = false
        let decoded = try JSONDecoder().decode(WritingOptions.self, from: JSONEncoder().encode(options))
        XCTAssertEqual(decoded, options); XCTAssertFalse(decoded.erasesObjects)
        options.eraserTarget = .marker; options.eraseObjects = true; XCTAssertFalse(options.erasesObjects)
    }
}
