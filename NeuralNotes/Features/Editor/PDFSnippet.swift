import UIKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers
import NeuralNotesCore

struct PDFSnippetRequest: Sendable {
    let url: URL
    let index: Int
    let bounds: CGRect
    let pageSize: CGSize
    enum Source: Sendable {
        case file
        case visible(PDFSnippetPixels?)
    }
    var source: Source = .file

    /// Convert PDFKit's page coordinates using the same crop/rotation transform
    /// as the notebook renderer. The region remains confined to the starting page.
    static func make(url: URL, index: Int, page: CGPDFPage, selection: CGRect) -> Self? {
        let crop = page.getBoxRect(.cropBox)
        let sideways = abs(page.rotationAngle) % 180 == 90
        let size = sideways ? CGSize(width: crop.height, height: crop.width) : crop.size
        guard index >= 0, size.width > 0, size.height > 0 else { return nil }
        let full = CGRect(origin: .zero, size: size)
        let transform = page.getDrawingTransform(.cropBox, rect: full, rotate: 0, preserveAspectRatio: true)
            .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height))
        let box = selection.standardized.applying(transform).intersection(full)
        guard !box.isNull, box.width >= 3, box.height >= 3,
              box.minX.isFinite, box.minY.isFinite, box.maxX.isFinite, box.maxY.isFinite else { return nil }
        return Self(url: url, index: index, bounds: box, pageSize: size)
    }
}

/// The interactive reader supplies the pixels already displayed by PDFKit.
/// A file request is only needed when there is no visible reader (e.g. export).
/// The immutable bitmap can be shared with the PNG encoder and the display cache.
struct PDFSnippetPixels: @unchecked Sendable {
    let image: CGImage

    static func scale(for size: CGSize, preferred: CGFloat) -> CGFloat? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              preferred.isFinite, preferred > 0 else { return nil }
        let scale = min(preferred, 2048 / max(size.width, size.height),
                        sqrt(2_000_000 / (size.width * size.height)))
        return scale.isFinite && scale > 0 ? scale : nil
    }

    @MainActor static func capture(_ rect: CGRect, in viewport: UIScrollView) -> Self? {
        let bounds = viewport.bounds
        guard viewport.window != nil, !rect.isEmpty, !rect.isNull,
              bounds.insetBy(dx: -0.5, dy: -0.5).contains(rect),
              let scale = scale(for: rect.size, preferred: viewport.traitCollection.displayScale) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        format.preferredRange = .standard
        var complete = false
        // Capture just the scroll viewport. The document view can be thousands
        // of pages tall, and the selection border is its sibling, outside it.
        let result = UIGraphicsImageRenderer(size: rect.size, format: format).image { output in
            output.cgContext.setFillColor(UIColor.white.cgColor)
            output.cgContext.fill(CGRect(origin: .zero, size: rect.size))
            output.cgContext.translateBy(x: -rect.minX, y: -rect.minY)
            complete = viewport.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        guard complete, let image = result.cgImage else { return nil }
        return Self(image: image)
    }
}

enum PDFSnippetError: LocalizedError {
    case unavailable
    var errorDescription: String? {
        "Il ritaglio non è ancora visibile per intero. Attendi che la pagina sia caricata e riprova."
    }
}

actor PDFSnippetRenderer {
    static let shared = PDFSnippetRenderer()
    struct Prepared: Sendable {
        let pixels: PDFSnippetPixels
        let png: Data
    }

    func render(_ request: PDFSnippetRequest) throws -> Data {
        try prepare(request).png
    }

    func prepare(_ request: PDFSnippetRequest) throws -> Prepared {
        try Task.checkCancellation()
        return try autoreleasepool {
            let pixels: PDFSnippetPixels
            switch request.source {
            case .visible(let captured):
                // Never fall back to decoding a second copy of a heavy document.
                guard let captured else { throw PDFSnippetError.unavailable }
                pixels = captured
            case .file:
                pixels = try renderFile(request)
            }
            try Task.checkCancellation()
            let data = NSMutableData()
            guard let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw PDFImportFailure.unreadable }
            CGImageDestinationAddImage(output, pixels.image, nil)
            guard CGImageDestinationFinalize(output) else { throw PDFImportFailure.unreadable }
            try Task.checkCancellation()
            return Prepared(pixels: pixels, png: data as Data)
        }
    }

    private func renderFile(_ request: PDFSnippetRequest) throws -> PDFSnippetPixels {
        let access = request.url.startAccessingSecurityScopedResource()
        defer { if access { request.url.stopAccessingSecurityScopedResource() } }
        let full = CGRect(origin: .zero, size: request.pageSize)
        let box = request.bounds.intersection(full)
        guard !box.isNull, box.width >= 3, box.height >= 3,
              let scale = PDFSnippetPixels.scale(for: box.size, preferred: 2),
              let pdf = CGPDFDocument(request.url as CFURL), pdf.isUnlocked,
              request.index >= 0, request.index < pdf.numberOfPages,
              let page = pdf.page(at: request.index + 1) else { throw PDFImportFailure.unreadable }
        let width = max(1, Int(ceil(box.width * scale))), height = max(1, Int(ceil(box.height * scale)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CocoaError(.fileReadTooLarge) }
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.translateBy(x: 0, y: full.height); context.scaleBy(x: 1, y: -1)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: full, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { throw PDFImportFailure.unreadable }
        return PDFSnippetPixels(image: image)
    }
}

