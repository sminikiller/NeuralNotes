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
    private var traceBounds = CGRect.null
    private var ready: Bool
    private var trace: [CGPoint] = []
    private var freehandPath = CGMutablePath()
    private let preview: LiveMarkerPreview
    private let color: UIColor
    private let width: Double, opacity: Double
    private let page: PageSnapshot
    private struct WordRect: Hashable {
        let x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat
        init(_ rect: CGRect) { x = rect.minX; y = rect.minY; width = rect.width; height = rect.height }
    }
    private let existingHighlights: Set<WordRect>
    private var lastWordRects: [CGRect]?
    var selectsWords: Bool { wordMode }
    init?(host: CanvasHost, model: EditorViewModel) {
        guard model.hasLease, !model.loading, !model.navigating, model.canEditActiveLayer, let page = model.page, model.markerCustomInput else { return nil }
        self.host = host; self.model = model; pageID = page.id; before = model.canvas.drawing
        wordMode = model.wordHighlightEnabled
        ready = false
        self.page = page; color = PaperInk.color(model.ink); width = model.markerWidth
        let selectedColor = InkColor(model.ink), strength = model.writingOptions.effectiveMarkerOpacity
        opacity = strength
        existingHighlights = wordMode ? Set((page.pdfMarkups ?? []).filter {
            $0.wordHighlight == true && ($0.color ?? .yellow) == selectedColor && ($0.opacity ?? 0.25) == strength
        }.map { WordRect(CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)) }) : []
        preview = LiveMarkerPreview(host: host, page: page, baseline: before, color: color, opacity: strength)
        if wordMode { model.beginMarkupGesture() }
        else { model.strokeBegan(); model.drawingShape = true }
    }
    private func refreshWords() {
        guard wordMode, !ready, let start = trace.first, let page = model?.page, page.id == pageID else { return }
        ready = PageWordIndex.shared.isReady(page)
        if picker == nil || ready {
            picker = PageWords.StrokePicker(groups: PageWordIndex.shared.groups(for: page), start: start)
        }
    }
    func move(_ samples: [CGPoint]) {
        guard host != nil, !samples.isEmpty else { return }
        let first = trace.isEmpty
        trace.append(contentsOf: samples)
        let thin = trace.count > 2000
        if thin { trace = trace.enumerated().filter { $0.offset % 2 == 0 || $0.offset == trace.count - 1 }.map(\.element) }
        if wordMode {
            if thin { traceBounds = .null }
            for point in (thin ? trace : samples) { traceBounds = traceBounds.union(CGRect(origin: point, size: .zero)) }
        }
        refreshWords()
        let path = UIBezierPath()
        if wordMode, let selected = picker?.selection(trace: trace, bounds: traceBounds) {
            // Use the exact committed word rectangles and skip already-colored words.
            let pageBox = CGRect(x: 0, y: 0, width: page.width, height: page.height)
            let rects = selected.indices.map { selected.words[$0].rect.insetBy(dx: -1.5, dy: -1.5).intersection(pageBox) }
                .filter { !$0.isNull && !$0.isEmpty && !existingHighlights.contains(WordRect($0)) }
            guard rects != lastWordRects else { return }
            lastWordRects = rects
            for rect in rects { path.append(UIBezierPath(rect: rect)) }
            preview.update(path: path.cgPath)
        } else if !wordMode {
            if thin { freehandPath = CGMutablePath() }
            for (i, p) in (thin ? trace : samples).enumerated() {
                if (first || thin) && i == 0 { freehandPath.move(to: p) } else { freehandPath.addLine(to: p) }
            }
            preview.update(path: freehandPath.copy(strokingWithWidth: CGFloat(width), lineCap: .round, lineJoin: .round, miterLimit: 10))
        } else { lastWordRects = nil; preview.update(path: path.cgPath) }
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
            guard !cancelled else { return }
            refreshWords()
            if let selected = picker?.selection(trace: trace, bounds: traceBounds) { model.highlightWords(selected) }
            else {
                model.status = model.page.map { PageWordIndex.shared.isPreparing($0) } == true
                    ? "Lettura delle parole in corso: ripassa quando sono pronte"
                    : "Nessuna parola selezionata. Per disegnare scegli Tratto libero"
                model.prepareMarkerWords()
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
