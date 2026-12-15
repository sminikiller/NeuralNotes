import Foundation

public enum MarkerInputMode: String, CaseIterable, Codable, Sendable {
    case words, freehand, rectangle
    public var title: String {
        switch self { case .words: return "Parole"; case .freehand: return "Tratto libero"; case .rectangle: return "Rettangolo" }
    }
    public init(from decoder: Decoder) throws { self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .words }
}

public enum RectangularMarker {
    public static func make(_ rect: CGRect, color: InkColor, opacity: Double = WritingOptions.defaultMarkerOpacity) -> ShapeElement? {
        guard (0.1...1).contains(opacity), [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite), rect.width >= 1, rect.height >= 1, color.isValid else { return nil }
        var value = ShapeElement(kind: .rectangle, x: rect.minX, y: rect.minY, width: rect.width, height: rect.height,
            red: color.red, green: color.green, blue: color.blue, lineWidth: 1)
        value.rectangularMarker = true; value.fill = color; value.fillOpacity = opacity; value.strokeOpacity = 0; value.cornerRadius = 0
        return value
    }
    /// Horizontal line runs, limited to the user's dragged rectangle. Independent
    /// columns/source groups are never joined across their empty space.
    public static func snapped(_ rect: CGRect, words: [PageWord]) -> [CGRect] {
        LineIndex(words: words).snapped(rect)
    }

    /// Reuse across drags. Skip rows outside the selection without scanning
    /// or sorting the whole PDF page again for every point.
    public struct LineIndex: Sendable {
        private let boxes: [CGRect]
        public init(words: [PageWord]) {
            boxes = words.map(\.rect).filter {
                $0.width > 0 && $0.height > 0 && $0.midX.isFinite && $0.midY.isFinite
            }.sorted { $0.midY == $1.midY ? $0.minX < $1.minX : $0.midY < $1.midY }
        }
        public func snapped(_ rect: CGRect) -> [CGRect] {
            guard !rect.isEmpty else { return [] }
            var low = 0, high = boxes.count
            while low < high {
                let mid = (low + high) / 2
                if boxes[mid].midY < rect.minY { low = mid + 1 } else { high = mid }
            }
            var rows: [[CGRect]] = [], rowBounds: [CGRect] = []
            for box in boxes.dropFirst(low) {
                if box.midY > rect.maxY { break }
                guard rect.contains(CGPoint(x: box.midX, y: box.midY)) else { continue }
                if let last = rowBounds.last, abs(last.midY - box.midY) <= min(last.height, box.height) * 0.4 {
                    rows[rows.count - 1].append(box); rowBounds[rowBounds.count - 1] = last.union(box)
                } else { rows.append([box]); rowBounds.append(box) }
            }
            return RectangularMarker.runs(for: rows)
        }
    }

    private static func runs(for rows: [[CGRect]]) -> [CGRect] {
        var lines: [CGRect] = []
        for row in rows {
            var run: CGRect?
            for box in row.sorted(by: { $0.minX < $1.minX }) {
                if let current = run, box.minX - current.maxX <= max(12, box.height * 2) { run = current.union(box) }
                else { if let current = run { lines.append(current) }; run = box }
            }
            if let run { lines.append(run) }
        }
        return lines.map { $0.insetBy(dx: -1.5, dy: -1.5) }
    }
}