@MainActor
final class PDFSnippetOverlay: UIView {
    weak var pdfView: ConceptPDFView?
    private var startOnPage = CGPoint.zero
    private var sourcePage: PDFPage?
    private let border = CAShapeLayer()
    init(pdfView: ConceptPDFView) {
        self.pdfView = pdfView
        super.init(frame: .zero)
        isOpaque = false; backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityLabel = "Seleziona un ritaglio del PDF"
        accessibilityHint = "Trascina dal primo all'ultimo angolo della zona da inserire nel foglio."
        accessibilityIdentifier = "studyPDFCropOverlay"
        border.fillColor = UIColor.systemTeal.withAlphaComponent(0.16).cgColor
        border.strokeColor = UIColor.systemTeal.cgColor; border.lineWidth = 2
        layer.addSublayer(border)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(nnSnippetDrag(_:)))
        pan.maximumNumberOfTouches = 1; addGestureRecognizer(pan)
    }
    required init?(coder: NSCoder) { nil }
    func reset() { sourcePage = nil; border.path = nil }
    @objc private func nnSnippetDrag(_ gesture: UIPanGestureRecognizer) {
        guard let pdfView else { return }
        let point = gesture.location(in: pdfView)
        switch gesture.state {
        case .began:
            // A pan is recognized after the finger has already moved.
            let translation = gesture.translation(in: pdfView)
            begin(at: CGPoint(x: point.x - translation.x, y: point.y - translation.y))
            update(to: point)
        case .changed: update(to: point)
        case .ended: update(to: point, finish: true)
        default: reset()
        }
    }

    func begin(at point: CGPoint) {
        reset()
        guard let pdfView, let page = pdfView.page(for: point, nearest: false) else { return }
        sourcePage = page
        startOnPage = pdfView.convert(point, to: page)
    }

    @discardableResult
    func update(to point: CGPoint, finish: Bool = false) -> CGRect? {
        defer { if finish { reset() } }
        guard let pdfView, let sourcePage, let reference = sourcePage.pageRef,
              let document = pdfView.document, document === sourcePage.document else { reset(); return nil }
        // Keep the first corner in page space when the pane changes size.
        // Draw exactly the portion that can be imported, even across a page break.
        let endPoint = CGPoint(x: min(pdfView.bounds.maxX, max(pdfView.bounds.minX, point.x)),
                               y: min(pdfView.bounds.maxY, max(pdfView.bounds.minY, point.y)))
        let end = pdfView.convert(endPoint, to: sourcePage)
        let rect = CGRect(origin: startOnPage, size: CGSize(width: end.x - startOnPage.x, height: end.y - startOnPage.y))
            .standardized.intersection(reference.getBoxRect(.cropBox))
        guard !rect.isEmpty else { border.path = nil; return nil }
        let preview = pdfView.convert(rect, from: sourcePage)
        border.path = UIBezierPath(rect: convert(preview, from: pdfView)).cgPath
        guard finish, preview.width >= 8, preview.height >= 8, let url = pdfView.snippetURL else { return preview }
        let index = document.index(for: sourcePage)
        guard index != NSNotFound, var request = PDFSnippetRequest.make(url: url, index: index,
            page: reference, selection: rect) else { return preview }
        pdfView.snippetMode = false
        let pixels = StudySlideScrollPosition.scrollView(in: pdfView).flatMap { viewport in
            PDFSnippetPixels.capture(viewport.convert(preview, from: pdfView), in: viewport)
        }
        request.source = .visible(pixels)
        pdfView.onSnippet?(request)
        return preview
    }
}

