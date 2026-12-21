import SwiftUI
import PDFKit
import QuickLook
import Observation
import PencilKit
import UniformTypeIdentifiers
import NeuralNotesCore

/// Local reading position. External documents remain in Files and retain their provider authorization.
struct StudyReadingPosition: Codable {
    let file: String
    let bookmark: Data?
    var index: Int
    var showAnimatedObjects: Bool? = nil
    static func key(_ notebook: UUID) -> String { "NeuralNotes.studyPDF." + notebook.uuidString }
    static func read(_ notebook: UUID) -> Self? {
        guard let data = UserDefaults.standard.data(forKey: key(notebook)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    func save(_ notebook: UUID) {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key(notebook)) }
    }
}

/// Coalesce rapid page changes without losing the last position on close.
@MainActor
final class StudyPositionWriter {
    private var notebook: UUID?
    private var value: StudyReadingPosition?
    private var pending: Task<Void, Never>?

    func start(_ position: StudyReadingPosition, notebook: UUID) {
        flush()
        self.notebook = notebook
        value = position
        position.save(notebook)
    }
    func update(file: String, index: Int) {
        guard value?.file == file, index >= 0, index != value?.index else { return }
        value?.index = index
        pending?.cancel()
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.flush()
        }
    }
    func flush() {
        guard let pending, let notebook else { return }
        pending.cancel(); self.pending = nil
        value?.save(notebook)
    }
}

/// A newly opened PDF has one owner. The worker finishes probing the file
/// before handing it to the main actor and never touches it again.
private struct PreparedStudyReference: @unchecked Sendable {
    let bookmark: Data
    let document: PDFDocument?
    nonisolated static func read(_ url: URL, slides: Bool) throws -> PreparedStudyReference {
        let document = slides ? nil : PDFDocument(url: url)
        guard slides || (document?.isLocked == false && (document?.pageCount ?? 0) > 0) else { throw PDFImportFailure.unreadable }
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        return PreparedStudyReference(bookmark: bookmark, document: document)
    }
}

@MainActor @Observable
final class PDFStudyController: NSObject {
    weak var view: PDFView?
    var file: String?
    var hasSelection = false
    var outline: [OutlineRow] = []
    private(set) var matches: [PDFSelection] = []
    private(set) var matchIndex: Int?
    private(set) var moreMatches = false
    private(set) var finding = false
    private(set) var currentIndex = 0
    private(set) var pageCount = 0
    @ObservationIgnored private(set) var markupPageVisits = 0
    @ObservationIgnored private var searchTerm = ""
    @ObservationIgnored private var pendingSearch: Task<Void, Never>?
    @ObservationIgnored private var pendingHighlights: Task<Void, Never>?
    @ObservationIgnored private var unpublished: [PDFSelection] = []
    @ObservationIgnored private var selectFirstWhenReady = false
    @ObservationIgnored private(set) var highlightUpdates = 0
    @ObservationIgnored private weak var searchedDocument: PDFDocument?
    @ObservationIgnored private weak var searchSelection: PDFSelection?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private let annotationOwner = "NeuralNotes.study.\(UUID())"
    struct OutlineRow: Identifiable {
        let id: UUID
        let label: String
        let destination: PDFDestination
        init(label: String, destination: PDFDestination) { id = UUID(); self.label = label; self.destination = destination }
    }
    @ObservationIgnored var preparedExternal: (URL, PDFDocument)?
    @ObservationIgnored var didReadPage: ((String, Int) -> Void)?
    @ObservationIgnored private var installingDocument = false
    @ObservationIgnored private var positioning = false
    @ObservationIgnored private var jumpObservation: NSKeyValueObservation?
    @ObservationIgnored private var jumpResizeObservation: NSKeyValueObservation?
    @ObservationIgnored private var jumpCaptureScheduled = false
    @ObservationIgnored private var jump: (y: CGFloat, viewport: CGSize, content: CGSize)?

