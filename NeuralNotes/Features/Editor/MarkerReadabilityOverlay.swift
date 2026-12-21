import UIKit
import PencilKit
import NeuralNotesCore

/// Page-space rows for writing and highlights. A short stroke occupies one or
/// two rows. Tall artwork stays in a bounded fallback instead of allocating
/// one entry for every row of a very large drawing.
struct InkRowIndex<Value> {
    private var entries: [(box: CGRect, value: Value)] = []
    private var rows: [Int: [Int]] = [:]
    private var tall: [Int] = []
    var isEmpty: Bool { entries.isEmpty }

    private func range(_ box: CGRect) -> ClosedRange<Int>? {
        guard box.minY.isFinite, box.maxY.isFinite, abs(box.minY) < 1e9, abs(box.maxY) < 1e9 else { return nil }
        return Int(floor(box.minY / 32))...Int(floor(box.maxY / 32))
    }

    mutating func insert(_ value: Value, in box: CGRect) {
        guard !box.isEmpty, !box.isNull else { return }
        let index = entries.count
        entries.append((box, value))
        guard let bands = range(box), bands.count <= 16 else { tall.append(index); return }
        for band in bands { rows[band, default: []].append(index) }
    }

    /// Called for each coalesced Pencil sample. No temporary arrays or sets.
    func intersects(_ rect: CGRect) -> Bool {
        guard !rect.isEmpty, !rect.isNull else { return false }
        guard let bands = range(rect), bands.count <= 64 else {
            return entries.contains { $0.box.intersects(rect) }
        }
        for band in bands {
            if rows[band]?.contains(where: { entries[$0].box.intersects(rect) }) == true { return true }
        }
        return tall.contains { entries[$0].box.intersects(rect) }
    }

    func matches(_ rect: CGRect) -> (values: [Value], examined: Int) {
        guard !rect.isEmpty, !rect.isNull else { return ([], 0) }
        // Whole-page layout is cheaper as a single ordered pass.
        guard let bands = range(rect), bands.count < 16 else {
            return (entries.compactMap { $0.box.intersects(rect) ? $0.value : nil }, entries.count)
        }
        var indices: [Int] = []
        var examined = tall.count
        for band in bands {
            guard let members = rows[band] else { continue }
            examined += members.count
            for index in members {
                let box = entries[index].box
                // Include a multi-row stroke just once, in its first queried row.
                if band != bands.lowerBound && box.minY < CGFloat(band * 32) { continue }
                if box.intersects(rect) { indices.append(index) }
            }
        }
        for index in tall where entries[index].box.intersects(rect) { indices.append(index) }
        // Preserve the original compositing order, including translucent pens.
        if bands.count > 1 || !tall.isEmpty { indices.sort() }
        return (indices.map { entries[$0].value }, examined)
    }
}

/// Recompose only the visible marker patches with the underlying document.
/// A transparent UIKit view cannot multiply against siblings, so the PDF and
/// ink must share this context. The native canvas keeps receiving all touches.
@MainActor
final class MarkerReadabilityOverlay: UIView {
    private weak var host: CanvasHost?
    private var generation: UUID?
    private var page: PageSnapshot?
    private var strokes: [PKStroke] = []
    /// Reuse only an up-to-date, small native stroke list for insertion.
    /// No indexing, extra observation or rendering on the writing path.
    func placementFrames(pageID: UUID, generation: UUID) -> [CGRect]? {
        guard page?.id == pageID, self.generation == generation, strokes.count <= 512 else { return nil }
        return strokes.map(\.renderBounds)
    }

