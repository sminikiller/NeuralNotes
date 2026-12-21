import UIKit
import CoreGraphics
import NeuralNotesCore

@MainActor
enum PageRenderer {
    static func draw(_ page: PageSnapshot, package: URL, in context: CGContext, hidingTextID: UUID? = nil, hidingObjectID: UUID? = nil, hidingObjectIDs: Set<UUID> = [], pdfMode: PDFRenderMode = .vector) {
        drawPaper(page, package: package, in: context, pdfMode: pdfMode)
        drawMarkups((page.pdfMarkups ?? []).filter { $0.wordHighlight != true }, in: context)
        let objects = ObjectLookup(page), above = Set(page.aboveInkObjects ?? [])
        for id in page.orderedObjectIDs where objects.shapes[id]?.rectangularMarker != true && !above.contains(id) && id != hidingObjectID && !hidingObjectIDs.contains(id) {
            drawObject(id, objects: objects, page: page, package: package, context: context, hidingTextID: hidingTextID, displayOnly: pdfMode != .vector)
        }
        // Photo/scanned words stay over their opaque image, under native pen.
        drawMarkups((page.pdfMarkups ?? []).filter { $0.wordHighlight == true }, in: context)
        for id in page.orderedObjectIDs where objects.shapes[id]?.rectangularMarker == true && !above.contains(id) && id != hidingObjectID && !hidingObjectIDs.contains(id) {
            drawObject(id, objects: objects, page: page, package: package, context: context, hidingTextID: hidingTextID, displayOnly: pdfMode != .vector)
        }
    }
    static func drawPaper(_ page: PageSnapshot, package: URL, in context: CGContext, pdfMode: PDFRenderMode = .vector) {
        let rect = CGRect(x: 0, y: 0, width: page.width, height: page.height)
        let appearance = page.appearance ?? PaperAppearance(spacing: page.paper == .ruled ? 32 : 24)
        let rgb = appearance.tone.rgb
        let paperColor = page.pdfFile == nil ? UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1) : UIColor.white
        context.setFillColor(paperColor.cgColor); context.fill(rect)
        if page.pdfFile != nil, page.pdfIndex != nil, pdfMode != .vector {
            PDFRasterCache.shared.draw(page: page, package: package, in: context, detailed: pdfMode != .preview, requestDetail: pdfMode == .interactive)
        } else if let file = page.pdfFile, let index = page.pdfIndex,
           let document = DocumentRenderCache.shared.pdf(package.appendingPathComponent(file)),
           index >= 0, index < document.numberOfPages,
           let pdf = document.page(at: index + 1) {
            context.saveGState()
            context.translateBy(x: 0, y: rect.height); context.scaleBy(x: 1, y: -1)
            context.concatenate(pdf.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(pdf); context.restoreGState()
        } else {
            context.setStrokeColor(UIColor(red: 0.65, green: 0.75, blue: 0.78, alpha: 0.5).cgColor)
            context.setFillColor(UIColor(red: 0.55, green: 0.65, blue: 0.68, alpha: 0.55).cgColor)
            context.setLineWidth(0.6)
            let step: CGFloat = CGFloat(appearance.spacing)
            PaperPatternRenderer.draw(page.paper, step: step, in: rect, context: context)
            if appearance.margin {
                context.setStrokeColor(UIColor.systemRed.withAlphaComponent(0.45).cgColor)
                context.move(to: CGPoint(x: 64, y: 0)); context.addLine(to: CGPoint(x: 64, y: rect.height)); context.strokePath()
            }
        }
    }
    static func drawMarkups(_ markups: [PDFMarkup], in context: CGContext) {
        guard !markups.isEmpty else { return }
        let clip = context.boundingBoxOfClipPath.insetBy(dx: -2, dy: -2)
        for markup in markups where markup.wordHighlight != true {
            let box = CGRect(x: markup.x, y: markup.y, width: markup.width, height: markup.height)
            guard clip.intersects(box) else { continue }
            context.saveGState(); context.setBlendMode(.multiply)
            if markup.kind == .highlight { context.setFillColor(UIColor.systemYellow.withAlphaComponent(0.35).cgColor); context.fill(box) }
            else { context.setStrokeColor(UIColor.systemRed.cgColor); context.setLineWidth(1); context.move(to: CGPoint(x: box.minX, y: box.maxY)); context.addLine(to: CGPoint(x: box.maxX, y: box.maxY)); context.strokePath() }
            context.restoreGState()
        }
        // Fill a combined path once per style: overlapping passes must not
        // stack opacity or produce darker seams between recognized words.
        var groups: [WordMarkStyle: [CGRect]] = [:], order: [WordMarkStyle] = []
        for mark in markups where mark.wordHighlight == true {
            let box = CGRect(x: mark.x, y: mark.y, width: mark.width, height: mark.height)
            guard clip.intersects(box) else { continue }
            let style = WordMarkStyle(color: mark.color ?? .yellow, opacity: mark.opacity ?? 0.25)
            if groups[style] == nil { order.append(style) }
            groups[style, default: []].append(box)
        }
        for style in order {
            context.saveGState(); context.setBlendMode(.multiply); context.setAlpha(style.opacity)
            context.setFillColor(UIColor(red: style.color.red, green: style.color.green, blue: style.color.blue, alpha: 1).cgColor)
            context.addRects(groups[style] ?? []); context.fillPath(); context.restoreGState()
        }
    }
    private struct WordMarkStyle: Hashable { let color: InkColor; let opacity: Double }
    /// One object alone, for the picture that follows the finger while it is dragged.
    static func drawSingle(_ id: UUID, page: PageSnapshot, package: URL, in context: CGContext) {
        drawObject(id, objects: ObjectLookup(page), page: page, package: package, context: context, hidingTextID: nil)
    }
    static func drawForeground(_ page: PageSnapshot, package: URL, in context: CGContext, hidingTextID: UUID? = nil, hidingObjectID: UUID? = nil, hidingObjectIDs: Set<UUID> = [], displayOnly: Bool = false) {
        let objects = ObjectLookup(page), above = Set(page.aboveInkObjects ?? [])
        for id in page.orderedObjectIDs where above.contains(id) && id != hidingObjectID && !hidingObjectIDs.contains(id) {
            drawObject(id, objects: objects, page: page, package: package, context: context, hidingTextID: hidingTextID, displayOnly: displayOnly)
        }
        drawTapes(page.tapes ?? [], in: context)
    }
    /// Draw selected objects with the original page's connector targets and
    /// paper tone, but without drawing its paper, PDF or other objects.
    static func drawSelected(_ ids: Set<UUID>, foreground: Bool, page: PageSnapshot, package: URL, in context: CGContext, displayOnly: Bool = false) {
        let objects = ObjectLookup(page), above = Set(page.aboveInkObjects ?? [])
        for id in page.orderedObjectIDs where ids.contains(id) && above.contains(id) == foreground && (foreground || objects.shapes[id]?.rectangularMarker != true) {
            drawObject(id, objects: objects, page: page, package: package, context: context, hidingTextID: nil, displayOnly: displayOnly)
        }
        if !foreground {
            for id in page.orderedObjectIDs where ids.contains(id) && !above.contains(id) && objects.shapes[id]?.rectangularMarker == true {
                drawObject(id, objects: objects, page: page, package: package, context: context, hidingTextID: nil, displayOnly: displayOnly)
            }
        }
        if foreground { drawTapes((page.tapes ?? []).filter { ids.contains($0.id) }, in: context) }
    }
    /// One owner's ordered content, with global connector geometry available.
    /// Paper/PDF are deliberately outside this operation and drawn just once.
    static func drawLayerContent(_ group: LayerRenderGroup, page: PageSnapshot, package: URL,
                                 in context: CGContext, hidingObjectIDs: Set<UUID> = [],
                                 hidingTextID: UUID? = nil, displayOnly: Bool = false, ink: (CGContext) -> Void) {
        drawLayerUnder(group, page: page, package: package, in: context, hidingObjectIDs: hidingObjectIDs, hidingTextID: hidingTextID, displayOnly: displayOnly)
        ink(context)
        drawLayerAbove(group, page: page, package: package, in: context, hidingObjectIDs: hidingObjectIDs, hidingTextID: hidingTextID, displayOnly: displayOnly)
    }
    static func drawLayerUnder(_ group: LayerRenderGroup, page: PageSnapshot, package: URL,
                               in context: CGContext, hidingObjectIDs: Set<UUID> = [], hidingTextID: UUID? = nil, displayOnly: Bool = false) {
        let objects = ObjectLookup(page)
        let ordinary = Set(group.ordinaryMarkupIDs), words = Set(group.wordMarkupIDs)
        drawMarkups((page.pdfMarkups ?? []).filter { ordinary.contains($0.id) }, in: context)
        func draw(_ ids: [UUID]) {
            for id in ids where !hidingObjectIDs.contains(id) {
                drawObject(id, objects: objects, page: page, package: package, context: context, hidingTextID: hidingTextID, displayOnly: displayOnly)
            }
        }
        draw(group.underObjectIDs)
        drawMarkups((page.pdfMarkups ?? []).filter { words.contains($0.id) }, in: context)
        draw(group.underMarkerIDs)
    }
    static func drawLayerAbove(_ group: LayerRenderGroup, page: PageSnapshot, package: URL,
                               in context: CGContext, hidingObjectIDs: Set<UUID> = [], hidingTextID: UUID? = nil, displayOnly: Bool = false) {
        let objects = ObjectLookup(page)
        for id in group.aboveObjectIDs where !hidingObjectIDs.contains(id) {
            drawObject(id, objects: objects, page: page, package: package, context: context, hidingTextID: hidingTextID, displayOnly: displayOnly)
        }
        let tapes = Set(group.tapeIDs).subtracting(hidingObjectIDs)
        drawTapes((page.tapes ?? []).filter { tapes.contains($0.id) }, in: context)
    }
    private static func drawTapes(_ tapes: [StudyTape], in context: CGContext) {
        for tape in tapes { StudyNoteRendering.drawTape(tape, context: context) }
    }

