import UIKit
import CoreText
import NeuralNotesCore

/// The words of a page with their boxes, for the Lens: the PDF text layer when there
/// is one, otherwise the OCR of the drawn page, plus the typed text boxes. Reading a
/// page takes a moment, so it is prepared ahead and kept for the pages used recently.
@MainActor
final class PageWordIndex {
    static let shared = PageWordIndex()
    private let recognize: @Sendable (OCRBitmap) async throws -> [PageWord]
    init(recognize: @escaping @Sendable (OCRBitmap) async throws -> [PageWord] = { try await VisionOCRService().words(bitmap: $0) }) {
        self.recognize = recognize
    }
    private struct Source: Sendable {
        let picker: PageWords.StrokePicker.Source
        let lines: RectangularMarker.LineIndex?
        var words: [PageWord] { picker.words }

        init(words: [PageWord], pdf: Bool) {
            picker = PageWords.StrokePicker.Source(words: words)
            lines = pdf && !words.isEmpty ? RectangularMarker.LineIndex(words: words) : nil
        }
    }
    private var cache: [String: Source] = [:]
    private var order: [String] = []
    private var running: Set<String> = []
    private struct Request {
        weak var model: EditorViewModel?
        let epoch: UUID?
    }
    private var pending: [String: Request] = [:]
    private var digitalWords: [String: [PageWord]] = [:]
    private var digitalOrder: [String] = []
    private var digitalRunning = Set<String>()
    private var epochs: [UUID: UUID] = [:]

    func invalidate(_ page: PageSnapshot, preservingRecognizedWords: Bool = false) {
        if preservingRecognizedWords { return }
        if page.pdfFile != nil {
            // Digital text is immutable; OCR of a scan can change with ink or
            // images. Highlighting itself must not discard recognized words.
            if digitalWords[key(page)]?.isEmpty != false {
                epochs[page.id] = UUID(); cache[key(page)] = nil
            }
            return
        }
        epochs[page.id] = UUID()
    }
    /// A save advances the storage revision, not the visual content. Keep the
    /// current epoch's words so highlighting does not repeatedly restart OCR.
    func didSave(_ previous: PageSnapshot, as saved: PageSnapshot) {
        guard previous.id == saved.id, previous.pdfFile == nil, saved.pdfFile == nil,
              let words = cache[key(previous)] else { return }
        store(key(saved), words)
    }
    /// File-backed bulk history does not load page headers onto the UI thread.
    /// The immutable digital PDF layer remains reusable, while visual OCR expires.
    func invalidatePage(_ id: UUID) {
        epochs[id] = UUID()
        let token = "|\(id)|"
        for value in Array(cache.keys) where value.contains(token) && digitalWords[value]?.isEmpty != false { cache[value] = nil }
    }

    /// Word groups in reading order: the text layer or OCR first, then each typed box.
    /// Lens notes are answers, not the student's material, and are left out.
    func groups(for page: PageSnapshot) -> [[PageWord]] {
        var groups = objectGroups(for: page)
        if let base = cache[key(page)]?.words, !base.isEmpty { groups.insert(base, at: 0) }
        return groups
    }

    func strokePicker(for page: PageSnapshot, start: CGPoint) -> PageWords.StrokePicker {
        PageWords.StrokePicker(base: cache[key(page)]?.picker, groups: objectGroups(for: page), start: start)
    }

    // Sort PDF and scan lines at preparation time, never on the first drag.
    // Typed labels can move between gestures and need their current geometry.
    func rectangleLines(for page: PageSnapshot) -> RectangularMarker.LineIndex {
        if let source = cache[key(page)], let lines = source.lines { return lines }
        return RectangularMarker.LineIndex(words: objectGroups(for: page).first ?? [])
    }