    private func clearJump() {
        jumpObservation = nil
        jumpResizeObservation = nil
        jump = nil
    }
    private func captureJumpAfterLayout() {
        // PDFKit can change bounds and offset in the same layout pass.
        guard !jumpCaptureScheduled else { return }
        jumpCaptureScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.jumpCaptureScheduled = false
            if self.jump != nil { self.capturePosition() }
        }
    }
    private func rememberJump(in scroll: UIScrollView) {
        jump = (scroll.contentOffset.y, scroll.bounds.size, scroll.contentSize)
        // The centre page can remain unchanged as the user scrolls away from
        // a result. Observe only until the first movement, then PDFKit's page
        // notifications take over. Never replace PDFKit's scroll delegate.
        jumpObservation = scroll.observe(\.contentOffset) { [weak self] scroll, _ in
            MainActor.assumeIsolated {
                guard let self, let jump = self.jump, abs(scroll.contentOffset.y - jump.y) >= 0.5 else { return }
                self.captureJumpAfterLayout()
            }
        }
        // A shorter pane can lose its last visible slide without changing
        // either the offset or PDFKit's centre page.
        jumpResizeObservation = scroll.observe(\.bounds) { [weak self] scroll, _ in
            MainActor.assumeIsolated {
                guard let self, let jump = self.jump, scroll.bounds.size != jump.viewport else { return }
                self.captureJumpAfterLayout()
            }
        }
    }
    private func recordPage(_ index: Int) {
        guard index >= 0, index < pageCount, index != currentIndex, let file else { return }
        currentIndex = index
        didReadPage?(file, index)
    }
    @objc private func pageChanged(_ notification: Notification) { capturePosition() }

    // PDFKit can still report a previous outline destination after the scroll
    // view has moved. Respect its tie-break between visible pages only.
    private func visiblePage(in view: PDFView) -> PDFPage? {
        guard view is ConceptPDFView, !view.bounds.isEmpty else { return view.currentPage }
        if let page = view.currentPage,
           view.bounds.intersects(view.convert(page.bounds(for: view.displayBox), from: page)) { return page }
        return view.page(for: CGPoint(x: view.bounds.midX, y: view.bounds.midY), nearest: true)
    }
    func capturePosition() {
        guard !installingDocument, !positioning, let view, (view as? ConceptPDFView)?.onReadyForNavigation == nil,
              let document = view.document else { return }
        if let jump, let scroll = StudySlideScrollPosition.scrollView(in: view) {
            // Keyboards and split-pane resizing can move the offset without
            // changing the visible destination. Keep the requested page then.
            if jump.viewport != scroll.bounds.size || jump.content != scroll.contentSize {
                guard !view.bounds.isEmpty, !scroll.bounds.isEmpty else { return }
                if !scroll.isDragging, !scroll.isDecelerating,
                   let target = document.page(at: currentIndex),
                   view.bounds.intersects(view.convert(target.bounds(for: view.displayBox), from: target)) {
                    self.jump = (scroll.contentOffset.y, scroll.bounds.size, scroll.contentSize)
                    return
                }
            } else if abs(scroll.contentOffset.y - jump.y) < 0.5 { return }
        }
        if jump != nil { clearJump() }
        guard let page = visiblePage(in: view) else { return }
        recordPage(document.index(for: page))
    }
    // A user jump supersedes Return's pending automatic navigation. Keep
    // PDFKit scanning so Previous/Next and all highlights still work.
    private func userChose(_ page: PDFPage) {
        selectFirstWhenReady = false
        if let matchIndex, matches.indices.contains(matchIndex),
           !matches[matchIndex].pages.contains(where: { $0 === page }) {
            clearSearchSelection()
        }
    }
    func go(to index: Int) {
        guard index >= 0, index < pageCount, let page = view?.document?.page(at: index) else { return }
        userChose(page)
        navigate(to: page, index: index)
    }
    private func restorePage(at index: Int) {
        // A delayed first layout is not a user action.
        guard let page = view?.document?.page(at: index) else { return }
        navigate(to: page, index: index)
    }
    func seekSlide(to fraction: CGFloat, in position: StudySlideScrollPosition, finished: Bool = true) {
        guard let reader = view as? ConceptPDFView, reader.slideScroll === position,
              let document = reader.document, pageCount > 0 else { return }
        positioning = true
        defer { positioning = false }
        guard let scroll = position.seek(to: fraction) else { return }
        selectFirstWhenReady = false
        if jump != nil { clearJump() }
        // Several short slides can occupy the same viewport at either end.
        // Keep the exact offset, including the bottom of a zoomed last slide.
        if finished { reader.layoutIfNeeded() }
        let index: Int
        if fraction <= 0 { index = 0 }
        else if fraction >= 1 { index = pageCount - 1 }
        else if let page = visiblePage(in: reader) { index = document.index(for: page) }
        else { return }
        if finished {
            if let target = document.page(at: index) { userChose(target) }
            rememberJump(in: scroll)
        }
        recordPage(index)
    }
    func openOutline(_ destination: PDFDestination) {
        guard let view, let document = view.document, let page = destination.page, page.document === document else { return }
        if (view as? ConceptPDFView)?.slideScroll != nil {
            // Generated PowerPoint outlines always address a whole slide.
            go(to: document.index(for: page))
        } else {
            // Real PDFs can specify a zoom and a point partway down the page.
            userChose(page)
            (view as? ConceptPDFView)?.onReadyForNavigation = nil
            clearJump()
            UIView.performWithoutAnimation {
                view.go(to: destination)
                view.layoutIfNeeded()
            }
            capturePosition()
        }
    }
    private func navigate(to page: PDFPage, index: Int, match: PDFSelection? = nil) {
        guard let view else { return }
        (view as? ConceptPDFView)?.onReadyForNavigation = nil
        clearJump()
        guard let reader = view as? ConceptPDFView, let scroll = StudySlideScrollPosition.scrollView(in: reader),
              !scroll.bounds.isEmpty, scroll.contentSize.height > 0 else {
            if let match { view.go(to: match) } else { view.go(to: page) }
            capturePosition()
            return
        }
        let frame = reader.convert(page.bounds(for: reader.displayBox), from: page)
        let insets = scroll.adjustedContentInset
        let bottom = max(-insets.top, scroll.contentSize.height - scroll.bounds.height + insets.bottom)
        var offset = scroll.contentOffset
        // Centre short slides, align tall pages to their top. For a search
        // result reveal the actual line, including at a horizontal zoom.
        var dy = frame.minY - reader.bounds.minY - max(0, reader.bounds.height - frame.height) / 2
        if let match {
            let box = reader.convert(match.bounds(for: page), from: page)
            if !box.isEmpty, box.midX.isFinite, box.midY.isFinite {
                dy = box.midY - reader.bounds.midY
                if box.minX < reader.bounds.minX + 8 || box.maxX > reader.bounds.maxX - 8 {
                    let right = max(-insets.left, scroll.contentSize.width - scroll.bounds.width + insets.right)
                    offset.x = min(right, max(-insets.left, offset.x + box.midX - reader.bounds.midX))
                }
            }
        }
        offset.y = min(bottom, max(-insets.top, offset.y + dy))
        positioning = true
        scroll.setContentOffset(offset, animated: false)
        positioning = false
        rememberJump(in: scroll)
        recordPage(index)
    }
    func attach(_ view: PDFView) {
        guard self.view !== view || observer == nil else { return }
        detach()
        self.view = view
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged(_:)), name: .PDFViewPageChanged, object: view)
        observer = NotificationCenter.default.addObserver(forName: .PDFViewSelectionChanged, object: view, queue: .main) { [weak self, weak view] _ in
            Task { @MainActor [weak self, weak view] in
                guard let self, let view, self.view === view else { return }
                self.hasSelection = view.currentSelection != nil
            }
        }
    }
    /// Convert between native PDF units (bottom-left) and notebook points
    /// (top-left). Use one transform in both directions. The rotation comes
    /// from the PDF, while the fit and margins belong to this particular copy.
    static func notebookTransform(for source: CGPDFPage, size: CGSize) -> CGAffineTransform? {
        let crop = source.getBoxRect(.cropBox).intersection(source.getBoxRect(.mediaBox))
        guard !crop.isEmpty, size.width > 0, size.height > 0 else { return nil }
        let sideways = abs(source.rotationAngle) % 180 == 90
        let natural = sideways ? CGSize(width: crop.height, height: crop.width) : crop.size
        let rotation = source.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: natural),
                                                  rotate: 0, preserveAspectRatio: true)
        let scale = min(size.width / natural.width, size.height / natural.height)
        let fit = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale,
                                    tx: (size.width - natural.width * scale) / 2,
                                    ty: (size.height + natural.height * scale) / 2)
        return rotation.concatenating(fit)
    }
    private struct ReferencePage: Equatable {
        let id: UUID
        let size: CGSize
        let marks: [PDFMarkup]

        init(_ page: PageSnapshot) {
            id = page.id
            size = CGSize(width: page.width, height: page.height)
            let all = page.pdfMarkups ?? []
            guard !all.isEmpty, let layers = page.layers else { marks = all; return }
            // PDFKit annotations don't know about notebook layers. Project only
            // visible marks, including the opacity of groups retained by a merge.
            var owners: [UUID: Double] = [:], groups: [UUID: Double] = [:]
            func collect(_ node: LayerComposition, opacity: Double) {
                let factor = opacity * node.opacity
                for id in node.markups ?? [] { groups[id] = factor }
                for child in node.children ?? [] { collect(child, opacity: factor) }
            }
            for layer in layers where layer.isVisible {
                owners[layer.id] = layer.opacity ?? 1
                if let group = layer.composition { collect(group, opacity: 1) }
            }
            marks = all.compactMap { mark in
                let opacity = (owners[mark.layerID ?? page.id] ?? 0) * (groups[mark.id] ?? 1)
                guard opacity > 0 else { return nil }
                if opacity == 1 { return mark }
                var projected = mark
                projected.opacity = opacity * (mark.opacity ?? (mark.wordHighlight == true ? 0.25 : 1))
                return projected
            }
        }
    }

    @ObservationIgnored private var references: [Int: ReferencePage] = [:]
    @ObservationIgnored private var indexedRevision: UInt64?
    @ObservationIgnored private var indexedActiveID: UUID?
    @ObservationIgnored private var duplicateIDs = Set<UUID>()
    @ObservationIgnored private(set) var referenceIndexBuilds = 0

    func referencePageID(at index: Int) -> UUID? { references[index]?.id }

    func syncMarkups(from model: EditorViewModel) {
        syncMarkups(model.pages, revision: model.studyPagesRevision, activePageID: model.page?.id,
                    updatedIndices: model.studyUpdatedIndices)
    }

    func syncMarkups(_ pages: [PageSnapshot], revision: UInt64? = nil, activePageID: UUID? = nil,
                     updatedIndices: [Int]? = nil) {
        guard let document = view?.document, let file else { return }
        // Switching the writing page only changes the reference when entering
        // or leaving a duplicate of the same PDF sheet.
        let copyChanged = activePageID != indexedActiveID &&
            (activePageID.map(duplicateIDs.contains) == true || indexedActiveID.map(duplicateIDs.contains) == true)
        indexedActiveID = activePageID
        if let revision, let previousRevision = indexedRevision, !copyChanged {
            if revision == previousRevision { return }
            // Only a consecutive update has a complete list of changed sheets.
            // SwiftUI can coalesce multiple saves. Rebuild if it skipped one.
            if revision == (previousRevision &+ 1), let updatedIndices,
               updatedIndices.allSatisfy(pages.indices.contains) {
                for position in updatedIndices {
                    let page = pages[position]
                    guard page.pdfFile == file, let index = page.pdfIndex,
                          let old = references[index], old.id == page.id else { continue }
                    let next = ReferencePage(page)
                    references[index] = next
                    applyAnnotations(in: document, at: index, old: old, next: next)
                }
                indexedRevision = revision
                return
            }
        }
        referenceIndexBuilds += 1
        indexedRevision = revision
        duplicateIDs.removeAll(keepingCapacity: true)
        let previous = references
        var current: [Int: ReferencePage] = [:]
        for page in pages where page.pdfFile == file {
            guard let index = page.pdfIndex, index >= 0, index < pageCount else { continue }
            if let existing = current[index] {
                duplicateIDs.insert(existing.id); duplicateIDs.insert(page.id)
                guard page.id == activePageID else { continue }
            }
            current[index] = ReferencePage(page)
        }
        references = current
        for index in Set(current.keys).union(previous.keys) {
            applyAnnotations(in: document, at: index, old: previous[index], next: current[index])
        }
    }

    private func applyAnnotations(in document: PDFDocument, at index: Int, old: ReferencePage?, next: ReferencePage?) {
        guard old?.marks.isEmpty == false || next?.marks.isEmpty == false, old != next else { return }
        markupPageVisits += 1
        guard let source = document.page(at: index) else { return }
        var retained = 0
        let inverse = next.flatMap { target in
            source.pageRef.flatMap { Self.notebookTransform(for: $0, size: target.size)?.inverted() }
        }
        func bounds(_ markup: PDFMarkup, _ transform: CGAffineTransform) -> CGRect {
            CGRect(x: markup.x, y: markup.y, width: markup.width, height: markup.height).applying(transform)
        }
        if let old, !old.marks.isEmpty {
            if let next, next.size == old.size, next.marks.starts(with: old.marks) {
                retained = old.marks.count
            } else {
                let owned = source.annotations.filter { $0.userName == annotationOwner }
                if let next, let inverse, old.marks == next.marks, owned.count == next.marks.count {
                    // Keep the existing PDFKit objects under a live text selection.
                    // Removing and recreating them can leave stale hit rectangles.
                    for (annotation, markup) in zip(owned, next.marks) {
                        annotation.bounds = bounds(markup, inverse)
                    }
                    return
                }
                for annotation in owned { source.removeAnnotation(annotation) }
            }
        }
        guard let next, let inverse, next.marks.count > retained else { return }
        for markup in next.marks.dropFirst(retained) {
            let box = bounds(markup, inverse)
            let annotation = PDFAnnotation(bounds: box, forType: markup.kind == .highlight ? .highlight : .underline, withProperties: nil)
            annotation.userName = annotationOwner
            if markup.wordHighlight == true {
                let color = markup.color ?? .yellow
                annotation.color = UIColor(red: color.red, green: color.green, blue: color.blue, alpha: markup.opacity ?? 0.25)
            } else {
                let color: UIColor = markup.kind == .highlight ? .systemYellow : .systemRed
                annotation.color = color.withAlphaComponent(markup.opacity ?? 1)
            }
            source.addAnnotation(annotation)
        }
    }
    func detach() {
        capturePosition()
        clearJump()
        (view as? ConceptPDFView)?.onReadyForNavigation = nil
        NotificationCenter.default.removeObserver(self, name: .PDFViewPageChanged, object: view)
        if let observer { NotificationCenter.default.removeObserver(observer) }; observer = nil
        stopSearch()
    }
    private func stopSearch() {
        pendingSearch?.cancel(); pendingSearch = nil
        pendingHighlights?.cancel(); pendingHighlights = nil
        unpublished.removeAll(); selectFirstWhenReady = false; highlightUpdates = 0
        NotificationCenter.default.removeObserver(self, name: .PDFDocumentDidFindMatch, object: nil)
        NotificationCenter.default.removeObserver(self, name: .PDFDocumentDidEndFind, object: nil)
        searchedDocument?.cancelFindString()
        clearSearchSelection()
        moreMatches = false
        searchedDocument = nil; finding = false; matches = []; view?.highlightedSelections = nil
    }
    private func clearSearchSelection() {
        // A manual selection may have replaced the last navigated result.
        if let searchSelection, view?.currentSelection === searchSelection {
            view?.currentSelection = nil
            hasSelection = false
        }
        searchSelection = nil; matchIndex = nil
    }
    func search(_ query: String) {
        let term = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard term != searchTerm || searchedDocument !== view?.document else { return }
        stopSearch()
        searchTerm = term
        scheduleSearch()
    }
    private func scheduleSearch() {
        guard searchTerm.count >= 2, let document = view?.document else { return }
        searchedDocument = document; finding = true
        // Clear old results immediately. Only the new PDFKit scan is delayed.
        pendingSearch = Task { [weak self, weak document] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard !Task.isCancelled, let self, let document, self.searchedDocument === document else { return }
            self.startSearch(in: document)
        }
    }
    private func startSearch(in document: PDFDocument) {
        pendingSearch = nil
        NotificationCenter.default.addObserver(self, selector: #selector(found(_:)), name: .PDFDocumentDidFindMatch, object: document)
        NotificationCenter.default.addObserver(self, selector: #selector(ended(_:)), name: .PDFDocumentDidEndFind, object: document)
        document.beginFindString(searchTerm, withOptions: [.caseInsensitive, .diacriticInsensitive])
    }
    func submitSearch(_ query: String) {
        search(query)
        if !matches.isEmpty { showMatch(.next); return }
        guard finding, let document = searchedDocument else { return }
        selectFirstWhenReady = true
        // Return commits the query immediately, even while typing is debounced.
        if let pendingSearch {
            pendingSearch.cancel()
            startSearch(in: document)
        }
    }
    enum MatchDirection { case previous, next }
    func showMatch(_ direction: MatchDirection) {
        guard let view, let document = view.document, document === searchedDocument else { return }
        publishHighlights()
        guard !matches.isEmpty else { return }
        let count = matches.count
        let index: Int
        if let matchIndex {
            index = (matchIndex + (direction == .next ? 1 : count - 1)) % count
        } else {
            index = direction == .next ? 0 : count - 1
        }
        matchIndex = index
        let selection = matches[index]
        view.setCurrentSelection(selection, animate: false)
        searchSelection = view.currentSelection
        guard let page = selection.pages.first, page.document === document else { return }
        let pageIndex = document.index(for: page)
        guard (0..<pageCount).contains(pageIndex) else { return }
        navigate(to: page, index: pageIndex, match: selection)
    }
    @objc private func found(_ notification: Notification) {
        guard finding, let document = notification.object as? PDFDocument, document === searchedDocument,
              let selection = notification.userInfo?["PDFDocumentFoundSelection"] as? PDFSelection else { return }
        guard matches.count + unpublished.count < 200 else {
            publishHighlights()
            moreMatches = true; finding = false
            document.cancelFindString()
            return
        }
        selection.color = .systemOrange.withAlphaComponent(0.45)
        unpublished.append(selection)
        if matches.isEmpty {
            publishHighlights()
            if selectFirstWhenReady { selectFirstWhenReady = false; showMatch(.next) }
        } else if pendingHighlights == nil {
            // PDFView rebuilds all highlights on each assignment. Keep the first
            // result immediate, then publish bursts together while scanning.
            pendingHighlights = Task { [weak self, weak document] in
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                guard !Task.isCancelled, let self, let document, self.searchedDocument === document else { return }
                self.publishHighlights()
            }
        }
    }
    private func publishHighlights() {
        pendingHighlights?.cancel(); pendingHighlights = nil
        guard !unpublished.isEmpty else { return }
        matches.append(contentsOf: unpublished)
        unpublished.removeAll(keepingCapacity: true)
        highlightUpdates += 1
        view?.highlightedSelections = matches
    }
    @objc private func ended(_ notification: Notification) {
        guard let document = notification.object as? PDFDocument, document === searchedDocument else { return }
        publishHighlights()
        selectFirstWhenReady = false; finding = false
    }
    func load(file: String, package: URL, index: Int, external: URL? = nil) {
        guard let view else { return }
        if self.file == file, let document = view.document {
            // SwiftUI can reattach the same PDFView after detaching its observers.
            if searchTerm.count >= 2, searchedDocument !== document { scheduleSearch() }
            return
        }
        installingDocument = true
        defer { installingDocument = false; capturePosition() }
        stopSearch()
        clearJump()
        (view as? ConceptPDFView)?.onReadyForNavigation = nil
        self.file = file; references = [:]; indexedRevision = nil; indexedActiveID = nil
        if let preparedExternal, external == preparedExternal.0 { view.document = preparedExternal.1 }
        else { view.document = PDFDocument(url: external ?? package.appendingPathComponent(file)) }
        pageCount = view.document?.pageCount ?? 0
        currentIndex = max(0, min(index, pageCount - 1))
        preparedExternal = nil; outline = []
        hasSelection = false
        var visitedNodes = 0
        func visit(_ node: PDFOutline, level: Int) {
            guard level <= 12, visitedNodes < 5000 else { return }; visitedNodes += 1
            if let destination = node.destination { outline.append(OutlineRow(label: String(repeating: "  ", count: max(0, min(6, level))) + (node.label ?? "Sezione"), destination: destination)) }
            for i in 0..<node.numberOfChildren { if let child = node.child(at: i) { visit(child, level: level + 1) } }
        }
        if let root = view.document?.outlineRoot { visit(root, level: -1) }
        if let reader = view as? ConceptPDFView, reader.bounds.isEmpty, pageCount > 0 {
            // Even the first page needs an explicit destination. PDFKit can
            // report page two as the centre of a narrow reader at first layout.
            let destination = currentIndex
            reader.onReadyForNavigation = { [weak self, weak reader] in
                guard let self, let reader, self.view === reader else { return }
                self.restorePage(at: destination)
            }
            reader.setNeedsLayout()
        } else if currentIndex > 0 || (view is ConceptPDFView && pageCount > 0) {
            restorePage(at: currentIndex)
        }
        scheduleSearch()
    }
    func markups(kind: PDFMarkupKind, pages: [PageSnapshot]) -> [(UUID, PDFMarkup)] {
        guard let view, let selection = view.currentSelection, let document = view.document else { return [] }
        if references.isEmpty { syncMarkups(pages) }
        var result: [(UUID, PDFMarkup)] = []
        for line in selection.selectionsByLine() {
            for source in line.pages {
                let index = document.index(for: source)
                guard let page = references[index], let reference = source.pageRef else { continue }
                guard let transform = Self.notebookTransform(for: reference, size: page.size) else { continue }
                let box = line.bounds(for: source).applying(transform)
                guard !box.isEmpty, !box.isNull else { continue }
                result.append((page.id, PDFMarkup(kind: kind, x: box.minX, y: box.minY, width: box.width, height: box.height, text: line.string ?? "")))

            }
        }
        return result
    }
}

@MainActor
private struct StudyPDFView: UIViewRepresentable {
    let controller: PDFStudyController
    let file: String
    let package: URL
    let index: Int
    // Keep the model, not an array snapshot that would force a full copy on
    // the next in-place save. Revision and active ID invalidate this view.
    let model: EditorViewModel
    let revision: UInt64
    let activePageID: UUID?
    var external: URL?
    var presentation = false
    var conceptMode: Bool
    var clipping: Bool
    var onSnippet: (PDFSnippetRequest) -> Void
    var onConcept: (String) -> Void
    func makeUIView(context: Context) -> ConceptPDFView {
        let view = ConceptPDFView(); view.autoScales = true; view.displayMode = .singlePageContinuous; view.displayDirection = .vertical
        if presentation {
            view.slideScroll = StudySlideScrollPosition()
            view.backgroundColor = UIColor(white: 0.18, alpha: 1)
            view.displaysPageBreaks = true
            view.pageBreakMargins = UIEdgeInsets(top: 5, left: 5, bottom: 5, right: 5)
        }
        view.accessibilityIdentifier = "studyPDFView"
        configure(view)
        return view
    }
    func updateUIView(_ view: ConceptPDFView, context: Context) {
        configure(view)
    }
    private func configure(_ view: ConceptPDFView) {
        if view.conceptMode != conceptMode { view.conceptMode = conceptMode }
        if view.snippetMode != clipping { view.snippetMode = clipping }
        view.onConcept = onConcept; view.onSnippet = onSnippet
        view.snippetURL = external ?? package.appendingPathComponent(file)
        controller.attach(view)
        controller.load(file: file, package: package, index: index, external: external)
        if external == nil, model.studyPagesRevision == revision, model.page?.id == activePageID {
            controller.syncMarkups(from: model)
        }
    }
}

@MainActor @Observable
final class StudySlideScrollPosition {
    private(set) var progress: CGFloat?
    @ObservationIgnored private weak var scrollView: UIScrollView?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var sampleScheduled = false

    static func scrollView(in view: PDFView) -> UIScrollView? {
        var ancestor = view.documentView?.superview
        while let candidate = ancestor, candidate !== view {
            if let scrollView = candidate as? UIScrollView { return scrollView }
            ancestor = candidate.superview
        }
        return nil
    }
    func bind(to view: PDFView) {
        updateScrollView(Self.scrollView(in: view))
    }

    private func updateScrollView(_ scrollView: UIScrollView?) {
        if self.scrollView !== scrollView {
            self.scrollView = scrollView
            observations.removeAll()
            if let scrollView {
                // Observe PDFKit's scrolling without replacing its delegate.
                observations = [
                    scrollView.observe(\.contentOffset) { [weak self] _, _ in
                        MainActor.assumeIsolated { self?.scheduleSample() }
                    },
                    scrollView.observe(\.contentSize) { [weak self] _, _ in
                        MainActor.assumeIsolated { self?.scheduleSample() }
                    }
                ]
            }
        }
        if let scrollView, scrollView.showsVerticalScrollIndicator {
            scrollView.showsVerticalScrollIndicator = false
        }
        scheduleSample()
    }

    private func verticalRange(in scrollView: UIScrollView) -> ClosedRange<CGFloat>? {
        let insets = scrollView.adjustedContentInset
        let top = -insets.top
        let bottom = scrollView.contentSize.height - scrollView.bounds.height + insets.bottom
        return bottom > top ? top...bottom : nil
    }

    private func scheduleSample() {
        guard !sampleScheduled else { return }
        sampleScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            sampleScheduled = false
            let progress = self.scrollView.flatMap { view in
                self.verticalRange(in: view).map { range in
                    let fraction = (view.contentOffset.y - range.lowerBound) / (range.upperBound - range.lowerBound)
                    return min(1, max(0, fraction))
                }
            }
            if self.progress != progress { self.progress = progress }
        }
    }

    @discardableResult
    func seek(to fraction: CGFloat) -> UIScrollView? {
        guard fraction.isFinite, let scrollView, let range = verticalRange(in: scrollView) else { return nil }
        let y = range.lowerBound + min(1, max(0, fraction)) * (range.upperBound - range.lowerBound)
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: false)
        return scrollView
    }
}