    @MainActor private struct ObjectLookup {
        let texts: [UUID: TextElement], images: [UUID: ImageElement], shapes: [UUID: ShapeElement]
        let connectors: [UUID: ConnectorElement], diagramObjects: [UUID: ConnectorObject]
        init(_ page: PageSnapshot) {
            texts = Dictionary(page.texts.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            images = Dictionary(page.images.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            shapes = Dictionary((page.shapes ?? []).map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            connectors = Dictionary((page.connectors ?? []).map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            diagramObjects = connectors.isEmpty ? [:] : DiagramObjects.make(page)
        }
    }
    private static func drawObject(_ id: UUID, objects: ObjectLookup, page: PageSnapshot, package: URL, context: CGContext, hidingTextID: UUID?, displayOnly: Bool = false) {
        if let image = objects.images[id] { ElementRendering.drawImage(image, package: package, context: context, displayOnly: displayOnly) }
        else if let shape = objects.shapes[id] { ElementRendering.drawShape(shape, context: context, page: page) }
        else if let connector = objects.connectors[id] { ConnectorRendering.draw(connector, objects: objects.diagramObjects, page: page, context: context) }
        else if let text = objects.texts[id] {
            if text.studyNote?.collapsed == true { StudyNoteRendering.drawBadge(text, context: context); return }
            if text.lensNote?.isCollapsed == true { drawLensBadge(text, context: context); return }
            let tone = page.appearance?.tone ?? .white
            let value = RichText.attributed(text, color: text.background != nil ? .black : tone == .slate && page.pdfFile == nil ? .white : .black)
            let box = RichText.bounds(text, pageHeight: page.height)
            context.saveGState(); context.translateBy(x: box.midX, y: box.midY)
            context.rotate(by: CGFloat((text.rotation ?? 0).truncatingRemainder(dividingBy: 360)) * .pi / 180)
            let local = CGRect(x: -box.width / 2, y: -box.height / 2, width: box.width, height: box.height)
            if let color = text.background {
                context.setFillColor(UIColor(red: color.red, green: color.green, blue: color.blue, alpha: 1).cgColor)
                context.addPath(UIBezierPath(roundedRect: local.insetBy(dx: -8, dy: -8), cornerRadius: 6).cgPath); context.fillPath()
            }
            if id != hidingTextID { LayerPDFText.draw(value, in: local, context: context) }
            context.restoreGState()
        }
    }
    /// A Lens note reduced to its icon: a small sticky square with 💡.
    private static func drawLensBadge(_ text: TextElement, context: CGContext) {
        let box = LensNotes.badge(x: text.x, y: text.y), color = text.background ?? InkColor(1, 0.94, 0.55)
        let shape = UIBezierPath(roundedRect: box, cornerRadius: 8).cgPath
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor.black.withAlphaComponent(0.3).cgColor)
        context.setFillColor(UIColor(red: color.red, green: color.green, blue: color.blue, alpha: 1).cgColor)
        context.addPath(shape); context.fillPath()
        context.restoreGState()
        context.saveGState()
        context.setStrokeColor(UIColor.systemOrange.withAlphaComponent(0.8).cgColor); context.setLineWidth(1)
        context.addPath(shape); context.strokePath()
        let glyph = NSAttributedString(string: "💡", attributes: [.font: UIFont.systemFont(ofSize: 14)])
        let size = glyph.size()
        LayerPDFText.draw(glyph, in: CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height), context: context)
        context.restoreGState()
    }
}

// Native ink and autosave metadata live outside the paper raster. Only fields
// that can change the painted page should invalidate its retained pixels.
extension PageSnapshot {
    /// A newly appended, unrotated image cannot change pixels outside its
    /// frame. Undo, replacing images and layer changes still repaint fully.
    func appendedPaperDamage(since previous: Self) -> CGRect? {
        guard images.count == previous.images.count + 1 else { return addedWordDamage(since: previous) }
        guard layers == nil, let image = images.last, (image.rotation ?? 0) == 0,
              image.width.isFinite, image.height.isFinite, image.x.isFinite, image.y.isFinite,
              image.width > 0, image.height > 0, images.starts(with: previous.images) else { return nil }
        var original = self
        original.images = previous.images
        guard original.hasSamePaperContent(as: previous) else { return nil }
        return CGRect(x: image.x, y: image.y, width: image.width, height: image.height).insetBy(dx: -2, dy: -2)
    }

