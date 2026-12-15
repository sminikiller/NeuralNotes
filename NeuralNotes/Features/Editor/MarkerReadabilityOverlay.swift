import UIKit
import PencilKit
import NeuralNotesCore

/// Recompose only the visible marker patches with the underlying document.
/// A transparent UIKit view cannot multiply against siblings, so the PDF and
/// ink must share this context. The native canvas keeps receiving all touches.
@MainActor
final class MarkerReadabilityOverlay: UIView {
    private weak var host: CanvasHost?
    private var generation: UUID?
    private var page: PageSnapshot?
    private var drawing = PKDrawing()
    private var markers = PKDrawing()
    private var markerGeneration = UUID()
    private var lastAppend: UUID?
    private var lastTail = CGRect.null
    var compositionBuilds: Int { composition.builds }
    private(set) var paintCount = 0
    private var patches: [CGRect] = []
    private var visiblePatches: [CGRect] = []
    private var hiddenObjects: Set<UUID> = []
    private var hiddenText: UUID?
    private var zoom: CGFloat = 1
    private var origin = CGPoint.zero
    private var region = CGRect.zero
    private let composition = MarkerCompositionCache()
    private let penMask = CAShapeLayer()
    private var penTrace: CGMutablePath?
    private var previousPoint: CGPoint?
    private var liveWidth: CGFloat = 0

