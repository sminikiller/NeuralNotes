import Foundation

/// Word marks are vector rectangles, not simulated marker strokes. The native
/// ink stays unchanged; repeated passes over a word do not darken its color.
public enum WordHighlights {
    public enum Failure: LocalizedError {
        case limit
        public var errorDescription: String? { "Troppe evidenziazioni in questa pagina. Rimuovine alcune prima di aggiungerne altre." }
    }
    /// Preview and commit must ignore marks on other layers, even at exactly
    /// the same coordinates. A nil owner and the page ID both mean Base.
    public struct Coverage {
        private struct Box: Hashable {
            let x: Double, y: Double, width: Double, height: Double
            init(_ rect: CGRect) {
                x = rect.minX; y = rect.minY; width = rect.width; height = rect.height
            }
        }
        private var boxes = Set<Box>()
        public init(_ marks: [PDFMarkup], pageID: UUID?, layerID: UUID?, color: InkColor, opacity: Double) {
            for mark in marks where mark.wordHighlight == true && (mark.layerID ?? pageID) == (layerID ?? pageID)
                && (mark.color ?? .yellow) == color && (mark.opacity ?? 0.25) == opacity {
                boxes.insert(Box(CGRect(x: mark.x, y: mark.y, width: mark.width, height: mark.height)))
            }
        }
        public func contains(_ rect: CGRect) -> Bool { boxes.contains(Box(rect)) }
        fileprivate mutating func insert(_ rect: CGRect) -> Bool { boxes.insert(Box(rect)).inserted }
    }
    public static func appending(words: [PageWord], indices: [Int], to existing: [PDFMarkup],
                                 color: InkColor, width: Double, height: Double, opacity: Double = WritingOptions.defaultMarkerOpacity,
                                 pageID: UUID? = nil, layerID: UUID? = nil) throws -> [PDFMarkup] {
        guard (0.1...1).contains(opacity), color.isValid, width.isFinite, height.isFinite, width > 0, height > 0 else { return existing }
        var result = existing
        var seen = Coverage(existing, pageID: pageID, layerID: layerID, color: color, opacity: opacity)
        var ids = Set(existing.map(\.id))
        let page = CGRect(x: 0, y: 0, width: width, height: height)
        for i in Set(indices).sorted() where words.indices.contains(i) {
            let raw = words[i].rect
            guard [raw.minX, raw.minY, raw.width, raw.height].allSatisfy(\.isFinite), raw.width > 0, raw.height > 0 else { continue }
            let rect = raw.insetBy(dx: -1.5, dy: -1.5).intersection(page)
            guard !rect.isNull, !rect.isEmpty, [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite) else { continue }
            guard seen.insert(rect) else { continue }
            guard result.count < 20_000 else { throw Failure.limit }
            var mark = PDFMarkup(kind: .highlight, x: rect.minX, y: rect.minY, width: rect.width, height: rect.height, text: words[i].text)
            mark.layerID = layerID == pageID ? nil : layerID
            mark.wordHighlight = true; mark.color = color; mark.opacity = opacity
            while ids.contains(mark.id) { mark.id = UUID() }
            ids.insert(mark.id); result.append(mark)
        }
        return result
    }
}
