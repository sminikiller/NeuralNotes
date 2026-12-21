import Foundation

public enum SelectionArrangement: String, CaseIterable, Sendable {
    case left, center, right, top, middle, bottom, horizontal, vertical, width, height
    public var title: String {
        switch self {
        case .left: return "Allinea a sinistra"; case .center: return "Allinea al centro"
        case .right: return "Allinea a destra"; case .top: return "Allinea in alto"
        case .middle: return "Allinea a metà"; case .bottom: return "Allinea in basso"
        case .horizontal: return "Distribuisci in orizzontale"; case .vertical: return "Distribuisci in verticale"
        case .width: return "Uguaglia larghezza"; case .height: return "Uguaglia altezza"
        }
    }
    public var minimumCount: Int { self == .horizontal || self == .vertical ? 3 : 2 }
    /// Keys and order are preserved. Distribution keeps both outer objects fixed.
    public func applying(_ values: [UUID: SnapRect]) -> [UUID: SnapRect] {
        guard values.count >= minimumCount, values.values.allSatisfy(\.valid) else { return values }
        let minX = values.values.map(\.x).min()!, maxX = values.values.map(\.maxX).max()!
        let minY = values.values.map(\.y).min()!, maxY = values.values.map(\.maxY).max()!
        var result = values
        if self == .horizontal || self == .vertical {
            let horizontal = self == .horizontal
            let sorted = values.sorted {
                let a = horizontal ? $0.value.x : $0.value.y, b = horizontal ? $1.value.x : $1.value.y
                return a == b ? $0.key.uuidString < $1.key.uuidString : a < b
            }
            let total = sorted.reduce(0.0) { $0 + (horizontal ? $1.value.width : $1.value.height) }
            let first = sorted.first!.value, last = sorted.last!.value
            let start = horizontal ? first.x : first.y, end = horizontal ? last.maxX : last.maxY
            let gap = (end - start - total) / Double(values.count - 1)
            var position = start
            for (id, original) in sorted {
                var rect = original
                if horizontal { rect.x = position } else { rect.y = position }
                result[id] = rect; position += (horizontal ? rect.width : rect.height) + gap
            }
            return result
        }
        let width = values.values.map(\.width).max()!, height = values.values.map(\.height).max()!
        for (id, original) in values {
            var rect = original
            switch self {
            case .left: rect.x = minX
            case .center: rect.x = (minX + maxX - rect.width) / 2
            case .right: rect.x = maxX - rect.width
            case .top: rect.y = minY
            case .middle: rect.y = (minY + maxY - rect.height) / 2
            case .bottom: rect.y = maxY - rect.height
            case .width: rect.width = width
            case .height: rect.height = height
            default: break
            }
            result[id] = rect
        }
        return result
    }
}

/// All inputs are in paper coordinates, independent of screen zoom.
public enum PagePlacement {
    public static func origin(for size: CGSize, in area: CGRect, near requested: CGPoint? = nil,
                              avoiding obstacles: [CGRect]) -> CGPoint {
        let w = size.width, h = size.height
        let dx = max(0, area.width - w), dy = max(0, area.height - h)
        let right = area.minX + dx, bottom = area.minY + dy
        let center = CGPoint(x: area.minX + dx / 2, y: area.minY + dy / 2)
        let preferred = CGPoint(x: min(right, max(area.minX, requested?.x ?? center.x)),
                                y: min(bottom, max(area.minY, requested?.y ?? center.y)))
        let gap: CGFloat = 6
        let target = CGRect(origin: preferred, size: size).insetBy(dx: -gap, dy: -gap)
        guard obstacles.contains(where: { target.intersects($0) }) else { return preferred }

        // Scan gaps at a bounded number of columns. A fixed grid alone misses
        // narrow spaces between the last clip and a handwritten paragraph.
        var columns = [preferred.x, center.x, area.minX, right]
        for box in obstacles.suffix(8) {
            for x in [box.minX - gap - w, box.maxX + gap] where x > area.minX && x < right {
                columns.append(x)
            }
        }
        let rows = obstacles.sorted { $0.minY < $1.minY }
        var best = preferred, distance = CGFloat.infinity
        var visited = Set<CGFloat>()
        for x in columns where visited.insert(x).inserted {
            let horizontal = (x - preferred.x) * (x - preferred.x)
            if horizontal >= distance { continue }
            var start = area.minY
            func considerGap(until end: CGFloat) {
                guard start <= end else { return }
                let y = min(end, max(start, preferred.y))
                let score = horizontal + (preferred.y - y) * (preferred.y - y)
                if score < distance { best = CGPoint(x: x, y: y); distance = score }
            }
            for box in rows where box.minX < x + w + gap && box.maxX > x - gap {
                considerGap(until: min(bottom, box.minY - gap - h))
                start = max(start, box.maxY + gap)
                if start > bottom { break }
            }
            considerGap(until: bottom)
        }
        if distance.isFinite { return best }

        // Crowded page. Keep the whole clip in view and minimise overlap.
        var minimum = CGFloat.infinity
        for y in [preferred.y, center.y, area.minY, bottom, area.minY + dy / 4, bottom - dy / 4] {
            for x in [preferred.x, center.x, area.minX, right] {
                let frame = CGRect(x: x, y: y, width: w, height: h)
                var overlap: CGFloat = 0
                for obstacle in obstacles where frame.intersects(obstacle) {
                    let part = frame.intersection(obstacle)
                    overlap += part.width * part.height
                    if overlap >= minimum { break }
                }
                if overlap < minimum { best = frame.origin; minimum = overlap }
                if minimum == 0 { return best }
            }
        }
        return best
    }
}
