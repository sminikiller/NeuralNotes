import SwiftUI
import NeuralNotesCore
import PencilKit

/// Page colors are physical colors on white paper. PencilKit otherwise adapts
/// ink to the inherited interface appearance, independently of our paper view.
@MainActor
enum PaperInk {
    private static let traits = UITraitCollection(userInterfaceStyle: .light)

    static func configure(_ canvas: PKCanvasView) {
        canvas.overrideUserInterfaceStyle = .light
        // In continuous mode the top inset includes every preceding sheet.
        // A system top-edge tap must not move this canvas away from its owner.
        canvas.scrollsToTop = false
    }

    static func configureNavigation(_ canvas: PKCanvasView, fingerDrawing: Bool) {
        // Explicitly exclude Pencil from scrolling. It belongs to PencilKit's
        // drawing recognizer; finger drawing reserves two fingers for panning.
        let scrollingTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue),
                              NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        canvas.panGestureRecognizer.allowedTouchTypes = scrollingTypes
        canvas.panGestureRecognizer.minimumNumberOfTouches = fingerDrawing ? 2 : 1
        let host = canvas.superview as? CanvasHost
        let locked = host?.drawingAssistant?.locksPageNavigation == true || host?.diagramHandles?.isInteracting == true || host?.shapeHandles?.isInteracting == true
        canvas.panGestureRecognizer.isEnabled = !locked
        canvas.pinchGestureRecognizer?.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    }

    static func color(_ value: Color) -> UIColor {
        UIColor(cgColor: UIColor(value).resolvedColor(with: traits).cgColor)
    }

    static func image(_ drawing: PKDrawing, from rect: CGRect, scale: CGFloat) -> UIImage {
        var rendered = UIImage()
        traits.performAsCurrent { rendered = drawing.image(from: rect, scale: scale) }
        return rendered
    }

    /// Bake a subtle edge into the transparent drag image once, at gesture start.
    static func selectionPreview(_ drawing: PKDrawing, from rect: CGRect, scale: CGFloat) -> UIImage {
        let ink = image(drawing, from: rect, scale: scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { output in
            output.cgContext.setShadow(offset: .zero, blur: 3 / scale,
                color: UIColor(white: 0.32, alpha: 0.95).cgColor)
            ink.draw(in: CGRect(origin: .zero, size: rect.size))
        }
    }
}

/// One immutable lifted selection and a stationary patch over its source.
/// The editable PKDrawing is untouched until the gesture commits, including
/// when the selected strokes overlap unselected ones or a photograph.
@MainActor
final class InkMotionPreview {
    private weak var host: CanvasHost?
    private let lifted = CALayer(), patch = CALayer()
    private let hidden: Set<UUID>
    private let center: CGPoint
    private let layered: Bool
    init?(host: CanvasHost, model: EditorViewModel, box: CGRect, ids: Set<UUID>) {
        guard let page = model.page, page.id == host.surface.page.id, !box.isEmpty, !box.isNull else { return nil }
        let indices = model.selectedStrokeIndices
        var selected: [PKStroke] = [], remaining: [PKStroke] = []
        for (index, stroke) in host.canvas.drawing.strokes.enumerated() {
            if indices?.contains(index) == false { remaining.append(stroke) } else { selected.append(stroke) }
        }
        guard !selected.isEmpty else { return nil }
        self.host = host
        center = CGPoint(x: box.midX, y: box.midY)
        layered = page.layers != nil
        hidden = ids.subtracting(host.surface.interactionHiddenObjectIDs)
        let package = host.surface.package
        let liftedInk = PKDrawing(strokes: selected)
        let display = box.insetBy(dx: -10, dy: -10)
        let format = UIGraphicsImageRendererFormat()
        format.preferredRange = .standard
        let density = host.canvas.zoomScale * max(1, host.traitCollection.displayScale)
        func resolution(_ rect: CGRect) -> CGFloat {
            min(density, sqrt(1_500_000 / max(1, rect.width * rect.height)), 4096 / max(rect.width, rect.height))
        }
        format.scale = resolution(display)
        let image = UIGraphicsImageRenderer(size: display.size, format: format).image { renderer in
            let context = renderer.cgContext
            context.translateBy(x: -display.minX, y: -display.minY)
            if !ids.isEmpty { PageRenderer.drawSelected(ids, foreground: false, page: page, package: package, in: context, displayOnly: true) }
            context.saveGState()
            context.setShadow(offset: .zero, blur: 2 / format.scale, color: UIColor(white: 0.3, alpha: 0.8).cgColor)
            LegibleInkRenderer.draw(liftedInk, in: context, bounds: display, scale: format.scale)
            context.restoreGState()
            if !ids.isEmpty { PageRenderer.drawSelected(ids, foreground: true, page: page, package: package, in: context, displayOnly: true) }
        }
        lifted.contents = image.cgImage
        lifted.frame = host.surface.convert(display, to: host)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        host.surface.interactionHiddenObjectIDs.formUnion(hidden)
        let stationary = PKDrawing(strokes: remaining)
        if layered {
            host.layeredScene.showRecognitionBaseline(stationary)
        } else {
            let visible = host.surface.convert(host.bounds, from: host).intersection(host.surface.bounds)
            let area = liftedInk.bounds.insetBy(dx: -4, dy: -4).intersection(visible)
            if !area.isNull, !area.isEmpty {
                format.scale = resolution(area)
                let background = UIGraphicsImageRenderer(size: area.size, format: format).image { renderer in
                    let context = renderer.cgContext
                    context.translateBy(x: -area.minX, y: -area.minY)
                    PageRenderer.draw(page, package: package, in: context, hidingTextID: host.surface.hiddenTextID,
                        hidingObjectIDs: host.surface.allHiddenObjectIDs, pdfMode: .interactive)
                    LegibleInkRenderer.draw(stationary, in: context, bounds: area, scale: format.scale)
                }
                patch.contents = background.cgImage
                patch.frame = host.surface.convert(area, to: host)
                host.layer.insertSublayer(patch, below: host.foregroundObjects.layer)
            }
        }
        if !hidden.isEmpty { host.paperDetail.update(from: host); host.foregroundObjects.update(host) }
        host.layer.insertSublayer(lifted, above: host.layeredScene.layer)
        CATransaction.commit()
    }

    func apply(_ transform: CGAffineTransform) {
        guard let host else { return }
        let at = host.surface.convert(center.applying(transform), to: host)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        lifted.position = at
        lifted.setAffineTransform(.init(a: transform.a, b: transform.b, c: transform.c, d: transform.d, tx: 0, ty: 0))
        CATransaction.commit()
    }

    func remove() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        lifted.removeFromSuperlayer(); patch.removeFromSuperlayer()
        guard let host else { return }
        self.host = nil
        if layered { host.layeredScene.showRecognitionBaseline(nil) }
        if !hidden.isEmpty {
            host.surface.interactionHiddenObjectIDs.subtract(hidden)
            host.paperDetail.update(from: host); host.foregroundObjects.update(host)
        }
    }
}