    private var penRows = InkRowIndex<Int>()
    private var indexedPrefix = 0
    private var appendStart: Int?
    private(set) var lastPenCandidates = 0
    private(set) var indexedStrokeVisits = 0
    private var markers = PKDrawing()
    private var markerGeneration = UUID()
    private var lastAppend: UUID?
    private var lastTail = CGRect.null
    var compositionBuilds: Int { composition.builds }
    private(set) var paintCount = 0
    private var patches = InkRowIndex<CGRect>()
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
        if patches.intersects(dot.intersection(region)) {
            reveal(CGPath(ellipseIn: dot, transform: nil))
        }
    }
    func revealPen(_ samples: [CGPoint]) {
        guard var last = previousPoint, !samples.isEmpty, !isHidden else { return }
        var changed = false
        for point in samples where point != last {
            let segment = CGRect(x: min(point.x, last.x), y: min(point.y, last.y),
                width: abs(point.x - last.x), height: abs(point.y - last.y)).insetBy(dx: -liveWidth, dy: -liveWidth)
            if patches.intersects(segment.intersection(region)) {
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
        region = .zero; page = nil; generation = nil; patches = InkRowIndex(); strokes = []
        penRows = InkRowIndex(); indexedPrefix = 0; appendStart = nil
        hiddenObjects.removeAll(); hiddenText = nil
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
            // An appended image or word outside the marker patches is
            // already painted by the paper. Keep all other pixels intact.
            if let page, let damage = host.surface.page.appendedPaperDamage(since: page) {
                dirty = damage
            } else { changed = true }
        }
        var excluded = host.surface.allHiddenObjectIDs
        if let id = host.surface.hiddenObjectID { excluded.insert(id) }
        if excluded != hiddenObjects || hiddenText != host.surface.hiddenTextID {
            hiddenObjects = excluded; hiddenText = host.surface.hiddenTextID; changed = true
        }
        if inkChanged {
            let next = host.canvas.drawing.strokes
            let sameGesture = lastAppend == model.inkGestureGeneration && appendStart == penStart
            // Only a native pen gesture with a known baseline can reuse the
            // marker set. Undo, scratch, replacement and erasure take the full path.
            if let start = penStart, model.tool == .pen,
               page?.id == host.surface.page.id, model.page?.id == page?.id,
               start >= indexedPrefix, start < next.count,
               strokes.count == start || sameGesture,
               next[start...].allSatisfy({ $0.ink.inkType != .marker }) {
                if !patches.isEmpty {
                    let tail = next[start...].reduce(CGRect.null) { $0.union($1.renderBounds) }
                    let affected = sameGesture ? lastTail.union(tail) : tail
                    // PencilKit's delivery and our history commit often describe
                    // exactly the same stroke. Equal bounds alone are insufficient.
                    if patches.intersects(affected.insetBy(dx: -3, dy: -3).intersection(region)),
                       !sameGesture || tail != lastTail || !NativeInkComparison.equalStrokes(
                            Array(strokes[start...]), Array(next[start...])) {
                        dirty = dirty.union(affected)
                    }
                    lastTail = tail
                }
                appendStart = start; lastAppend = model.inkGestureGeneration
            } else {
                lastAppend = nil; lastTail = .null; appendStart = nil
                penRows = InkRowIndex(); indexedPrefix = 0
                let highlighted = next.filter { $0.ink.inkType == .marker }
                markers = PKDrawing(strokes: highlighted)
                patches = InkRowIndex()
                for marker in highlighted {
                    let box = marker.renderBounds.insetBy(dx: -2, dy: -2)
                    patches.insert(box, in: box)
                }
                markerGeneration = UUID(); changed = true
            }
            strokes = next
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
            guard !affected.isNull, patches.intersects(affected) else { return }
            setNeedsDisplay(CGRect(x: (affected.minX - origin.x) * zoom, y: (affected.minY - origin.y) * zoom,
                                   width: affected.width * zoom, height: affected.height * zoom).integral)
        }
    }
    override func draw(_ rect: CGRect) {
        guard let host, let model = host.model, let page, let context = UIGraphicsGetCurrentContext() else { return }
        context.scaleBy(x: zoom, y: zoom); context.translateBy(x: -origin.x, y: -origin.y)
        let visible = CGRect(origin: origin, size: CGSize(width: bounds.width / zoom, height: bounds.height / zoom))
        let damage = visible.intersection(context.boundingBoxOfClipPath)
        let clipped = patches.matches(damage).values.compactMap { patch -> CGRect? in
            let box = patch.intersection(damage); return box.isNull || box.isEmpty ? nil : box
        }
        guard !clipped.isEmpty else { return }
        context.addRects(clipped); context.clip()
        paintCount += 1
        var hiddenIDs = host.surface.allHiddenObjectIDs
        if let id = host.surface.hiddenObjectID { hiddenIDs.insert(id) }
        if let token = model.eraserCompositionToken {
            composition.drawReplacingContent(page: page, drawing: host.canvas.drawing, token: token, package: host.surface.package,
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
        // The last native stroke may still change at lift. Index the stable
        // prefix once, and promote the previous tail only on the next paint.
        let end = appendStart ?? strokes.count
        if indexedPrefix < end {
            for i in indexedPrefix..<end where strokes[i].ink.inkType != .marker {
                penRows.insert(i, in: strokes[i].renderBounds)
            }
            indexedStrokeVisits += end - indexedPrefix
            indexedPrefix = end
        }
        let nearby = penRows.matches(area)
        var pens = nearby.values.map { strokes[$0] }
        lastPenCandidates = nearby.examined + strokes.count - end
        for stroke in strokes[end...] where stroke.renderBounds.intersects(area) { pens.append(stroke) }
        guard !pens.isEmpty else { return }
        PaperInk.image(PKDrawing(strokes: pens), from: area, scale: max(0.01, contentScaleFactor * zoom)).draw(in: area)
    }
}