    /// Restyling and removing marks both require a full refresh.
    func addedWordDamage(since previous: Self) -> CGRect? {
        // Both scanned photos and PDFs paint word highlights above the source
        // pixels. Redrawing the new rectangles restores the same stacking order.
        guard pdfFile != nil || !images.isEmpty, layers == nil, let marks = pdfMarkups else { return nil }
        let old = previous.pdfMarkups ?? []
        guard marks.count > old.count, marks.starts(with: old) else { return nil }
        var original = self
        original.pdfMarkups = previous.pdfMarkups
        guard original.hasSamePaperContent(as: previous) else { return nil }
        var damage = CGRect.null
        for mark in marks.dropFirst(old.count) {
            guard mark.wordHighlight == true else { return nil }
            damage = damage.union(CGRect(x: mark.x, y: mark.y, width: mark.width, height: mark.height))
        }
        return damage.insetBy(dx: -2, dy: -2)
    }

    func hasSamePaperContent(as other: Self) -> Bool {
        id == other.id && paper == other.paper && appearance == other.appearance &&
            width == other.width && height == other.height && pdfFile == other.pdfFile &&
            pdfIndex == other.pdfIndex && pdfMarkups == other.pdfMarkups &&
            texts == other.texts && images == other.images && shapes == other.shapes &&
            connectors == other.connectors && tapes == other.tapes && objectOrder == other.objectOrder &&
            aboveInkObjects == other.aboveInkObjects && (layers == nil) == (other.layers == nil)
    }
}

@MainActor
final class PageSurfaceView: UIView {
    init() {
        super.init(frame: .zero)
        NotificationCenter.default.addObserver(self, selector: #selector(nnPDFPreviewReady(_:)), name: PDFRasterCache.didRender, object: nil)
    }
    required init?(coder: NSCoder) { nil }
    deinit { NotificationCenter.default.removeObserver(self) }
    @objc private func nnPDFPreviewReady(_ note: Notification) {
        if PDFRasterCache.affects(note, page: page, package: package, previewOnly: true) { setNeedsDisplay() }
    }
    /// Redraw at the visible zoom resolution, bounded to 32 MB per surface.
    func updateResolution(zoom: CGFloat, screenScale: CGFloat) {
        let maximum = sqrt(8_000_000 / max(1, CGFloat(page.width * page.height)))
        let scale = page.pdfFile != nil ? min(1, 1024 / max(page.width, page.height)) : max(0.5, min(maximum, screenScale * max(1, zoom)))
        guard abs(contentScaleFactor - scale) > 0.15 else { return }
        contentScaleFactor = scale; layer.contentsScale = scale; setNeedsDisplay()
    }
    var hiddenTextID: UUID? { didSet { if oldValue != hiddenTextID { refreshContent() } } }
    /// The object being dragged: only its moving picture is shown until it is dropped.
    var hiddenObjectID: UUID? { didSet { if oldValue != hiddenObjectID { refreshContent() } } }
    var replayHiddenObjectIDs: Set<UUID> = [] { didSet { if oldValue != replayHiddenObjectIDs { refreshContent() } } }
    var interactionHiddenObjectIDs: Set<UUID> = [] { didSet { if oldValue != interactionHiddenObjectIDs { refreshContent() } } }
    private func refreshContent() {
        setNeedsDisplay()
        guard let host = superview as? CanvasHost else { return }
        host.markerReadability.setNeedsDisplay()
        if page.layers != nil, host.model?.inkReplayActive != true { host.layeredScene.update(host) }
        // Object/text drag previews hide their source without changing page
        // metadata until release. The empty-ink cover must mirror that state.
        if !host.emptyInkCover.isHidden { host.emptyInkCover.update(from: host, force: true) }
    }
    var allHiddenObjectIDs: Set<UUID> { replayHiddenObjectIDs.union(interactionHiddenObjectIDs) }
    var page = PageSnapshot() {
        didSet {
            if oldValue.id != page.id { layer.contents = nil }
            if let damage = page.appendedPaperDamage(since: oldValue) { setNeedsDisplay(damage) }
            else if !oldValue.hasSamePaperContent(as: page) { setNeedsDisplay() }
        }
    }
    var package = URL(fileURLWithPath: "/")
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        if page.layers != nil { PageRenderer.drawPaper(page, package: package, in: context, pdfMode: .preview) }
        else { PageRenderer.draw(page, package: package, in: context, hidingTextID: hiddenTextID, hidingObjectID: hiddenObjectID, hidingObjectIDs: allHiddenObjectIDs, pdfMode: .preview) }
    }
}
