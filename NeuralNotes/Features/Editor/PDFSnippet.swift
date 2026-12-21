import UIKit
import OSLog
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
    // Static milestones only. No document paths, content or notebook identifiers.
    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "NeuralNotes", category: "PDFSnippet")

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
        log.notice("Capturing visible region")
        let result = UIGraphicsImageRenderer(size: rect.size, format: format).image { output in
            output.cgContext.setFillColor(UIColor.white.cgColor)
            output.cgContext.fill(CGRect(origin: .zero, size: rect.size))
            output.cgContext.translateBy(x: -rect.minX, y: -rect.minY)
            complete = viewport.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        guard complete, let image = result.cgImage else { return nil }
        log.notice("Viewport captured")
        return Self(image: image)
    }
}

enum PDFSnippetError: LocalizedError {
    case unavailable, encoding
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Il ritaglio non è ancora visibile per intero. Attendi che la pagina sia caricata e riprova."
        case .encoding: return "Non è stato possibile salvare l’immagine. Controlla lo spazio disponibile e riprova."
        }
    }
}

actor PDFSnippetRenderer {
    static let shared = PDFSnippetRenderer()
    private func pixels(for request: PDFSnippetRequest) throws -> PDFSnippetPixels {
        try Task.checkCancellation()
        switch request.source {
        case .visible(let captured):
            // Never reopen a large PDF or PowerPoint for an interactive crop.
            guard let captured else { throw PDFSnippetError.unavailable }
            return captured
        case .file:
            return try renderFile(request)
        }
    }

    private func write(_ pixels: PDFSnippetPixels, to output: CGImageDestination?) throws {
        try Task.checkCancellation()
        guard let output else { throw PDFSnippetError.encoding }
        CGImageDestinationAddImage(output, pixels.image, nil)
        guard CGImageDestinationFinalize(output) else { throw PDFSnippetError.encoding }
        try Task.checkCancellation()
    }

    func render(_ request: PDFSnippetRequest) throws -> Data {
        try autoreleasepool {
            let pixels = try self.pixels(for: request)
            let data = NSMutableData()
            try write(pixels, to: CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
            return data as Data
        }
    }

    struct Staged: Sendable {
        let pixels: PDFSnippetPixels
        let file: String
        let directory: URL
        let historyBytes: Int
        var temporaryURL: URL { directory.appendingPathComponent("snippet.png") }
        func discard() { try? FileManager.default.removeItem(at: directory) }

        /// Only a same-volume rename after the editor has checked its lease,
        /// page and layer. No partially encoded file is visible to a backup.
        func install(in package: URL) throws -> URL {
            let destination = try NativeArchive.fileURL(file, in: package)
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: temporaryURL, to: destination)
            return destination
        }
    }

    // A visible crop gets its own worker. Neither a file render nor a long
    // save/index pass on DocumentWorkspace can hold up the handoff to the page.
    func stage(_ request: PDFSnippetRequest, package: URL, page: PageSnapshot, cachedBytes: Int?) throws -> Staged {
        let pixels = try autoreleasepool { try self.pixels(for: request) }
        let file = "images/\(UUID()).png"
        let manager = FileManager.default
        let directory = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: package, create: true)
        do {
            // Write directly to disk. Don't hold a second copy of the encoded
            // PNG while sizing the undo entry for a large annotated page.
            let temporaryURL = directory.appendingPathComponent("snippet.png")
            try autoreleasepool {
                try write(pixels, to: CGImageDestinationCreateWithURL(temporaryURL as CFURL, UTType.png.identifier as CFString, 1, nil))
            }
            guard let bytes = try temporaryURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  bytes > 0, bytes <= 100 * 1024 * 1024 else { throw WorkspaceFailure.oversizedImport }
            PDFSnippetPixels.log.notice("Image staged")
            let cost = cachedBytes ?? EditorViewModel.encodedHistoryBytes(page)
            try Task.checkCancellation()
            return Staged(pixels: pixels, file: file, directory: directory, historyBytes: cost)
        } catch {
            try? manager.removeItem(at: directory)
            throw error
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
        guard readyForExcerpt else { throw CocoaError(.userCancelled) }
        try Task.checkCancellation()
        let box = request.bounds.intersection(CGRect(origin: .zero, size: request.pageSize))
        guard !box.isEmpty, box.width.isFinite, box.height.isFinite else { throw PDFSnippetError.unavailable }
        cancelMaintenance()
        defer { if hasLease && !dirty && !saving { scheduleMaintenance() } }
        endTextEdit()
        guard let snapshot = page else { throw CocoaError(.userCancelled) }
        let owner = drawingLayerID
        let renderer: PDFSnippetRenderer
        switch request.source {
        case .visible: renderer = PDFSnippetRenderer()
        case .file: renderer = .shared
        }
        let staged = try await renderer.stage(request, package: workspace.package, page: snapshot,
                                               cachedBytes: cachedHistoryBytes(for: snapshot))
        defer { staged.discard() }
        try Task.checkCancellation()
        guard let current = page, current.id == snapshot.id, drawingLayerID == owner, readyForExcerpt, editingTextID == nil else {
            throw CocoaError(.userCancelled)
        }
        PDFSnippetPixels.log.notice("Placing image")
        let area = excerptArea(on: current)
        let scale = min(2, min(520, area.width * 0.94) / box.width, area.height * 0.94 / box.height)
        let size = CGSize(width: box.width * scale, height: box.height * scale)
        let origin = excerptOrigin(size, in: area, on: current)
        var element = ImageElement(file: staged.file, width: size.width, height: size.height)
        element.x = origin.x; element.y = origin.y
        let installed = try staged.install(in: workspace.package)
        cacheHistoryBytes(staged.historyBytes, for: snapshot)
        DocumentRenderCache.shared.primeSnippet(staged.pixels.image, at: workspace.package.appendingPathComponent(staged.file))
        chooseTool(.objects)
        addImage(element)
        guard page?.images.contains(where: { $0.id == element.id }) == true else {
            try? FileManager.default.removeItem(at: installed)
            throw CocoaError(.userCancelled)
        }
        PDFSnippetPixels.log.notice("Image committed to page")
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

    func visiblePaperArea(on page: PageSnapshot) -> CGRect {
        var area = CGRect(x: 0, y: 0, width: page.width, height: page.height)
        if let host = pagePresenter as? CanvasHost, host.surface.page.id == page.id {
            let visible = host.surface.convert(host.bounds, from: host).intersection(area)
            if !visible.isEmpty { area = visible }
        }
        return area
    }

    private func excerptArea(on page: PageSnapshot) -> CGRect {
        let area = visiblePaperArea(on: page)
        return area.insetBy(dx: min(24, area.width * 0.06), dy: min(48, area.height * 0.10))
    }

    func excerptOrigin(_ size: CGSize, in area: CGRect, on page: PageSnapshot, near preferred: CGPoint? = nil) -> CGPoint {
        let visible = Set(PageLayers.ordered(in: page).filter { $0.isVisible && ($0.opacity ?? 1) > 0 }.map(\.id))
        var frames: [CGRect] = []
        func include(_ box: CGRect) {
            if !box.isEmpty && box.intersects(area) { frames.append(box) }
        }
        // Never reconstruct a drawing or open another layer to place a clip.
        // On dense pages use the aggregate ink bounds instead of walking paths.
        if let host = pagePresenter as? CanvasHost,
           let ink = host.markerReadability.placementFrames(pageID: page.id, generation: inkDisplayGeneration) {
            for box in ink { include(box) }
        } else {
            include(canvas.drawing.bounds)
        }
        for tape in page.tapes ?? [] where visible.contains(tape.layerID ?? page.id) {
            include(CGRect(x: tape.x, y: tape.y, width: tape.width, height: tape.height))
        }
        // Keep text measurement bounded. Reserve an RTF column without
        // decoding embedded attachments just to look for free space.
        var textBudget = 16 * 1024
        for text in page.texts where visible.contains(text.layerID ?? page.id) {
            let rotated = (text.rotation ?? 0) != 0
            guard rotated || (text.y < area.maxY && text.x < area.maxX && text.x + text.width > area.minX) else { continue }
            let cost = max(2048, text.text.utf8.count)
            if text.rtf == nil, cost <= textBudget {
                textBudget -= cost
                let box = RichText.bounds(text, pageHeight: page.height)
                include(rotated ? box.applying(RichText.rotation(text, pageHeight: page.height)) : box)
            } else if text.y < area.maxY {
                include(CGRect(x: text.x, y: text.y, width: text.width, height: area.maxY - text.y))
            }
        }
        for image in page.images where visible.contains(image.layerID ?? page.id) {
            include(image.selectionFrame)
        }
        return PagePlacement.origin(for: size, in: area, near: preferred, avoiding: frames)
    }
}
