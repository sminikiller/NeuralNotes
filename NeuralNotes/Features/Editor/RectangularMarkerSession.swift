import UIKit
import PencilKit
import NeuralNotesCore

@MainActor
final class RectangularMarkerSession {
    private weak var host: CanvasHost?
    private weak var model: EditorViewModel?
    private let page: PageSnapshot, color: InkColor, start: CGPoint
    private let preview: LiveMarkerPreview
    private let snap: Bool
    private let opacity: Double
    private var rectangles: [CGRect] = []
    private var snapLines: RectangularMarker.LineIndex?
    init?(host: CanvasHost, model: EditorViewModel, at point: CGPoint) {
        guard model.hasLease, !model.loading, !model.navigating, model.canEditActiveLayer, let page = model.page else { return nil }
        self.host = host; self.model = model; self.page = page
        opacity = model.writingOptions.effectiveMarkerOpacity
        start = point; color = InkColor(model.ink)
        snap = page.pdfFile != nil && model.writingOptions.rectangleSnapLines == true
        preview = LiveMarkerPreview(host: host, page: page, baseline: model.canvas.drawing, color: PaperInk.color(model.ink), opacity: opacity)
        model.beginMarkupGesture()
    }
    func move(_ points: [CGPoint]) {
        guard let last = points.last else { return }
        let box = CGRect(x: min(start.x, last.x), y: min(start.y, last.y), width: abs(last.x - start.x), height: abs(last.y - start.y))
            .intersection(CGRect(x: 0, y: 0, width: page.width, height: page.height))
        let previous = rectangles
        rectangles = box.isNull || box.width < 1 || box.height < 1 ? [] : [box]
        if snap, snapLines == nil, PageWordIndex.shared.isReady(page) {
            let index = PageWordIndex.shared
            let words = index.markerWords(page)
            snapLines = RectangularMarker.LineIndex(words: words.isEmpty ? (index.groups(for: page).first ?? []) : words)
        }
        if let snapLines, !rectangles.isEmpty {
            let lines = snapLines.snapped(box)
            if !lines.isEmpty { rectangles = lines.map { $0.intersection(CGRect(x: 0, y: 0, width: page.width, height: page.height)) }.filter { !$0.isNull && !$0.isEmpty } }
        }
        guard previous != rectangles else { return }
        let path = CGMutablePath(); path.addRects(rectangles); preview.update(path: path)
    }
    func finish(cancelled: Bool) {
        defer { host?.synchronizePage(); preview.removeFromSuperview() }
        guard let model, model.page?.id == page.id else { return }
        model.drawingShape = false
        guard !cancelled, !rectangles.isEmpty else { return }
        var shapes = rectangles.compactMap { RectangularMarker.make($0, color: color, opacity: opacity) }
        if let anchor = model.audio?.recordingAnchor {
            for i in shapes.indices { shapes[i].audioAnchor = StrokeAnchor(signature: "shape:\(shapes[i].id)", audioSessionID: anchor.0, seconds: anchor.1) }
        }
        model.mutatePage("Evidenziatore rettangolare") { $0.shapes = ($0.shapes ?? []) + shapes }
        model.selectedIDs = Set(shapes.map(\.id)); model.rememberPalette()
        model.prepareMarkerWords()
    }
}