    private func objectGroups(for page: PageSnapshot) -> [[PageWord]] {
        guard !page.texts.isEmpty || page.shapes?.isEmpty == false || page.connectors?.isEmpty == false else { return [] }
        let visible = Set(PageLayers.ordered(in: page).filter { $0.isVisible && ($0.opacity ?? 1) > 0 }.map(\.id))
        var groups: [[PageWord]] = []
        for text in page.texts where visible.contains(text.layerID ?? page.id) && text.lensNote == nil && !text.text.isEmpty {
            let words = Self.typedWords(text, pageHeight: page.height)
            if !words.isEmpty { groups.append(words) }
        }
        for shape in page.shapes ?? [] where visible.contains(shape.layerID ?? page.id) {
            if let label = DiagramLabels.shape(shape, page: page) { groups.append(labelWords(label, page: page)) }
        }
        if page.connectors?.isEmpty == false {
            let objects = DiagramObjects.make(page)
            for connector in page.connectors ?? [] where visible.contains(connector.layerID ?? page.id) {
                if let label = DiagramLabels.connector(connector, objects: objects, page: page) { groups.append(labelWords(label, page: page)) }
            }
        }
        return groups
    }
    private func labelWords(_ label: DiagramLabelLayout, page: PageSnapshot) -> [PageWord] {
        Self.typedWords(label.text, pageHeight: max(page.height, label.box.maxY)).compactMap { word in
            let clipped = word.rect.intersection(label.box)
            guard !clipped.isNull, !clipped.isEmpty else { return nil }
            return PageWord(text: word.text, rect: clipped.applying(label.transform))
        }
    }

    /// The text layer or the OCR of the page has been read (possibly finding nothing).
    func isReady(_ page: PageSnapshot) -> Bool { cache[key(page)] != nil }
    func isPreparing(_ page: PageSnapshot) -> Bool { digitalRunning.contains(key(page)) || running.contains { $0.contains("|\(page.id)|") } }

