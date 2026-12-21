import UIKit
import NeuralNotesCore

@MainActor
enum ElementRendering {
    static func drawImage(_ element: ImageElement, package: URL, context: CGContext, displayOnly: Bool = false) {
        let rect = CGRect(x: element.x, y: element.y, width: element.width, height: element.height)
        context.saveGState()
        context.translateBy(x: rect.midX, y: rect.midY)
        let angle = (element.rotation ?? 0).truncatingRemainder(dividingBy: 360)
        context.rotate(by: CGFloat(angle) * .pi / 180)
        let sideways = abs(angle.truncatingRemainder(dividingBy: 180)) == 90
        let size = sideways ? CGSize(width: rect.height, height: rect.width) : rect.size
        defer { context.restoreGState() }
        let target = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
        guard target.intersects(context.boundingBoxOfClipPath) else { return }
        let url = package.appendingPathComponent(element.file)
        let edit = PhotoAdjustment(crop: element.crop ?? .full, perspective: element.perspective,
                                   quarterTurns: element.photoQuarterTurns ?? 0, enhanced: element.photoEnhanced ?? false)
        if displayOnly {
            let matrix = context.ctm
            let pixels = max(target.width * hypot(matrix.a, matrix.b), target.height * hypot(matrix.c, matrix.d))
            // A failed preview must not retry at full camera resolution.
            DocumentRenderCache.shared.displayImage(url, edit: edit, pixels: pixels)?.draw(in: target)
            return
        }
        DocumentRenderCache.shared.croppedImage(url, crop: edit.crop, perspective: edit.perspective,
            quarterTurns: edit.quarterTurns, enhanced: edit.enhanced)?.draw(in: target)
    }

    static func drawShape(_ shape: ShapeElement, context: CGContext, page: PageSnapshot? = nil) {
        ShapePathRendering.draw(shape, context: context)
        if let label = DiagramLabels.shape(shape, page: page) {
            context.saveGState()
            if !shape.kind.isOpen { context.addPath(ShapePathRendering.path(ShapeGeometry.path(for: shape))); context.clip() }
            DiagramLabels.draw(label, context: context); context.restoreGState()
        }
    }
}
