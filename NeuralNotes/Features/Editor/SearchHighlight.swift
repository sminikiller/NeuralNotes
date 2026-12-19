import UIKit
import NeuralNotesCore

struct SearchFocusRequest: Equatable {
    let pageID: UUID
    let query: String
    var kind: SearchContentKind? = nil
    // Reopening the same hit after panning is an explicit new jump.
    let id = UUID()
}

@MainActor
extension RichText {
    static func matchingRects(_ query: String, in text: TextElement, pageHeight: Double) -> [CGRect] {
        guard !query.isEmpty else { return [] }
        if text.lensNote?.isCollapsed == true {
            return text.text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) == nil ? [] : [bounds(text, pageHeight: pageHeight)]
        }
        let value = attributed(text), storage = NSTextStorage(attributedString: value), layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: text.width, height: max(1, pageHeight - text.y)))
        container.lineFragmentPadding = 0; storage.addLayoutManager(layout); layout.addTextContainer(container); layout.ensureLayout(for: container)
        let string = value.string as NSString
        var start = 0, boxes: [CGRect] = []
        while start < string.length, boxes.count < 80 {
            let range = string.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: start, length: string.length - start))
            guard range.location != NSNotFound, range.length > 0 else { break }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { box, _ in
                boxes.append(box.offsetBy(dx: text.x, dy: text.y).applying(rotation(text, pageHeight: pageHeight)))
            }
            start = range.location + range.length
        }
        return boxes
    }
}

@MainActor
final class SearchHighlightOverlay: UIView {
    private let highlights = CAShapeLayer()
    private struct Key: Equatable {
        let requestID: UUID
        let revision: Int
    }
    private var generation: Key?
    private var centeredRequest: UUID?
    private(set) var highlightedRects: [CGRect] = []
    var isResolving: Bool { job != nil }
    private var job: Task<Void, Never>?
    init() {
        super.init(frame: .zero); isUserInteractionEnabled = false; backgroundColor = .clear; isOpaque = false; isHidden = true
        highlights.fillColor = UIColor.systemYellow.withAlphaComponent(0.3).cgColor
        highlights.strokeColor = UIColor.systemOrange.withAlphaComponent(0.7).cgColor; highlights.lineWidth = 1
        layer.addSublayer(highlights); accessibilityIdentifier = "searchPageHighlight"
    }
    required init?(coder: NSCoder) { nil }
    func resetForPageChange() {
        job?.cancel(); job = nil; generation = nil; centeredRequest = nil
        highlightedRects = []; highlights.path = nil; isHidden = true
    }

    func update(_ host: CanvasHost) {
        guard let model = host.model, let request = model.searchFocus, let page = model.page,
              page.id == request.pageID, host.surface.page.id == page.id else {
            if generation != nil { resetForPageChange() }
            return
        }
        guard host.searchViewportReady, !host.bounds.isEmpty, !host.surface.bounds.isEmpty else { return }
        bounds = host.surface.bounds; transform = host.surface.transform; center = host.surface.center
        let key = Key(requestID: request.id, revision: page.revision)
        guard generation != key, !model.loading, !model.navigating else { return }
        job?.cancel(); job = nil; generation = key
        highlightedRects = []; highlights.path = nil; isHidden = true

        // Never use an unrelated typed box to position a PDF or OCR hit.
        if request.kind != .pdf && request.kind != .handwriting {
            let rects = typedRects(request.query, on: page)
            if request.kind == .text || !rects.isEmpty {
                show(rects, host: host, key: key)
                return
            }
        }

        let initialOffset = host.canvas.contentOffset, initialZoom = host.canvas.zoomScale
        job = Task { [weak self, weak host] in
            guard let self, let host else { return }
            defer { if !Task.isCancelled, self.generation == key { self.job = nil } }
            do {
                try Task.checkCancellation()
                var rects: [CGRect] = []
                if request.kind != .handwriting, let file = page.pdfFile, let index = page.pdfIndex,
                   let url = try? await model.workspace.url(file) {
                    rects = (try? await PDFTextReader.shared.matches(request.query, url: url, index: index,
                        pageWidth: page.width, pageHeight: page.height)) ?? []
                }
                try Task.checkCancellation()
                guard self.generation == key, model.searchFocus == request,
                      model.page?.id == page.id, model.page?.revision == page.revision else { return }
                if rects.isEmpty {
                    rects = try await self.visualRects(request.query, page: page, model: model)
                }
                try Task.checkCancellation()
                guard self.generation == key, model.searchFocus == request,
                      model.page?.id == page.id, model.page?.revision == page.revision else { return }
                // A slow scan may finish after the reader has moved elsewhere.
                if host.canvas.isDragging || host.canvas.isZooming || host.canvas.isDecelerating ||
                    host.canvas.contentOffset != initialOffset || host.canvas.zoomScale != initialZoom {
                    self.centeredRequest = key.requestID
                }
                self.show(rects, host: host, key: key)
            } catch { /* Highlights are derived. Leave the saved page intact. */ }
        }
    }