@MainActor
private struct StudySlideScrubber: View {
    let controller: PDFStudyController
    let scroll: StudySlideScrollPosition
    @State private var dragStart: CGFloat?
    @GestureState private var dragging = false

    var body: some View {
        GeometryReader { geometry in
            if let progress = scroll.progress {
                let travel = max(1, geometry.size.height - 44)
                scrubber(progress: progress, travel: travel)
                    .position(x: geometry.size.width / 2, y: 22 + travel * progress)
            }
        }
        .coordinateSpace(name: "studySlideScrubber")
        .frame(width: 44).padding(.trailing, 4)
        .onChange(of: dragging) { _, active in
            if !active { dragStart = nil }
        }
    }

    private func scrubber(progress: CGFloat, travel: CGFloat) -> some View {
        Capsule().fill(Brand.accent)
            .frame(width: dragging ? 7 : 4, height: dragging ? 34 : 24)
            .padding(1).background(.black.opacity(0.5), in: Capsule())
            .animation(.easeOut(duration: 0.12), value: dragging)
            .frame(width: 44, height: 44, alignment: .trailing)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("studySlideScrubber"))
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { gesture in
                    // Holding the thumb to read its number is not navigation.
                    guard dragStart != nil || gesture.translation.height != 0 else { return }
                    let start = dragStart ?? progress
                    dragStart = start
                    controller.seekSlide(to: start + gesture.translation.height / travel, in: scroll, finished: false)
                }
                .onEnded { gesture in
                    if let dragStart {
                        controller.seekSlide(to: dragStart + gesture.translation.height / travel, in: scroll)
                        self.dragStart = nil
                    }
                })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Scorri le slide")
            .accessibilityIdentifier("studySlideScrubber")
            .accessibilityValue("\(controller.currentIndex + 1) di \(controller.pageCount)")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: controller.go(to: controller.currentIndex + 1)
                case .decrement: controller.go(to: controller.currentIndex - 1)
                @unknown default: break
                }
            }
            .overlay(alignment: .trailing) {
                if dragging {
                    Text("\(controller.currentIndex + 1) / \(controller.pageCount)")
                        .font(.caption.monospacedDigit().weight(.medium)).fixedSize()
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .offset(x: -16).accessibilityHidden(true).allowsHitTesting(false)
                }
            }
    }
}

