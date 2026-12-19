import UIKit
import PencilKit
import NeuralNotesCore

@MainActor
final class LiveMarkerPreview: UIView {
    private weak var host: CanvasHost?
    private let page: PageSnapshot, baseline: PKDrawing, color: UIColor, token = UUID()
    private let composition = MarkerCompositionCache()
    private var boxes: [CGRect] = []
    private var centerline = CGMutablePath()
    private var strokeWidth: CGFloat = 0
    private var zoom: CGFloat = 1
    private var origin = CGPoint.zero
    init(host: CanvasHost, page: PageSnapshot, baseline: PKDrawing, color: UIColor, opacity: Double) {
        self.host = host; self.page = page; self.baseline = baseline; self.color = color.withAlphaComponent(opacity)
        super.init(frame: .zero)
        backgroundColor = .clear; isOpaque = false; isUserInteractionEnabled = false
        accessibilityIdentifier = "liveMarkerPreview"
        // Match committed ink: front objects, study tape and drawing guides
        // must remain above a live stroke as well as after the Pencil lifts.
        if page.layers != nil { host.insertSubview(self, aboveSubview: host.layeredScene) }
        else { host.insertSubview(self, belowSubview: host.foregroundObjects) }
        NotificationCenter.default.addObserver(self, selector: #selector(nnPDFMarkerPreviewReady(_:)), name: PDFRasterCache.didRender, object: nil)
    }
    required init?(coder: NSCoder) { nil }
    deinit { NotificationCenter.default.removeObserver(self) }
    @objc private func nnPDFMarkerPreviewReady(_ note: Notification) {
        guard let host, host.model?.page?.id == page.id else { return }
        if PDFRasterCache.affects(note, page: page, package: host.surface.package, previewOnly: true) {
            composition.clear(); setNeedsDisplay()
        }
    }
    // When the selection grows or shrinks in either direction, keep the
    // common run of words on screen. Retreating must also clear old pixels.
    static func damage(from old: [CGRect], to new: [CGRect]) -> CGRect {
        var prefix = 0, suffix = 0
        let limit = min(old.count, new.count)
        while prefix < limit && old[prefix] == new[prefix] { prefix += 1 }
        while suffix < limit - prefix && old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        var result = CGRect.null
        for rect in old.dropFirst(prefix).dropLast(suffix) { result = result.union(rect) }
        for rect in new.dropFirst(prefix).dropLast(suffix) { result = result.union(rect) }
        return result
    }

    func update(rectangles: [CGRect]) {
        let damage = Self.damage(from: boxes, to: rectangles)
        guard !damage.isNull else { return }
        boxes = rectangles
        invalidate(damage, empty: boxes.isEmpty)
    }

    func replaceLine(_ samples: [StrokeSample], width: Double) {
        append(samples.map { CGPoint(x: $0.x, y: $0.y) }, width: CGFloat(width), replacing: true)
    }

    // Coalesced touches can outnumber display frames. Only grow the centerline
    // here and compute its stroked outline when UIKit actually draws it.
    func append(_ samples: [CGPoint], width: CGFloat, replacing: Bool) {
        guard let first = samples.first else { return }
        var damage = CGRect.null
        if replacing {
            damage = centerline.boundingBoxOfPath
            centerline = CGMutablePath()
        }
        let starts = replacing || strokeWidth == 0
        strokeWidth = width
        if starts { centerline.move(to: first) }
        damage = damage.union(CGRect(origin: centerline.currentPoint, size: .zero))
        for point in samples.dropFirst(starts ? 1 : 0) {
            centerline.addLine(to: point)
            damage = damage.union(CGRect(origin: point, size: .zero))
        }
        invalidate(damage.insetBy(dx: -width / 2, dy: -width / 2), empty: false)
    }

    private func invalidate(_ damage: CGRect, empty: Bool) {
        guard let host, host.model?.page?.id == page.id else { isHidden = true; return }
        let visible = host.surface.frame.intersection(host.bounds)
        guard !visible.isNull, !visible.isEmpty else { isHidden = true; return }
        let z = max(0.05, host.canvas.zoomScale)
        let at = CGPoint(x: (visible.minX - host.surface.frame.minX) / z, y: (visible.minY - host.surface.frame.minY) / z)
        let moved = frame != visible || z != zoom || at != origin || isHidden
        isHidden = empty
        if moved {
            frame = visible; zoom = z; origin = at
            contentScaleFactor = min(host.window?.screen.scale ?? UIScreen.main.scale, sqrt(2_000_000 / max(1, visible.width * visible.height)))
            setNeedsDisplay()
        } else if !damage.isNull {
            let rect = CGRect(x: (damage.minX - at.x) * z, y: (damage.minY - at.y) * z,
                              width: damage.width * z, height: damage.height * z)
            setNeedsDisplay(rect.insetBy(dx: -2, dy: -2).integral)
        }
    }
    override func draw(_ rect: CGRect) {
        guard let host, let context = UIGraphicsGetCurrentContext() else { return }
        context.scaleBy(x: zoom, y: zoom); context.translateBy(x: -origin.x, y: -origin.y)
        let footprint: CGPath
        if strokeWidth > 0 {
            footprint = centerline.copy(strokingWithWidth: strokeWidth, lineCap: .round, lineJoin: .round, miterLimit: 10)
        } else {
            let path = CGMutablePath()
            let clip = context.boundingBoxOfClipPath.insetBy(dx: -2 / zoom, dy: -2 / zoom)
            for box in boxes where box.intersects(clip) { path.addRect(box) }
            footprint = path
        }
        guard !footprint.isEmpty else { return }
        context.addPath(footprint); context.clip()
        let visible = CGRect(origin: origin, size: CGSize(width: bounds.width / zoom, height: bounds.height / zoom))
        if page.layers != nil {
            host.layeredScene.drawScene(in: context, bounds: visible, drawing: baseline, marker: footprint, color: color, sourceToken: token)
            return
        }
        composition.drawLiveMarker(page: page, baseline: baseline, token: token, footprint: footprint,
            color: color, opacity: color.cgColor.alpha, package: host.surface.package, bounds: visible, scale: contentScaleFactor * zoom, in: context, pdfMode: .resident)
    }
}