    /// A marker patch is opaque, but PencilKit may not publish the new stroke
    /// until lift. Reveal native ink along the tip instead of synthesizing a pen.
    func beginPen(at point: CGPoint, width: CGFloat) {
        endPen()
        guard !isHidden, !patches.isEmpty else { return }
        previousPoint = point; liveWidth = max(1, width) + 2 / zoom
        // A dot may never generate a moved sample. Reveal the Pencil tip on
        // contact, then replace this opening with the rounded path on motion.
        let dot = CGRect(x: point.x - liveWidth / 2, y: point.y - liveWidth / 2, width: liveWidth, height: liveWidth)
        if visiblePatches.contains(where: { $0.intersects(dot) }) {
            reveal(CGPath(ellipseIn: dot, transform: nil))
        }
    }
    func revealPen(_ samples: [CGPoint]) {
        guard var last = previousPoint, !samples.isEmpty, !isHidden else { return }
        var changed = false
        for point in samples where point != last {
            let segment = CGRect(x: min(point.x, last.x), y: min(point.y, last.y),
                width: abs(point.x - last.x), height: abs(point.y - last.y)).insetBy(dx: -liveWidth, dy: -liveWidth)
            if visiblePatches.contains(where: { $0.intersects(segment) }) {
                let trace = penTrace ?? CGMutablePath()
                if trace.isEmpty || trace.currentPoint != last { trace.move(to: last) }
                trace.addLine(to: point)
                penTrace = trace; changed = true
            }
            last = point
        }
        previousPoint = last
        guard changed, let penTrace else { return }
        reveal(penTrace.copy(strokingWithWidth: liveWidth, lineCap: .round, lineJoin: .round, miterLimit: 2))
    }
    private func reveal(_ opening: CGPath) {
        let transform = CGAffineTransform(scaleX: zoom, y: zoom).translatedBy(x: -origin.x, y: -origin.y)
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addPath(opening, transform: transform)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        penMask.frame = bounds; penMask.fillRule = .evenOdd; penMask.path = path
        if layer.mask == nil { layer.mask = penMask }
        CATransaction.commit()
    }
    func endPen() {
        previousPoint = nil; penTrace = nil
        guard layer.mask != nil else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.mask = nil; penMask.path = nil
        CATransaction.commit()
    }
    init() {
        super.init(frame: .zero); isUserInteractionEnabled = false; isOpaque = false; backgroundColor = .clear; isHidden = true
        NotificationCenter.default.addObserver(self, selector: #selector(nnPDFMarkerDetailReady(_:)), name: PDFRasterCache.didRender, object: nil)
    }
    required init?(coder: NSCoder) { nil }
    deinit { NotificationCenter.default.removeObserver(self) }
    @objc private func nnPDFMarkerDetailReady(_ note: Notification) {
        guard let host, let page, !isHidden else { return }
        if PDFRasterCache.affects(note, page: page, package: host.surface.package),
           !host.deferPDFDetailIfWriting(note) { refreshPDFDetail() }
    }
    func refreshPDFDetail() {
        composition.clear()
        if !isHidden { setNeedsDisplay() }
    }
    func reset() {
        endPen()
        region = .zero; page = nil; generation = nil; patches = []; drawing = PKDrawing()
        visiblePatches.removeAll(); hiddenObjects.removeAll(); hiddenText = nil
        markers = PKDrawing(); lastAppend = nil; lastTail = .null
        composition.clear(); layer.contents = nil; isHidden = true
    }
    func update(_ host: CanvasHost?, forceInk: Bool = false, penStart: Int? = nil) {
        guard let host, let model = host.model else { reset(); return }
        guard model.page?.layers == nil else { if !isHidden || page != nil { reset() }; return }
        self.host = host
        let visible = host.surface.frame.intersection(host.bounds)
        guard !visible.isNull, !visible.isEmpty, model.audio?.replayInk != true || model.audio?.playingSessionID == nil,
              host.canvas.layer.opacity > 0 else { isHidden = true; return }
        let nextZoom = max(0.05, host.canvas.zoomScale)
        let at = CGPoint(x: (visible.minX - host.surface.frame.minX) / nextZoom, y: (visible.minY - host.surface.frame.minY) / nextZoom)
        let inkChanged = forceInk || generation != model.inkDisplayGeneration || page?.id != model.page?.id
        let viewport = CGRect(origin: at, size: CGSize(width: visible.width / nextZoom, height: visible.height / nextZoom))
        var changed = !region.insetBy(dx: -0.001, dy: -0.001).contains(viewport) || zoom != nextZoom
        var dirty = CGRect.null
        if !changed, page?.hasSamePaperContent(as: host.surface.page) != true {
            // A word appended away from every freehand patch is already
            // painted by the paper. Keep this overlay's other pixels intact.
            if let page, let damage = host.surface.page.addedWordDamage(since: page) {
                dirty = damage
            } else { changed = true }
        }
        var excluded = host.surface.allHiddenObjectIDs
        if let id = host.surface.hiddenObjectID { excluded.insert(id) }
        if excluded != hiddenObjects || hiddenText != host.surface.hiddenTextID {
            hiddenObjects = excluded; hiddenText = host.surface.hiddenTextID; changed = true
        }
        if inkChanged {
            let next = host.canvas.drawing
            // Only a native pen gesture with a known baseline can reuse the
            // marker set. Undo, scratch, replacement and erasure take the full path.
            if let start = penStart, !forceInk, model.tool == .pen,
               page?.id == host.surface.page.id, model.page?.id == page?.id,
               start >= 0, start < next.strokes.count,
               drawing.strokes.count == start || lastAppend == model.inkGestureGeneration,
               next.strokes.dropFirst(start).allSatisfy({ $0.ink.inkType != .marker }) {
                let tail = next.strokes.dropFirst(start).reduce(CGRect.null) { $0.union($1.renderBounds) }
                dirty = dirty.union(lastAppend == model.inkGestureGeneration ? lastTail.union(tail) : tail)
                lastTail = tail; lastAppend = model.inkGestureGeneration
            } else {
                lastAppend = nil; lastTail = .null
                markers = PKDrawing(strokes: next.strokes.filter { $0.ink.inkType == .marker })
                patches = markers.strokes.map { $0.renderBounds.insetBy(dx: -2, dy: -2) }
                markerGeneration = UUID(); changed = true
            }
            drawing = next
            generation = model.inkDisplayGeneration
        }
        page = host.surface.page
        isHidden = patches.isEmpty
        guard !isHidden else { if layer.contents != nil { layer.contents = nil; composition.clear() }; return }
        if changed {
            if zoom != nextZoom { endPen() }
            region = viewport.insetBy(dx: -128 / nextZoom, dy: -128 / nextZoom)
                .intersection(CGRect(x: 0, y: 0, width: host.surface.page.width, height: host.surface.page.height))
        }
        if changed { visiblePatches = patches.filter { $0.intersects(region) } }
        zoom = nextZoom; origin = region.origin
        let nextFrame = CGRect(x: host.surface.frame.minX + region.minX * zoom, y: host.surface.frame.minY + region.minY * zoom,
            width: region.width * zoom, height: region.height * zoom)
        if frame != nextFrame { frame = nextFrame }
        let budget = sqrt(8_000_000 / max(1, bounds.width * bounds.height))
        let scale = min(host.window?.screen.scale ?? UIScreen.main.scale, budget)
        if contentScaleFactor != scale { contentScaleFactor = scale; changed = true }
        if changed { setNeedsDisplay() }
        else if !dirty.isNull {
            let affected = dirty.insetBy(dx: -3, dy: -3).intersection(region)
            guard !affected.isNull, visiblePatches.contains(where: { $0.intersects(affected) }) else { return }
            setNeedsDisplay(CGRect(x: (affected.minX - origin.x) * zoom, y: (affected.minY - origin.y) * zoom,
                                   width: affected.width * zoom, height: affected.height * zoom).integral)
        }
    }
    override func draw(_ rect: CGRect) {
        guard let host, let model = host.model, let page, let context = UIGraphicsGetCurrentContext() else { return }
        context.scaleBy(x: zoom, y: zoom); context.translateBy(x: -origin.x, y: -origin.y)
        let visible = CGRect(origin: origin, size: CGSize(width: bounds.width / zoom, height: bounds.height / zoom))
        let damage = visible.intersection(context.boundingBoxOfClipPath)
        let clipped = visiblePatches.compactMap { patch -> CGRect? in
            let box = patch.intersection(damage); return box.isNull || box.isEmpty ? nil : box
        }
        guard !clipped.isEmpty else { return }
        context.addRects(clipped); context.clip()
        paintCount += 1
        var hiddenIDs = host.surface.allHiddenObjectIDs
        if let id = host.surface.hiddenObjectID { hiddenIDs.insert(id) }
        if let token = model.eraserCompositionToken {
            composition.drawReplacingContent(page: page, drawing: drawing, token: token, package: host.surface.package,
                bounds: visible, scale: max(0.1, contentScaleFactor * zoom), hiddenIDs: hiddenIDs,
                hiddenTextID: host.surface.hiddenTextID, in: context, pdfMode: .resident)
            return
        }
        // Cache paper, photos and Multiply strokes independently of ordinary
        // ink. A pen crossing a highlight only needs the intersecting pixels.
        composition.draw(page: page, baseline: markers, token: markerGeneration,
            delta: PKDrawing(), package: host.surface.package, bounds: visible, scale: max(0.1, contentScaleFactor * zoom),
            hiddenIDs: hiddenIDs, hiddenTextID: host.surface.hiddenTextID, in: context, pdfMode: .resident)
        let area = context.boundingBoxOfClipPath.insetBy(dx: -2, dy: -2).intersection(visible)
        guard !area.isNull, !area.isEmpty else { return }
        let pens = drawing.strokes.filter { $0.ink.inkType != .marker && $0.renderBounds.intersects(area) }
        guard !pens.isEmpty else { return }
        PaperInk.image(PKDrawing(strokes: pens), from: area, scale: max(0.01, contentScaleFactor * zoom)).draw(in: area)
    }
}