/// Keep scroll updates local to the counter and the slide thumb.
@MainActor
private struct StudyPageCounter: View {
    let controller: PDFStudyController
    let slides: Bool
    @State private var showing = false
    @State private var field = ""
    private var page: Int { controller.currentIndex + 1 }
    private var count: Int { controller.pageCount }
    private var destination: Int? { PageScrubberPosition.pageNumber(field, count: count) }
    private var previousLabel: String { slides ? "Slide precedente" : "Pagina precedente del PDF" }
    private var nextLabel: String { slides ? "Slide successiva" : "Pagina successiva del PDF" }
    private func step(by offset: Int) {
        let target = controller.currentIndex + offset
        guard (0..<count).contains(target) else { return }
        // A step commits immediately. Return must not also commit an older draft.
        field = ""
        controller.go(to: target)
    }
    private func jump() {
        guard let destination else { return }
        showing = false
        controller.go(to: destination)
    }
    var body: some View {
        Button {
            field = ""; showing = true
        } label: {
            Text("\(page)/\(count)").font(.caption.monospacedDigit().weight(.medium))
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(.secondary.opacity(0.12), in: Capsule())
                .frame(minWidth: 44, maxWidth: 78, minHeight: 44).contentShape(Rectangle())
        }
        .disabled(count == 0)
        .accessibilityLabel(slides ? "Vai alla slide" : "Vai alla pagina del PDF")
        .accessibilityValue(count > 0 ? "\(page) di \(count)" : "Caricamento")
        .accessibilityIdentifier("studyPageCounter")
        .accessibilityActions {
            if page > 1 { Button(previousLabel) { step(by: -1) } }
            if page < count { Button(nextLabel) { step(by: 1) } }
        }
        .popover(isPresented: $showing) {
            VStack(spacing: 10) {
                Text(slides ? "Slide \(page) di \(count)" : "Pagina \(page) di \(count)").font(.headline)
                    .accessibilityIdentifier("studyPagePosition")
                HStack(spacing: 6) {
                    Button { step(by: -1) } label: {
                        Image(systemName: "chevron.backward").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.disabled(page <= 1).accessibilityLabel(previousLabel)
                        .accessibilityIdentifier("studyPagePrevious")
                    TextField("1–\(count)", text: $field).keyboardType(.numberPad)
                        .multilineTextAlignment(.center).textFieldStyle(.roundedBorder)
                        .accessibilityLabel(slides ? "Numero della slide" : "Numero di pagina del PDF")
                        .accessibilityHint("Da 1 a \(count)")
                        .accessibilityIdentifier("studyPageNumber").onSubmit { jump() }
                    Button { step(by: 1) } label: {
                        Image(systemName: "chevron.forward").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.disabled(page >= count).accessibilityLabel(nextLabel)
                        .accessibilityIdentifier("studyPageNext")
                }
                Button("Vai", action: jump).buttonStyle(.borderedProminent)
                    .disabled(destination == nil).accessibilityIdentifier("studyPageJump")
            }.padding().frame(width: 244).foregroundStyle(.primary).presentationCompactAdaptation(.popover)
        }
    }
}

@MainActor
struct PDFStudyPanel: View {
    @Bindable var model: EditorViewModel
    var close: () -> Void = {}
    @State private var controller = PDFStudyController()
    @State private var initialIndex = 0
    @State private var selectedFile = ""
    @State private var query = ""
    @State private var importing = false
    @State private var externalURL: URL?
    @State private var slidePDF: URL?
    @State private var slideFallback = false
    @State private var referenceID = UUID()
    @State private var needsSlideRender = false
    @State private var positionWriter = StudyPositionWriter()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showAnimatedObjects = false
    @State private var scoped = false
    @State private var opening: UUID?
    @State private var currentBookmark: Data?
    @State private var conceptMode = false
    @State private var clipping = false
    @State private var searching = false
    @State private var insertion: Task<Void, Never>?
    @State private var insertionID: UUID?
    private var inserting: Bool { insertionID != nil }
    @State private var research: PDFResearchTerm?
    @State private var error: String?
    private static let presentationTypes = ["ppt", "pptx"].compactMap { UTType(filenameExtension: $0) }
    private var showingSlides: Bool { externalURL.map(Self.isPresentation) ?? false }
    private static func isPresentation(_ url: URL) -> Bool {
        ["ppt", "pptx"].contains(url.pathExtension.lowercased())
    }
    private var isExternal: Bool { externalURL?.absoluteString == selectedFile }
    private var files: [String] { model.studyPDFFiles }
    var body: some View {
        VStack(spacing: 0) {
            // Keep the PDF view and its navigation menus mounted throughout a
            // crop, including outlines containing thousands of destinations.
            let busy = clipping || conceptMode || inserting
            header.opacity(busy ? 0 : 1).allowsHitTesting(!busy).accessibilityHidden(busy)
                .overlay { if busy { toolHeader } }
            Divider()
            if searching { searchControls }
            documentView.frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .trailing) {
                    if showingSlides, slidePDF != nil, !clipping, !conceptMode,
                       let scroll = (controller.view as? ConceptPDFView)?.slideScroll {
                        StudySlideScrubber(controller: controller, scroll: scroll)
                            .id(slidePDF)
                    }
                }
                .overlay {
                    if opening != nil {
                        ProgressView("Apro il documento…").padding(12)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)).allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) {
                    if controller.hasSelection && !clipping && !conceptMode && !inserting {
                        selectionCommands
                    }
                }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pdfStudyPanel")
        .onAppear { restorePosition() }
        .onChange(of: query, initial: true) { _, value in controller.search(value) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf] + Self.presentationTypes) { result in
            do { openReference(try result.get()) } catch CocoaError.userCancelled { } catch { self.error = error.localizedDescription }
        }
        .sheet(item: $research) { item in PDFResearchSheet(model: model, term: item.text) }
        .alert(showingSlides ? "PowerPoint" : "PDF", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { controller.capturePosition(); positionWriter.flush() }
        }
        .task(id: insertionID) {
            guard let id = insertionID else { return }
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard insertionID == id else { return }
            cancelSnippet()
            error = "Il ritaglio ha richiesto troppo tempo. Riprova quando la pagina è visibile."
        }
        .onDisappear { cancelSnippet(); opening = nil; releaseReference() }
    }
    private var toolHeader: some View {
        HStack(spacing: 8) {
            if inserting {
                ProgressView().controlSize(.small)
                Text("Inserisco il ritaglio…").lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Button("Annulla") { cancelSnippet() }
                    .frame(minHeight: 44).accessibilityIdentifier("studyCancelInsertion")
            } else {
                Image(systemName: clipping ? "crop" : "sparkle.magnifyingglass")
                Text(clipping ? (showingSlides ? "Trascina sulla slide" : "Trascina sul PDF") : "Cerchia con Pencil")
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Button("Annulla") { clipping = false; conceptMode = false }
                    .frame(minHeight: 44).accessibilityIdentifier("studyCancelTool")
            }
        }.font(.subheadline).padding(.horizontal, 12).frame(height: 44)
    }