    private func typedRects(_ query: String, on page: PageSnapshot) -> [CGRect] {
        let visible = Set(PageLayers.ordered(in: page).filter { $0.isVisible && ($0.opacity ?? 1) > 0 }.map(\.id))
        var boxes: [CGRect] = []
        for text in page.texts where visible.contains(text.layerID ?? page.id) && text.text.localizedStandardContains(query) {
            boxes += RichText.matchingRects(query, in: text, pageHeight: page.height)
        }
        var labels: [DiagramLabelLayout] = []
        for shape in page.shapes ?? [] where visible.contains(shape.layerID ?? page.id) {
            if let label = DiagramLabels.shape(shape, page: page) { labels.append(label) }
        }
        if page.connectors?.isEmpty == false {
            let objects = DiagramObjects.make(page)
            for connector in page.connectors ?? [] where visible.contains(connector.layerID ?? page.id) {
                if let label = DiagramLabels.connector(connector, objects: objects, page: page) { labels.append(label) }
            }
        }
        for label in labels where label.text.text.localizedStandardContains(query) {
            let rects = RichText.matchingRects(query, in: label.text, pageHeight: max(page.height, label.box.maxY))
            for rect in rects {
                let clipped = rect.intersection(label.box)
                if !clipped.isNull, !clipped.isEmpty { boxes.append(clipped.applying(label.transform)) }
            }
        }
        return boxes
    }

    private func visualRects(_ query: String, page: PageSnapshot, model: EditorViewModel) async throws -> [CGRect] {
        var visual = page
        visual.texts = []; visual.tapes = []; visual.shapes = []; visual.connectors = []
        let image = try await DocumentServices.compositeImage(page: visual, drawing: model.canvas.drawing,
            drawingLayerID: model.activeLayerID, workspace: model.workspace, maxDimension: 2000, layers: .visible)
        try Task.checkCancellation()
        guard let bitmap = image.cgImage else { return [] }
        let words = try await VisionOCRService().words(bitmap: OCRBitmap(image: bitmap))
        try Task.checkCancellation()
        let scale = CGAffineTransform(scaleX: page.width, y: page.height)
        return PageWords.matches(query, in: words).prefix(80).flatMap { match in
            PageWords.lineRects(match, in: words).map { $0.applying(scale) }
        }
    }

    private func show(_ boxes: [CGRect], host: CanvasHost, key: Key) {
        highlightedRects = boxes.filter { !$0.isNull && !$0.isEmpty && !$0.isInfinite }
        let path = UIBezierPath()
        for box in highlightedRects {
            path.append(UIBezierPath(roundedRect: box.insetBy(dx: -2, dy: -2), cornerRadius: 3))
        }
        highlights.path = path.cgPath; isHidden = highlightedRects.isEmpty
        guard centeredRequest != key.requestID, let first = highlightedRects.first else { return }
        centeredRequest = key.requestID
        host.centerWritingArea(CGPoint(x: first.midX, y: first.midY))
    }
}
