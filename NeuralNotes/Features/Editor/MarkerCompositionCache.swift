import UIKit
import PencilKit
import NeuralNotesCore

/// At most two viewport images, two million pixels each. Reused for all the
/// samples of a pen/marker stroke: a PDF is never redrawn per pointer sample.
@MainActor
final class MarkerCompositionCache {
    private var token: UUID?
    private var page: PageSnapshot?
    private var bounds = CGRect.zero
    private var scale: CGFloat = 1
    private var hiddenIDs = Set<UUID>()
    private var hiddenTextID: UUID?
    private var base: UIImage?
    private var pens: UIImage?
    private var package: URL?
    private var pdfVersion = -1
    private var pdfMode = PDFRenderMode.vector
    private(set) var builds = 0
    func clear() { token = nil; page = nil; base = nil; pens = nil; pdfVersion = -1 }
    /// Object/markup erasure also changes the document. Cache only immutable
    /// paper/PDF pixels, then draw the current objects and ink over that base.
    func drawReplacingContent(page: PageSnapshot, drawing: PKDrawing, token: UUID, package: URL,
                              bounds: CGRect, scale: CGFloat, hiddenIDs: Set<UUID>, hiddenTextID: UUID?, in context: CGContext, pdfMode: PDFRenderMode = .vector) {
        var paper = PageSnapshot(id: page.id)
        paper.width = page.width; paper.height = page.height; paper.paper = page.paper; paper.appearance = page.appearance
        paper.pdfFile = page.pdfFile; paper.pdfIndex = page.pdfIndex
        draw(page: paper, baseline: PKDrawing(), token: token, delta: PKDrawing(), package: package,
            bounds: bounds, scale: scale, hiddenIDs: [], hiddenTextID: nil, in: context, pdfMode: pdfMode)
        PageRenderer.drawMarkups((page.pdfMarkups ?? []).filter { $0.wordHighlight != true }, in: context)
        var ids = Set(page.objectIDs).subtracting(hiddenIDs)
        if let hiddenTextID { ids.remove(hiddenTextID) }
        PageRenderer.drawSelected(ids, foreground: false, page: page, package: package, in: context, displayOnly: pdfMode != .vector)
        PageRenderer.drawMarkups((page.pdfMarkups ?? []).filter { $0.wordHighlight == true }, in: context)
        LegibleInkRenderer.draw(drawing, in: context, bounds: bounds, scale: scale)
    }
    func drawLiveMarker(page: PageSnapshot, baseline: PKDrawing, token: UUID, footprint: CGPath,
                        color: UIColor, opacity: CGFloat = WritingOptions.defaultMarkerOpacity, package: URL, bounds: CGRect, scale: CGFloat, in context: CGContext, pdfMode: PDFRenderMode = .vector) {
        drawBase(page: page, baseline: baseline, token: token, package: package,
            bounds: bounds, scale: scale, hiddenIDs: [], hiddenTextID: nil, pdfMode: pdfMode)
        context.saveGState(); context.setBlendMode(.multiply)
        context.setFillColor(color.withAlphaComponent(opacity).cgColor); context.addPath(footprint); context.fillPath()
        context.restoreGState()
        // Existing ordinary ink, including white writing on dark paper, stays above the color.
        pens?.draw(in: bounds)
    }
    func draw(page: PageSnapshot, baseline: PKDrawing, token: UUID, delta: PKDrawing, package: URL,
              bounds: CGRect, scale: CGFloat, hiddenIDs: Set<UUID>, hiddenTextID: UUID?, in context: CGContext, pdfMode: PDFRenderMode = .vector) {
        drawBase(page: page, baseline: baseline, token: token, package: package,
            bounds: bounds, scale: scale, hiddenIDs: hiddenIDs, hiddenTextID: hiddenTextID, pdfMode: pdfMode)
        guard !delta.strokes.isEmpty else { pens?.draw(in: bounds); return }
        let area = delta.bounds.insetBy(dx: -2, dy: -2).intersection(bounds)
        guard !area.isNull, !area.isEmpty else { pens?.draw(in: bounds); return }
        let newMarkers = delta.strokes.filter { $0.ink.inkType == .marker }
        if !newMarkers.isEmpty {
            LegibleInkRenderer.draw(PKDrawing(strokes: newMarkers), in: context, bounds: area, scale: scale)
        }
        pens?.draw(in: bounds)
        if newMarkers.count < delta.strokes.count {
            let newPens = delta.strokes.filter { $0.ink.inkType != .marker }
            LegibleInkRenderer.draw(PKDrawing(strokes: newPens), in: context, bounds: area, scale: scale)
        }
    }

    // Keep paper and markers separate from ordinary ink. Rendering pens into
    // both layers doubles the first rasterization and darkens antialiased edges.
    private func drawBase(page: PageSnapshot, baseline: PKDrawing, token: UUID, package: URL,
                          bounds: CGRect, scale: CGFloat, hiddenIDs: Set<UUID>, hiddenTextID: UUID?, pdfMode: PDFRenderMode) {
        let limitedScale = max(0.05, min(scale, sqrt(2_000_000 / max(1, bounds.width * bounds.height))))
        // Resident-only overlays invalidate explicitly on a display notification.
        // A tile arriving between two Pencil samples must not rebuild the viewport.
        let nextPDFVersion = (pdfMode == .vector || pdfMode == .resident) ? 0 : PDFRasterCache.shared.version(page: page, package: package)
        if self.package != package || self.token != token || self.page?.hasSamePaperContent(as: page) != true || self.bounds != bounds || self.scale != limitedScale || self.hiddenIDs != hiddenIDs || self.hiddenTextID != hiddenTextID || self.pdfVersion != nextPDFVersion || self.pdfMode != pdfMode {
            self.package = package; self.token = token; self.page = page; self.bounds = bounds; self.scale = limitedScale
            self.hiddenIDs = hiddenIDs; self.hiddenTextID = hiddenTextID; builds += 1
            self.pdfVersion = nextPDFVersion; self.pdfMode = pdfMode
            let format = UIGraphicsImageRendererFormat(); format.scale = limitedScale
            var markers: [PKStroke] = [], ordinary: [PKStroke] = []
            for stroke in baseline.strokes where stroke.renderBounds.intersects(bounds) {
                if stroke.ink.inkType == .marker { markers.append(stroke) }
                else { ordinary.append(stroke) }
            }
            base = UIGraphicsImageRenderer(size: bounds.size, format: format).image { renderer in
                let target = renderer.cgContext; target.translateBy(x: -bounds.minX, y: -bounds.minY)
                PageRenderer.draw(page, package: package, in: target, hidingTextID: hiddenTextID, hidingObjectIDs: hiddenIDs, pdfMode: pdfMode)
                if !markers.isEmpty {
                    LegibleInkRenderer.draw(PKDrawing(strokes: markers), in: target, bounds: bounds, scale: limitedScale)
                }
            }
            pens = ordinary.isEmpty ? nil : PaperInk.image(PKDrawing(strokes: ordinary), from: bounds, scale: limitedScale)
        }
        base?.draw(in: bounds)
    }
}
