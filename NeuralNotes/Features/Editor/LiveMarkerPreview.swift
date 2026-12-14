import UIKit
import PencilKit
import NeuralNotesCore

@MainActor
final class LiveMarkerPreview: UIView {
    private weak var host: CanvasHost?
    private let page: PageSnapshot, baseline: PKDrawing, color: UIColor, token = UUID()
    private let composition = MarkerCompositionCache()
    private var footprint = CGPath(rect: .zero, transform: nil)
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
    func update(path: CGPath) {
        guard let host, host.model?.page?.id == page.id else { isHidden = true; return }
        let visible = host.surface.frame.intersection(host.bounds)
        guard !visible.isNull, !visible.isEmpty else { isHidden = true; return }
        let z = max(0.05, host.canvas.zoomScale)
        let at = CGPoint(x: (visible.minX - host.surface.frame.minX) / z, y: (visible.minY - host.surface.frame.minY) / z)
        let moved = frame != visible || z != zoom || at != origin || isHidden
        let damage = footprint.boundingBoxOfPath.union(path.boundingBoxOfPath)
        footprint = path; isHidden = path.isEmpty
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