    private var header: some View {
        HStack(spacing: 2) {
            Menu {
                Button("Apri PDF o PowerPoint da File", systemImage: "folder") { importing = true }.accessibilityIdentifier("openReferencePDF")
                ForEach(files, id: \.self) { file in
                    Button(URL(fileURLWithPath: file).lastPathComponent) { chooseInternal(file); clipping = false }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "doc.richtext")
                    Text(externalURL?.lastPathComponent ?? (selectedFile.isEmpty ? "Apri documento" : URL(fileURLWithPath: selectedFile).lastPathComponent)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2)
                }.font(.subheadline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.accessibilityIdentifier("studyPDFSource")
            if !selectedFile.isEmpty && (!showingSlides || slidePDF != nil) {
                StudyPageCounter(controller: controller, slides: showingSlides)
                Button { searching.toggle(); if !searching { query = "" } } label: { Image(systemName: "magnifyingglass").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel(searching ? "Chiudi ricerca" : (showingSlides ? "Cerca nelle slide" : "Cerca nel PDF"))
                    .accessibilityIdentifier("studyPDFSearch")
                Button { clipping.toggle(); conceptMode = false } label: { Image(systemName: "crop").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel(showingSlides ? "Ritaglia slide negli appunti" : "Ritaglia PDF negli appunti").accessibilityIdentifier("studyPDFClip")
                    .disabled(selectedFile.isEmpty || inserting || !model.canEditActiveLayer)
                Menu {
                    Button("Seleziona con la Lente", systemImage: "sparkle.magnifyingglass") { clipping = false; conceptMode = true }
                    Menu("Indice", systemImage: "list.bullet.indent") {
                        ForEach(controller.outline) { item in Button(item.label) { controller.openOutline(item.destination) } }
                    }.disabled(controller.outline.isEmpty)
                    Button("Adatta alla larghezza", systemImage: "arrow.left.and.right") { controller.view?.autoScales = true }
                    if externalURL?.pathExtension.lowercased() == "pptx" {
                        Toggle("Mostra gli elementi delle animazioni", isOn: Binding(
                            get: { showAnimatedObjects }, set: { changeAnimationMode($0) }
                        ))
                    }
                    Button("Apri questa pagina nell’editor", systemImage: "arrow.left.to.line") { openCurrentPage() }.disabled(isExternal || selectedFile.isEmpty)
                } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel(showingSlides ? "Azioni slide" : "Azioni PDF")
            }
            Button { controller.capturePosition(); close() } label: { Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Chiudi pannello").accessibilityIdentifier("closeStudyInspector")
        }.buttonStyle(.plain).foregroundStyle(Brand.accent).padding(.horizontal, 8)
    }
    private var selectionCommands: some View {
        HStack {
            Button("Inserisci testo", systemImage: "text.badge.plus", action: insertExcerpt)
                .accessibilityIdentifier("studyPDFInsertText")
                .disabled(!model.canEditActiveLayer)
            Spacer(minLength: 0)
            Menu("Selezione", systemImage: "ellipsis") {
                Button("Copia testo", systemImage: "doc.on.doc") { UIPasteboard.general.string = controller.view?.currentSelection?.string }
                Button("Evidenzia", systemImage: "highlighter") { mark(.highlight) }.disabled(isExternal)
                Button("Sottolinea", systemImage: "underline") { mark(.underline) }.disabled(isExternal)
                Button("Spiega e annota", systemImage: "note.text.badge.plus") { model.lensAsk(text: controller.view?.currentSelection?.string ?? "", fromSidePDF: true) }
                Button("Chiedi alla Lente", systemImage: "sparkle.magnifyingglass") {
                    model.lensAnchor = nil; model.openLens(LensCardRequest(text: controller.view?.currentSelection?.string ?? "", fromSidePDF: true))
                }
                Button("Cerca sul web", systemImage: "globe") { lookup(controller.view?.currentSelection?.string ?? "") }
            }
            Button { controller.view?.currentSelection = nil; controller.hasSelection = false } label: {
                Image(systemName: "xmark").frame(width: 32, height: 32)
            }.accessibilityLabel("Deseleziona testo")
        }.font(.caption).buttonStyle(.bordered).padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)).padding(6)
    }
    private var searchControls: some View {
        let count = controller.matches.count
        let total = String(count) + (controller.moreMatches ? "+" : "")
        let position = controller.matchIndex.map { "\($0 + 1)/\(total)" } ?? total
        let label = controller.moreMatches ? "Risultati, mostrati i primi 200" : "Risultati"
        return HStack(spacing: 2) {
            TextField(showingSlides ? "Cerca nelle slide" : "Cerca nel PDF", text: $query)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("studyPDFQuery")
                .submitLabel(.search).onSubmit { controller.submitSearch(query) }
            if controller.finding { ProgressView().controlSize(.small).accessibilityLabel("Ricerca in corso") }
            Text(position)
                .font(.caption.monospacedDigit()).fixedSize()
                .accessibilityLabel(label).accessibilityValue(position)
                .accessibilityIdentifier("studyPDFResults")
                .padding(.leading, 4)
            Button { controller.showMatch(.previous) } label: {
                Image(systemName: "chevron.up").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Risultato precedente").accessibilityIdentifier("studyPDFPrevious").disabled(count == 0)
            Button { controller.showMatch(.next) } label: {
                Image(systemName: "chevron.down").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Risultato successivo").accessibilityIdentifier("studyPDFNext").disabled(count == 0)
        }.padding(.horizontal, 8)
    }
    @ViewBuilder private var documentView: some View {
        if showingSlides, slidePDF == nil, let externalURL {
            if slideFallback {
                PresentationReader(url: externalURL).id(externalURL)
            } else if needsSlideRender {
                let identity = referenceID
                let mode = showAnimatedObjects
                SlideDocumentRenderer(source: externalURL, showAnimatedObjects: mode) { result in
                    guard identity == referenceID, self.externalURL == externalURL, mode == showAnimatedObjects else { return }
                    switch result {
                    case .success(let file): slidePDF = file
                    case .failure(let reason):
                        slideFallback = true
                        error = reason.localizedDescription + " È disponibile l’anteprima originale."
                    }
                }.opacity(0.01).accessibilityHidden(true)
                    .overlay { ProgressView("Preparo le slide…").controlSize(.small) }
                    .id(identity)
            } else {
                let identity = referenceID
                let mode = showAnimatedObjects
                ProgressView("Apro le slide…").task(id: identity) {
                    let cached = await SlideDocumentRenderer.validCachedFile(for: externalURL, showAnimatedObjects: mode)
                    guard !Task.isCancelled, identity == referenceID, self.externalURL == externalURL, mode == showAnimatedObjects else { return }
                    if let cached { slidePDF = cached } else { needsSlideRender = true }
                }
            }
        } else if !selectedFile.isEmpty {
            StudyPDFView(controller: controller, file: selectedFile, package: model.workspace.package,
                index: initialIndex, model: model,
                revision: isExternal ? 0 : model.studyPagesRevision, activePageID: isExternal ? nil : model.page?.id,
                external: slidePDF ?? (isExternal ? externalURL : nil), presentation: showingSlides,
                conceptMode: conceptMode, clipping: clipping, onSnippet: insertSnippet,
                onConcept: { text in conceptMode = false; model.lensAsk(text: text, fromSidePDF: true) })
                .id(referenceID)
        } else {
            ContentUnavailableView {
                Label("Documento di riferimento", systemImage: "doc")
            } description: { Text("Leggi un PDF accanto al foglio. Seleziona testo o ritaglia un’immagine da inserire negli appunti.") } actions: { Button("Apri PDF o PowerPoint da File") { importing = true }.accessibilityIdentifier("openReferencePDF") }
        }
    }
    private func openCurrentPage() {
        controller.capturePosition()
        guard let id = controller.referencePageID(at: controller.currentIndex),
              let page = model.pages.first(where: { $0.id == id && $0.pdfFile == selectedFile }) else { return }
        Task { await model.select(page) }
    }
    private func cancelSnippet() {
        insertion?.cancel()
        insertion = nil
        insertionID = nil
    }
    private func insertSnippet(_ request: PDFSnippetRequest) {
        clipping = false
        guard !inserting else { return }
        let destination = model.page?.id, owner = model.drawingLayerID
        let id = UUID()
        insertionID = id
        insertion = Task {
            defer {
                if insertionID == id { insertion = nil; insertionID = nil }
            }
            do {
                guard model.page?.id == destination, model.drawingLayerID == owner else { throw CocoaError(.userCancelled) }
                try await model.insertPDFSnippet(request)
            } catch CocoaError.userCancelled {
                guard !Task.isCancelled, insertionID == id else { return }
                self.error = "Il foglio o il livello non è più disponibile per l’inserimento. Riprova il ritaglio quando hai finito di scrivere."
            } catch is CancellationError { }
            catch {
                if !Task.isCancelled, insertionID == id { self.error = error.localizedDescription }
            }
        }
    }
    private func insertExcerpt() {
        guard let view = controller.view, let selection = view.currentSelection, let text = selection.string,
              let source = selection.pages.first, let document = view.document else { return }
        let pdfIndex = document.index(for: source)
        guard pdfIndex != NSNotFound else { return }
        let name = isExternal ? externalURL?.lastPathComponent ?? "PDF" : "PDF"
        let unit = showingSlides ? "slide" : "pagina"
        var element = TextElement(text: "«\(text.prefix(12000))»\n↗ Fonte: \(name) · \(unit) \(pdfIndex + 1)")
        if !isExternal, let pageID = controller.referencePageID(at: pdfIndex) {
            element.pageLink = PageLinkTarget(documentID: model.workspace.documentID, pageID: pageID)
        }
        if !model.insertPDFExcerpt(element) { error = "Termina la modifica in corso e scegli un livello modificabile per inserire l’estratto." }
    }
    private func lookup(_ text: String) {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { error = "Nessun testo selezionabile in questa zona: prova la selezione del PDF o importa il documento per usare l’OCR."; return }
        research = PDFResearchTerm(text: String(term.prefix(120))); error = nil
    }
    private func remember(_ file: String, bookmark: Data?, index: Int) {
        let position = StudyReadingPosition(file: file, bookmark: bookmark, index: index,
                                            showAnimatedObjects: showingSlides ? showAnimatedObjects : nil)
        positionWriter.start(position, notebook: model.workspace.documentID)
        controller.didReadPage = { [positionWriter] file, page in positionWriter.update(file: file, index: page) }
        currentBookmark = bookmark
        initialIndex = index
        selectedFile = file
    }
    private func restorePosition() {
        if let saved = StudyReadingPosition.read(model.workspace.documentID) {
            if let bookmark = saved.bookmark {
                do {
                    var stale = false
                    let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
                    openReference(url, index: saved.index, animatedObjects: saved.showAnimatedObjects ?? false)
                } catch { self.error = "Il documento precedente non è accessibile. Puoi riaprirlo da File." }
                return
            }
            if files.contains(saved.file) { remember(saved.file, bookmark: nil, index: saved.index); return }
        }
        if let file = model.page?.pdfFile ?? files.first { chooseInternal(file) }
    }
    private func chooseInternal(_ file: String) {
        opening = nil
        guard selectedFile != file else { return }
        releaseReference()
        remember(file, bookmark: nil, index: file == model.page?.pdfFile ? model.page?.pdfIndex ?? 0 : 0)
    }
    private func openReference(_ url: URL, index: Int = 0, animatedObjects: Bool = false) {
        let ticket = UUID(), slides = Self.isPresentation(url)
        opening = ticket
        Task { @MainActor in
            var access = url.startAccessingSecurityScopedResource()
            defer {
                if access { url.stopAccessingSecurityScopedResource() }
                if opening == ticket { opening = nil }
            }
            do {
                if slides && url.pathExtension.lowercased() != "pptx" && !QLPreviewController.canPreview(url as NSURL) {
                    throw PDFImportFailure.unreadable
                }
                let prepared = try await Task.detached(priority: .userInitiated) {
                    try PreparedStudyReference.read(url, slides: slides)
                }.value
                guard opening == ticket, !Task.isCancelled else { return }
                releaseReference()
                externalURL = url; scoped = access; access = false
                showAnimatedObjects = slides && animatedObjects
                if let document = prepared.document { controller.preparedExternal = (url, document) }
                if slides && url.pathExtension.lowercased() == "ppt" { slideFallback = true }
                remember(url.absoluteString, bookmark: prepared.bookmark, index: index)
                error = nil
            } catch {
                if opening == ticket { self.error = error.localizedDescription }
            }
        }
    }
    private func changeAnimationMode(_ enabled: Bool) {
        guard let url = externalURL, showingSlides, enabled != showAnimatedObjects else { return }
        controller.capturePosition()
        let index = controller.currentIndex
        resetReader()
        showAnimatedObjects = enabled
        remember(url.absoluteString, bookmark: currentBookmark, index: index)
    }
    private func resetReader() {
        controller.detach()
        positionWriter.flush()
        controller.didReadPage = nil; controller.view = nil; controller.hasSelection = false
        controller.preparedExternal = nil
        controller.search("")
        referenceID = UUID()
        clipping = false; searching = false; conceptMode = false; query = ""
        slidePDF = nil; slideFallback = false; needsSlideRender = false
    }
    private func releaseReference() {
        resetReader()
        if scoped { externalURL?.stopAccessingSecurityScopedResource() }
        scoped = false; externalURL = nil; currentBookmark = nil; selectedFile = ""
    }
    private func mark(_ kind: PDFMarkupKind) {
        guard let selection = controller.view?.currentSelection else { return }
        let marks = controller.markups(kind: kind, pages: model.pages)
        guard !marks.isEmpty else { error = "La selezione non corrisponde a una pagina del quaderno."; return }
        Task {
            if await model.addPDFMarkups(marks), controller.view?.currentSelection === selection {
                controller.view?.currentSelection = nil
                controller.hasSelection = false
            }
        }
    }
}

@MainActor
extension EditorViewModel {
    @discardableResult
    func addPDFMarkups(_ marks: [(UUID, PDFMarkup)]) async -> Bool {
        guard !marks.isEmpty, hasLease, !interactionBusy, !loading, !navigating, !hasActiveStroke else {
            status = "Termina la modifica in corso e riprova."
            return false
        }
        navigating = true
        defer { navigating = false }
        let sourceID = page?.id, owner = drawingLayerID
        guard await flush(), hasLease, page?.id == sourceID, drawingLayerID == owner, !hasActiveStroke else { return false }
        var groups: [UUID: [PDFMarkup]] = [:]
        var cost = 0
        for (id, value) in marks {
            var mark = value
            if id == sourceID { mark.layerID = owner == id ? nil : owner }
            groups[id, default: []].append(mark)
            cost += 256 + mark.text.utf8.count
        }
        do {
            guard history.accepts(cost: cost) else { throw WorkspaceFailure.oversizedImport }
            try await commitStudyMarkups(groups, removing: false)
            let label = marks.first?.1.kind == .underline ? "Sottolinea testo PDF" : "Evidenzia testo PDF"
            history.record(.studyMarks(groups), label: label, cost: cost)
            status = label
            return true
        } catch PageLayerFailure.locked {
            error = "Il livello di destinazione è bloccato o nascosto. Nessuna pagina è stata modificata."
        } catch { self.error = error.localizedDescription }
        return false
    }

    /// Keep the writing surface and its zoom in place even when a selection
    /// spans multiple pages in the reader. Only changed headers return from disk.
    func commitStudyMarkups(_ groups: [UUID: [PDFMarkup]], removing: Bool) async throws {
        var revisions: [UUID: Int] = [:]
        for id in groups.keys { revisions[id] = storedPage(id)?.revision }
        let changed = try await workspace.applyStudyMarkups(groups, removing: removing, expectedRevisions: revisions)
        for saved in changed {
            if let live = page, live.id == saved.id {
                var current = live
                current.pdfMarkups = saved.pdfMarkups
                current.revision = saved.revision; current.lastEditedAt = saved.lastEditedAt
                page = current
            }
        }
        updateStoredPages(changed)
        scheduleMaintenance()
    }
}

private struct PresentationReader: UIViewControllerRepresentable {
    let url: URL
    final class Source: NSObject, QLPreviewControllerDataSource {
        let url: NSURL
        init(_ url: URL) { self.url = url as NSURL }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url }
    }
    func makeCoordinator() -> Source { Source(url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
}