@MainActor
extension EditorViewModel {
    func insertPDFSnippet(_ request: PDFSnippetRequest) async throws {
        guard let destination = page?.id, readyForExcerpt else { throw CocoaError(.userCancelled) }
        try Task.checkCancellation()
        // Stop an idle indexing/backup pass before queuing the image write on
        // the same workspace actor. A successful save schedules it again.
        cancelMaintenance()
        defer { if hasLease && !dirty && !saving { scheduleMaintenance() } }
        endTextEdit()
        let owner = drawingLayerID
        let prepared = try await PDFSnippetRenderer.shared.prepare(request)
        try Task.checkCancellation()
        guard page?.id == destination, drawingLayerID == owner, readyForExcerpt, editingTextID == nil else {
            throw CocoaError(.userCancelled)
        }
        // The renderer already produced an upright, bounded PNG. Importing it
        // as a camera photo would decode and encode those same pixels again.
        let file = try await workspace.storeImage(prepared.png)
        try Task.checkCancellation()
        guard let current = page, current.id == destination, drawingLayerID == owner, readyForExcerpt, editingTextID == nil else {
            throw CocoaError(.userCancelled)
        }
        let area = excerptArea(on: current)
        let box = request.bounds.intersection(CGRect(origin: .zero, size: request.pageSize))
        let scale = min(2, min(520, area.width * 0.94) / box.width, area.height * 0.94 / box.height)
        let size = CGSize(width: box.width * scale, height: box.height * scale)
        let origin = excerptOrigin(size, in: area, on: current)
        var element = ImageElement(file: file, width: size.width, height: size.height)
        element.x = origin.x; element.y = origin.y
        DocumentRenderCache.shared.primeSnippet(prepared.pixels.image, at: workspace.package.appendingPathComponent(file))
        chooseTool(.objects)
        addImage(element)
    }

    @discardableResult
    func insertPDFExcerpt(_ excerpt: TextElement) -> Bool {
        guard readyForExcerpt, !excerpt.text.isEmpty else { return false }
        endTextEdit()
        guard let current = page else { return false }
        let area = excerptArea(on: current)
        var element = excerpt
        element.width = min(480, area.width)
        element.y = 0
        let size = RichText.bounds(element, pageHeight: current.height).size
        let origin = excerptOrigin(size, in: area, on: current)
        element.x = origin.x; element.y = max(0, min(origin.y, current.height - size.height))
        mutatePage("Inserisci estratto PDF") { $0.texts.append(element) }
        chooseTool(.objects)
        selectedObjectID = element.id
        return true
    }

    private var readyForExcerpt: Bool {
        hasLease && canEditActiveLayer && !loading && !navigating && !hasActiveStroke && handwriting == nil
    }

    private func excerptArea(on page: PageSnapshot) -> CGRect {
        var area = CGRect(x: 0, y: 0, width: page.width, height: page.height)
        if let host = pagePresenter as? CanvasHost, host.surface.page.id == page.id {
            let visible = host.surface.convert(host.bounds, from: host).intersection(area)
            if !visible.isEmpty { area = visible }
        }
        return area.insetBy(dx: min(24, area.width * 0.06), dy: min(48, area.height * 0.10))
    }

    // Keep repeated snippets apart without inspecting every stroke or changing
    // the zoom. Use the least obstructed position if the view is already full.
    private func excerptOrigin(_ size: CGSize, in area: CGRect, on page: PageSnapshot) -> CGPoint {
        var frames: [CGRect] = []
        for image in page.images {
            let frame = CGRect(x: image.x, y: image.y, width: image.width, height: image.height)
            if frame.intersects(area) { frames.append(frame) }
        }
        // Layout is only a placement hint. Avoid decoding megabytes of rich
        // text on the main thread just to find a free position for a picture.
        var textBudget = 128 * 1024
        for text in page.texts where text.y < area.maxY && text.x < area.maxX && text.x + text.width > area.minX {
            let cost = max(2048, text.rtf?.count ?? text.text.utf8.count)
            if cost <= textBudget {
                textBudget -= cost
                frames.append(RichText.bounds(text, pageHeight: page.height))
            } else {
                frames.append(CGRect(x: text.x, y: text.y, width: text.width, height: area.maxY - text.y))
            }
        }
        let dx = max(0, area.width - size.width), dy = max(0, area.height - size.height)
        var best = area.origin, minimum = CGFloat.infinity
        for y in [CGFloat(0.5), 1, 0, 0.75, 0.25] {
            for x in [CGFloat(0.5), 0, 1] {
                let origin = CGPoint(x: area.minX + x * dx, y: area.minY + y * dy)
                let frame = CGRect(origin: origin, size: size).insetBy(dx: -4, dy: -4)
                var overlap: CGFloat = 0
                for obstacle in frames where frame.intersects(obstacle) {
                    let part = frame.intersection(obstacle)
                    overlap += part.width * part.height
                }
                if overlap == 0 { return origin }
                if overlap < minimum { best = origin; minimum = overlap }
            }
        }
        return best
    }
}
