import UIKit
import PencilKit
import NeuralNotesCore

/// The Lens and the marker use the same sources, priority and word selection.
/// In word mode the preview commits vector word rectangles, never raw ink.
@MainActor
final class MarkerWordSession {
    weak var host: CanvasHost?
    weak var model: EditorViewModel?
    private let before: PKDrawing
    private let pageID: UUID
    private let wordMode: Bool
    private var picker: PageWords.StrokePicker?
    private var previewMatch: PageWords.StrokePicker.Match?
    private var traceBounds = CGRect.null
    private var ready: Bool
    private var trace: [CGPoint] = []
    private let preview: LiveMarkerPreview
    private let color: UIColor
    private let width: Double, opacity: Double
    private let page: PageSnapshot
    private let ownerID: UUID
    private let existingHighlights: WordHighlights.Coverage
    var selectsWords: Bool { wordMode }
    init?(host: CanvasHost, model: EditorViewModel) {
        guard model.hasLease, !model.loading, !model.navigating, model.canEditActiveLayer, let page = model.page, model.markerCustomInput else { return nil }
        self.host = host; self.model = model; pageID = page.id; before = model.canvas.drawing
        wordMode = model.wordHighlightEnabled
        ready = false
        self.page = page; color = PaperInk.color(model.ink); width = model.markerWidth
        let selectedColor = InkColor(model.ink), strength = model.writingOptions.effectiveMarkerOpacity
        opacity = strength
        ownerID = model.activeLayerID ?? page.id
        existingHighlights = WordHighlights.Coverage(wordMode ? (page.pdfMarkups ?? []) : [],
            pageID: page.id, layerID: ownerID, color: selectedColor, opacity: strength)
        preview = LiveMarkerPreview(host: host, page: page, baseline: before, color: color, opacity: strength)
        if wordMode { model.beginMarkupGesture() }
        else { model.strokeBegan(); model.drawingShape = true }
    }
    private func refreshWords() {
        guard wordMode, !ready, let start = trace.first, let page = model?.page, page.id == pageID else { return }
        ready = PageWordIndex.shared.isReady(page)
        if picker == nil || ready {
            picker = PageWordIndex.shared.strokePicker(for: page, start: start)
        }
    }
    func move(_ samples: [CGPoint]) {
        guard host != nil, !samples.isEmpty else { return }
        trace.append(contentsOf: samples)
        let thin = trace.count > 2000
        if thin { trace = trace.enumerated().filter { $0.offset % 2 == 0 || $0.offset == trace.count - 1 }.map(\.element) }
        guard wordMode else {
            preview.append(thin ? trace : samples, width: CGFloat(width), replacing: thin)
            return
        }
        if thin { traceBounds = .null }
        for point in (thin ? trace : samples) { traceBounds = traceBounds.union(CGRect(origin: point, size: .zero)) }
        refreshWords()
        let match = picker?.match(trace: trace, bounds: traceBounds)
        guard match != previewMatch else { return }
        previewMatch = match
        if let selected = match {
            // Use the exact committed word rectangles and skip already-colored words.
            let pageBox = CGRect(x: 0, y: 0, width: page.width, height: page.height)
            let rects = selected.indices.map { selected.words[$0].rect.insetBy(dx: -1.5, dy: -1.5).intersection(pageBox) }
                .filter { !$0.isNull && !$0.isEmpty && !existingHighlights.contains($0) }
            preview.update(rectangles: rects)
        } else { preview.update(rectangles: []) }
    }

    /// Replace the live footprint in page space. Keep the original trace for
    /// the first undo and reuse the same paper, PDF and ink composition.
    func showHeldLine(_ line: [StrokeSample]) {
        guard !wordMode, line.count >= 2 else { return }
        preview.replaceLine(line, width: width)
    }

    func finish(cancelled: Bool) {
        defer {
            // The final surface and preview removal share the same frame.
            host?.synchronizePage()
            preview.removeFromSuperview()
        }
        guard let model, model.page?.id == pageID else { return }
        if wordMode {
            model.drawingShape = false
            guard !cancelled, model.drawingLayerID == ownerID, model.canEditActiveLayer else { return }
            refreshWords()
            if let selected = picker?.selection(trace: trace, bounds: traceBounds) { model.highlightWords(selected) }
            else {
                model.offerMarkerRecovery(trace, index: .shared)
            }
            return
        }
        model.drawingShape = false
        guard !cancelled, trace.count > 1 else { model.cancelGuidedInk(before); return }
        let strokeWidth = CGFloat(self.width)
        let samples = trace.enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.01, size: .init(width: strokeWidth, height: strokeWidth),
                opacity: opacity, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.marker, color: color), path: PKStrokePath(controlPoints: samples, creationDate: Date()))
        model.installNativeInk(PKDrawing(strokes: before.strokes + [stroke]))
        model.strokeEnded(); model.finishInkGesture()
    }
}