    /// Optional cached OCR hints only when the page contains exclusively native
    /// handwriting. PDF/photo/typed text and other owners must never dictate
    /// how selected pen strokes are grouped. This starts no recognition work.
    func handwritingLineHints(_ page: PageSnapshot) -> [SnapRect] {
        guard page.layers == nil, page.pdfFile == nil, page.images.isEmpty, page.texts.isEmpty,
              page.shapes?.isEmpty != false, page.connectors?.isEmpty != false,
              let words = cache[key(page)]?.words else { return [] }
        var lines: [CGRect] = []
        for word in words.prefix(1000).sorted(by: { $0.rect.midY < $1.rect.midY }) {
            let box = word.rect
            if let i = lines.indices.first(where: { index in
                let overlap = min(lines[index].maxY, box.maxY) - max(lines[index].minY, box.minY)
                return overlap >= 0.4 * (lines[index].height + box.height) / 2
            }) { lines[i] = lines[i].union(box) }
            else if lines.count < 256 { lines.append(box) }
        }
        return lines.map { SnapRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
    }

    func pdfWords(_ page: PageSnapshot) -> [PageWord] { page.pdfFile == nil ? [] : digitalWords[key(page)] ?? [] }
    func markerWords(_ page: PageSnapshot) -> [PageWord] {
        guard page.pdfFile != nil else { return [] }
        let digital = pdfWords(page)
        return digital.isEmpty ? cache[key(page)]?.words ?? [] : digital
    }
    func isPDFMarkerReady(_ page: PageSnapshot) -> Bool { digitalWords[key(page)] != nil }
    func hasRecognizedScanWords(_ page: PageSnapshot) -> Bool {
        page.pdfFile != nil && digitalWords[key(page)]?.isEmpty != false && cache[key(page)]?.words.isEmpty == false
    }
    /// The marker needs the immutable digital layer only, without starting OCR
    /// of a large scanned PDF while the user is trying to write.
    func preparePDFMarker(_ page: PageSnapshot, model: EditorViewModel) {
        let cacheKey = key(page)
        guard let file = page.pdfFile, let index = page.pdfIndex, digitalWords[cacheKey] == nil, !digitalRunning.contains(cacheKey), !running.contains(cacheKey) else { return }
        digitalRunning.insert(cacheKey)
        Task {
            defer {
                digitalRunning.remove(cacheKey)
                finishRead(cacheKey, pageID: page.id, model: model, prefetch: true)
            }
            guard let url = try? await model.workspace.url(file),
                  let words = try? await PDFTextReader.shared.words(url: url, index: index, pageWidth: page.width, pageHeight: page.height),
                  model.page?.id == page.id else { return }
            storeDigital(cacheKey, words)
            // An empty digital layer does not mean OCR of the scan completed.
            // Keep the Lens cache unprepared so it can still recognize the image.
            if !words.isEmpty, cache[cacheKey] == nil {
                let source = await Self.indexed(words, pdf: page.pdfFile != nil)
                guard let current = model.page, key(current) == cacheKey else { return }
                store(cacheKey, source)
            }
        }
    }

    // A scan can outlive its editor. Only the current lease owner can request
    // the follow-up read, and only for the content it actually asked for.
    private func finishRead(_ cacheKey: String, pageID: UUID, model: EditorViewModel,
                            prefetch: Bool = false, generation: UUID? = nil) {
        if let request = pending.removeValue(forKey: cacheKey),
           let reader = request.model, reader.hasLease, let current = reader.page, current.id == pageID {
            if (prefetch || reader !== model || generation != request.epoch),
               request.epoch == epochs[pageID], key(current) == cacheKey {
                prepare(current, model: reader)
            }
            if reader !== model { reader.refreshMarkerRecovery(self) }
        }
        if model.page?.id == pageID { model.refreshMarkerRecovery(self) }
    }

    func prepare(_ page: PageSnapshot, model: EditorViewModel) {
        let cacheKey = key(page)
        guard model.hasLease, cache[cacheKey] == nil else { return }
        if digitalRunning.contains(cacheKey) || running.contains(cacheKey) {
            pending[cacheKey] = Request(model: model, epoch: epochs[page.id])
            return
        }
        running.insert(cacheKey)
        let ink = model.canvas.drawing, owner = model.drawingLayerID
        let generation = epochs[page.id]
        Task {
            defer {
                running.remove(cacheKey)
                finishRead(cacheKey, pageID: page.id, model: model, generation: generation)
            }
            do {
                var words: [PageWord] = digitalWords[cacheKey] ?? []
                if digitalWords[cacheKey] == nil, let file = page.pdfFile, let index = page.pdfIndex, let url = try? await model.workspace.url(file) {
                    words = try await PDFTextReader.shared.words(url: url, index: index, pageWidth: page.width, pageHeight: page.height)
                    storeDigital(cacheKey, words)
                }
                guard let current = model.page, current.id == page.id,
                      page.pdfFile == nil || self.key(current) == cacheKey else { return }
                if !words.isEmpty {
                    let source = await Self.indexed(words, pdf: page.pdfFile != nil)
                    guard let active = model.page, self.key(active) == cacheKey else { return }
                    store(cacheKey, source)
                    return
                }
                guard epochs[page.id] == generation else { return }
                // Handwriting, scans and photos: word boxes from the OCR of the drawn page.
                var visual = page; visual.texts = []; visual.tapes = []; visual.shapes = []; visual.connectors = []
                // Layer validation also checks locked objects and stacking order.
                visual.pruneObjectReferences()
                let prepared = await PDFRasterCache.shared.prepareDetail(page: visual, package: model.workspace.package,
                    bounds: CGRect(x: 0, y: 0, width: page.width, height: page.height), scale: min(2, 2200 / max(page.width, page.height)))
                while prepared, model.hasActiveStroke, model.hasLease, model.page?.id == page.id, epochs[page.id] == generation {
                    try await Task.sleep(for: .milliseconds(80))
                }
                guard prepared, !Task.isCancelled, model.hasLease, model.page?.id == page.id, self.key(page) == cacheKey, epochs[page.id] == generation else { return }
                let image = try await DocumentServices.compositeImage(page: visual, drawing: ink, drawingLayerID: owner, workspace: model.workspace, maxDimension: 2200, pdfMode: .interactive)
                if let bitmap = image.cgImage {
                    let found = try await recognize(OCRBitmap(image: bitmap))
                    let width = CGFloat(page.width), height = CGFloat(page.height)
                    words = found.map { word in
                        PageWord(text: word.text, rect: CGRect(x: word.rect.minX * width, y: word.rect.minY * height,
                                                               width: word.rect.width * width, height: word.rect.height * height))
                    }
                }
                guard epochs[page.id] == generation else { return }
                let source = await Self.indexed(words, pdf: page.pdfFile != nil)
                guard let active = model.page, active.id == page.id, model.hasLease,
                      epochs[page.id] == generation, !Task.isCancelled,
                      page.pdfFile == nil || self.key(active) == cacheKey else { return }
                store(cacheKey, source)
                // OCR may finish across a metadata-only autosave. Both revisions
                // share exactly the same geometry until a real content edit.
                let savedKey = key(active)
                if savedKey != cacheKey { store(savedKey, source) }
            } catch { /* No empty cache on a transient error; the next gesture may retry. */ }
        }
    }

    private static func indexed(_ words: [PageWord], pdf: Bool) async -> Source {
        guard words.count > 64 else { return Source(words: words, pdf: pdf) }
        return await Task.detached(priority: .userInitiated) { Source(words: words, pdf: pdf) }.value
    }

    private func store(_ key: String, _ source: Source) {
        cache[key] = source; order.removeAll { $0 == key }; order.append(key)
        if order.count > 24 { cache[order.removeFirst()] = nil }
    }
    private func storeDigital(_ key: String, _ words: [PageWord]) {
        digitalWords[key] = words; digitalOrder.removeAll { $0 == key }; digitalOrder.append(key)
        if digitalOrder.count > 24 { digitalWords[digitalOrder.removeFirst()] = nil }
    }

    /// The text layer of a PDF page never changes; the OCR of a drawn page follows its revision.
    private func key(_ page: PageSnapshot) -> String {
        if let file = page.pdfFile, let index = page.pdfIndex { return "pdf|\(page.id)|\(file)|\(index)|\(page.width)|\(page.height)" }
        return "ocr|\(page.id)|\(page.revision)|\(epochs[page.id]?.uuidString ?? "")"
    }

    private final class TypedEntry {
        let text: TextElement, height: Double, words: [PageWord]
        init(text: TextElement, height: Double, words: [PageWord]) { self.text = text; self.height = height; self.words = words }
    }
    private static let typedCache: NSCache<NSUUID, TypedEntry> = {
        let value = NSCache<NSUUID, TypedEntry>(); value.countLimit = 200; value.totalCostLimit = 2 * 1024 * 1024; return value
    }()

    /// Words of a typed box, laid out as the page draws it.
    static func typedWords(_ text: TextElement, pageHeight: Double) -> [PageWord] {
        if let cached = typedCache.object(forKey: text.id as NSUUID), cached.text == text, cached.height == pageHeight { return cached.words }
        let value = RichText.attributed(text)
        let storage = NSTextStorage(attributedString: value), layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: text.width, height: max(1, pageHeight - text.y)))
        container.lineFragmentPadding = 0; storage.addLayoutManager(layout); layout.addTextContainer(container); layout.ensureLayout(for: container)
        let string = value.string as NSString
        var words: [PageWord] = []
        var fonts: [String: CTFont] = [:]
        for token in PageWords.tokens(in: value.string) {
            let glyphs = layout.glyphRange(forCharacterRange: token.range, actualCharacterRange: nil)
            // TextKit's line box includes the entire ascender/descender band.
            // With tightly spaced lines its bottom can already be inside the
            // next line. Use actual glyph ink bounds so an underline selects
            // its own word, just as it does with the PDF's word rectangles.
            var box = CGRect.null
            for i in glyphs.location..<NSMaxRange(glyphs) {
                let character = layout.characterIndexForGlyph(at: i)
                guard character < value.length else { continue }
                let font = value.attribute(.font, at: character, effectiveRange: nil) as? UIFont ?? UIFont.systemFont(ofSize: text.fontSize)
                let key = "\(font.fontName)|\(font.pointSize)"
                let native = fonts[key] ?? CTFontCreateWithName(font.fontName as CFString, font.pointSize, nil)
                fonts[key] = native
                let index = layout.glyph(at: i)
                guard index <= UInt16.max else { continue }
                var glyph = CGGlyph(index)
                let bounds = CTFontGetBoundingRectsForGlyphs(native, .horizontal, &glyph, nil, 1)
                guard !bounds.isNull, !bounds.isEmpty else { continue }
                let line = layout.lineFragmentRect(forGlyphAt: i, effectiveRange: nil)
                let at = layout.location(forGlyphAt: i)
                let ink = CGRect(x: line.minX + at.x + bounds.minX, y: line.minY + at.y - bounds.maxY,
                                 width: bounds.width, height: bounds.height)
                box = box.union(ink)
            }
            if box.isNull { box = layout.boundingRect(forGlyphRange: glyphs, in: container) }
            guard box.width > 0, box.height > 0 else { continue }
            let rotated = box.offsetBy(dx: CGFloat(text.x), dy: CGFloat(text.y)).applying(RichText.rotation(text, pageHeight: pageHeight))
            words.append(PageWord(text: string.substring(with: token.range), rect: rotated))
        }
        typedCache.setObject(TypedEntry(text: text, height: pageHeight, words: words), forKey: text.id as NSUUID, cost: words.count * 120)
        return words
    }
}
