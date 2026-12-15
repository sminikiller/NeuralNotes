import SwiftUI
import PDFKit
import QuickLook
import Observation
import PencilKit
import UniformTypeIdentifiers
import NeuralNotesCore

/// Local reading position. External documents remain in Files and retain their provider authorization.
private struct StudyReadingPosition: Codable {
    let file: String
    let bookmark: Data?
    var index: Int
    static func key(_ notebook: UUID) -> String { "NeuralNotes.studyPDF." + notebook.uuidString }
    static func read(_ notebook: UUID) -> Self? {
        guard let data = UserDefaults.standard.data(forKey: key(notebook)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    func save(_ notebook: UUID) {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key(notebook)) }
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
    @objc private func pageChanged(_ notification: Notification) { capturePosition() }
    func capturePosition() {
        guard !installingDocument, let file, let view, let page = view.currentPage, let document = view.document else { return }
        let index = document.index(for: page)
        if index >= 0 && index < document.pageCount {
            if currentIndex != index { currentIndex = index; didReadPage?(file, index) }
        }
    }
    func go(to index: Int) {
        guard index >= 0, index < pageCount, let view, let page = view.document?.page(at: index) else { return }
        view.go(to: page); capturePosition()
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
    func syncMarkups(_ pages: [PageSnapshot]) {
        guard let document = view?.document, let file else { return }
        let references = pages.filter { $0.pdfFile == file && !($0.pdfMarkups ?? []).isEmpty }
        let current = Dictionary(references.compactMap { page -> (Int, [PDFMarkup])? in
            guard let index = page.pdfIndex else { return nil }; return (index, page.pdfMarkups ?? [])
        }, uniquingKeysWith: { _, last in last })
        guard current != appliedMarkups else { return }
        let indices = Set(current.keys).union(appliedMarkups.keys)
        let previous = appliedMarkups; appliedMarkups = current
        for index in indices where current[index] != previous[index] {
            markupPageVisits += 1
            guard let source = document.page(at: index) else { continue }
            for annotation in source.annotations where annotation.userName == annotationOwner { source.removeAnnotation(annotation) }
            guard let reference = source.pageRef,
                  let page = pages.first(where: { $0.pdfFile == file && $0.pdfIndex == index }) else { continue }
            let inverse = reference.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: page.width, height: page.height), rotate: 0, preserveAspectRatio: true)
                .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: page.height)).inverted()
            for markup in page.pdfMarkups ?? [] {
                let box = CGRect(x: markup.x, y: markup.y, width: markup.width, height: markup.height).applying(inverse)
                let annotation = PDFAnnotation(bounds: box, forType: markup.kind == .highlight ? .highlight : .underline, withProperties: nil)
                annotation.userName = annotationOwner
                if markup.wordHighlight == true {
                    let color = markup.color ?? .yellow
                    annotation.color = UIColor(red: color.red, green: color.green, blue: color.blue, alpha: markup.opacity ?? 0.25)
                } else { annotation.color = markup.kind == .highlight ? .systemYellow : .systemRed }
                source.addAnnotation(annotation)
            }
        }
    }
    @ObservationIgnored private var appliedMarkups: [Int: [PDFMarkup]] = [:]
    func detach() {
        capturePosition()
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
        // A manual selection may have replaced the last navigated result.
        if let searchSelection, view?.currentSelection === searchSelection {
            view?.currentSelection = nil
            hasSelection = false
        }
        searchSelection = nil; matchIndex = nil; moreMatches = false
        searchedDocument = nil; finding = false; matches = []; view?.highlightedSelections = nil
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
        view.setCurrentSelection(selection, animate: true)
        searchSelection = view.currentSelection
        view.go(to: selection)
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
        self.file = file; appliedMarkups = [:]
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
        if let page = view.document?.page(at: min(max(0, index), max(0, (view.document?.pageCount ?? 1) - 1))) { view.go(to: page) }
        scheduleSearch()
    }
    func markups(kind: PDFMarkupKind, pages: [PageSnapshot]) -> [(UUID, PDFMarkup)] {
        guard let view, let selection = view.currentSelection, let document = view.document, let file else { return [] }
        var result: [(UUID, PDFMarkup)] = []
        for line in selection.selectionsByLine() {
            for source in line.pages {
                let index = document.index(for: source)
                guard let page = pages.first(where: { $0.pdfFile == file && $0.pdfIndex == index }), let reference = source.pageRef else { continue }
                let transform = reference.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: page.width, height: page.height), rotate: 0, preserveAspectRatio: true)
                    .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: page.height))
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
    let pages: [PageSnapshot]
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
        view.conceptMode = conceptMode; view.onConcept = onConcept
        view.snippetMode = clipping; view.snippetURL = external ?? package.appendingPathComponent(file); view.onSnippet = onSnippet
        view.accessibilityIdentifier = "studyPDFView"; controller.attach(view); controller.load(file: file, package: package, index: index, external: external); controller.syncMarkups(pages)
        return view
    }
    func updateUIView(_ view: ConceptPDFView, context: Context) {
        view.conceptMode = conceptMode; view.onConcept = onConcept
        view.snippetMode = clipping; view.snippetURL = external ?? package.appendingPathComponent(file); view.onSnippet = onSnippet
        controller.attach(view); controller.load(file: file, package: package, index: index, external: external); controller.syncMarkups(pages)
    }
}

@MainActor @Observable
final class StudySlideScrollPosition {
    private(set) var progress: CGFloat?
    @ObservationIgnored private weak var scrollView: UIScrollView?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var sampleScheduled = false

    func bind(to view: PDFView) {
        var ancestor = view.documentView?.superview
        while let candidate = ancestor, candidate !== view {
            if let scrollView = candidate as? UIScrollView {
                updateScrollView(scrollView)
                return
            }
            ancestor = candidate.superview
        }
        updateScrollView(nil)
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

    func seek(to fraction: CGFloat) {
        guard let scrollView, let range = verticalRange(in: scrollView) else { return }
        let y = range.lowerBound + min(1, max(0, fraction)) * (range.upperBound - range.lowerBound)
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: false)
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
                    let start = dragStart ?? progress
                    dragStart = start
                    scroll.seek(to: start + gesture.translation.height / travel)
                }
                .onEnded { gesture in
                    if let dragStart {
                        scroll.seek(to: dragStart + gesture.translation.height / travel)
                        self.dragStart = nil
                    }
                })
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
    @State private var showAnimatedObjects = false
    @State private var scoped = false
    @State private var conceptMode = false
    @State private var clipping = false
    @State private var searching = false
    @State private var inserting = false
    @State private var research: PDFResearchTerm?
    @State private var error: String?
    private static let presentationTypes = ["ppt", "pptx"].compactMap { UTType(filenameExtension: $0) }
    private var showingSlides: Bool { externalURL.map(Self.isPresentation) ?? false }
    private static func isPresentation(_ url: URL) -> Bool {
        ["ppt", "pptx"].contains(url.pathExtension.lowercased())
    }
    private var isExternal: Bool { externalURL?.absoluteString == selectedFile }
    private var files: [String] { Array(Set(model.pages.compactMap(\.pdfFile))).sorted() }
    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if searching { searchControls }
            if clipping || conceptMode {
                HStack {
                    Text(clipping ? "Trascina un rettangolo sul PDF: verrà inserito come immagine nel foglio." : "Cerchia o sottolinea con Pencil per scegliere un termine.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Annulla") { clipping = false; conceptMode = false }
                }.padding(8)
            }
            documentView.frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .trailing) {
                    if showingSlides, slidePDF != nil, !clipping, !conceptMode,
                       let scroll = (controller.view as? ConceptPDFView)?.slideScroll {
                        StudySlideScrubber(controller: controller, scroll: scroll)
                            .id(slidePDF)
                    }
                }
            if controller.hasSelection { selectionCommands }
            if inserting { ProgressView("Inserimento ritaglio…").font(.caption).padding(6) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pdfStudyPanel")
        .onAppear { restorePosition() }
        .onChange(of: query, initial: true) { _, value in controller.search(value) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf] + Self.presentationTypes) { result in
            do { try openReference(result.get()); clipping = false } catch CocoaError.userCancelled { } catch { self.error = error.localizedDescription }
        }
        .sheet(item: $research) { item in PDFResearchSheet(model: model, term: item.text) }
        .alert("PDF", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
        .onDisappear { controller.detach(); releaseReference() }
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
                }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            }.accessibilityIdentifier("studyPDFSource")
            if !showingSlides || slidePDF != nil {
            Button { searching.toggle(); if !searching { query = "" } } label: { Image(systemName: "magnifyingglass").frame(width: 38, height: 44) }
                .accessibilityLabel(searching ? "Chiudi ricerca" : (showingSlides ? "Cerca nelle slide" : "Cerca nel PDF"))
                .accessibilityIdentifier("studyPDFSearch")
            Button { clipping.toggle(); conceptMode = false } label: { Image(systemName: "crop").frame(width: 38, height: 44).background(clipping ? Brand.accent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8)) }
                .accessibilityLabel("Ritaglia PDF negli appunti").accessibilityIdentifier("studyPDFClip")
                .disabled(selectedFile.isEmpty || inserting || !model.canEditActiveLayer)
            Menu {
                Toggle("Seleziona con la Lente", isOn: $conceptMode).onChange(of: conceptMode) { _, active in if active { clipping = false } }
                Menu("Indice", systemImage: "list.bullet.indent") {
                    ForEach(controller.outline) { item in Button(item.label) { controller.view?.go(to: item.destination) } }
                }.disabled(controller.outline.isEmpty)
                Button("Adatta alla larghezza", systemImage: "arrow.left.and.right") { controller.view?.autoScales = true }
                if externalURL?.pathExtension.lowercased() == "pptx" {
                    if controller.pageCount > 0 {
                        Text("Slide \(controller.currentIndex + 1) di \(controller.pageCount)")
                        Button("Slide precedente", systemImage: "chevron.up") { controller.go(to: controller.currentIndex - 1) }
                            .disabled(controller.currentIndex == 0)
                        Button("Slide successiva", systemImage: "chevron.down") { controller.go(to: controller.currentIndex + 1) }
                            .disabled(controller.currentIndex + 1 == controller.pageCount)
                    }
                    Toggle("Mostra gli elementi delle animazioni", isOn: $showAnimatedObjects)
                        .onChange(of: showAnimatedObjects) { _, _ in
                            guard let url = externalURL else { return }
                            controller.capturePosition()
                            do { try openReference(url, index: controller.currentIndex) }
                            catch { self.error = error.localizedDescription }
                        }
                }
                Button("Apri questa pagina nell’editor", systemImage: "arrow.left.to.line") { openCurrentPage() }.disabled(isExternal || selectedFile.isEmpty)
            } label: { Image(systemName: "ellipsis.circle").frame(width: 38, height: 44) }
                .accessibilityLabel("Azioni PDF")
            }
            Button { controller.capturePosition(); close() } label: { Image(systemName: "xmark").frame(width: 38, height: 44) }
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
        }.font(.caption).buttonStyle(.bordered).padding(8).background(.bar)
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
            } else {
                SlideDocumentRenderer(source: externalURL, showAnimatedObjects: showAnimatedObjects) { result in
                    guard self.externalURL == externalURL else { return }
                    switch result {
                    case .success(let file): slidePDF = file
                    case .failure(let reason):
                        slideFallback = true
                        error = reason.localizedDescription + " È disponibile l’anteprima originale."
                    }
                }.opacity(0.01).accessibilityHidden(true)
                    .overlay { ProgressView("Preparo le slide…").controlSize(.small) }
                    .id(externalURL.absoluteString + String(showAnimatedObjects))
            }
        } else if !selectedFile.isEmpty {
            StudyPDFView(controller: controller, file: selectedFile, package: model.workspace.package,
                index: initialIndex, pages: model.pages, external: slidePDF ?? (isExternal ? externalURL : nil), presentation: showingSlides,
                conceptMode: conceptMode, clipping: clipping, onSnippet: insertSnippet,
                onConcept: { text in conceptMode = false; model.lensAsk(text: text, fromSidePDF: true) })
                .id(slidePDF?.absoluteString ?? selectedFile)
        } else {
            ContentUnavailableView {
                Label("Documento di riferimento", systemImage: "doc")
            } description: { Text("Leggi un PDF accanto al foglio. Seleziona testo o ritaglia un’immagine da inserire negli appunti.") } actions: { Button("Apri PDF o PowerPoint da File") { importing = true }.accessibilityIdentifier("openReferencePDF") }
        }
    }
    private func openCurrentPage() {
        guard let view = controller.view, let source = view.currentPage, let document = view.document,
              let page = model.pages.first(where: { $0.pdfFile == selectedFile && $0.pdfIndex == document.index(for: source) }) else { return }
        Task { await model.select(page) }
    }
    private func insertSnippet(_ request: PDFSnippetRequest) {
        clipping = false
        guard !inserting else { return }
        inserting = true
        Task {
            defer { inserting = false }
            do { try await model.insertPDFSnippet(request) }
            catch { self.error = error.localizedDescription }
        }
    }
    private func insertExcerpt() {
        guard let view = controller.view, let selection = view.currentSelection, let text = selection.string,
              let source = selection.pages.first, let document = view.document else { return }
        let pdfIndex = document.index(for: source)
        guard pdfIndex != NSNotFound else { return }
        let name = isExternal ? externalURL?.lastPathComponent ?? "PDF" : "PDF"
        var element = TextElement(text: "«\(text.prefix(12000))»\n↗ Fonte: \(name) · pagina \(pdfIndex + 1)")
        if !isExternal, let page = model.pages.first(where: { $0.pdfFile == selectedFile && $0.pdfIndex == pdfIndex }) {
            element.pageLink = PageLinkTarget(documentID: model.workspace.documentID, pageID: page.id)
        }
        model.mutatePage("Inserisci estratto PDF") { $0.texts.append(element) }
    }
    private func lookup(_ text: String) {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { error = "Nessun testo selezionabile in questa zona: prova la selezione del PDF o importa il documento per usare l’OCR."; return }
        research = PDFResearchTerm(text: String(term.prefix(120))); error = nil
    }
    private func remember(_ file: String, bookmark: Data?, index: Int) {
        let notebook = model.workspace.documentID
        var position = StudyReadingPosition(file: file, bookmark: bookmark, index: index)
        position.save(notebook)
        controller.didReadPage = { source, current in
            guard source == file, current != position.index else { return }
            position.index = current
            position.save(notebook)
        }
        initialIndex = index
        selectedFile = file
    }
    private func restorePosition() {
        if let saved = StudyReadingPosition.read(model.workspace.documentID) {
            if let bookmark = saved.bookmark {
                do {
                    var stale = false
                    let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
                    try openReference(url, index: saved.index)
                } catch { self.error = "Il PDF precedente non è accessibile. Puoi riaprirlo da File." }
                return
            }
            if files.contains(saved.file) { remember(saved.file, bookmark: nil, index: saved.index); return }
        }
        if let file = model.page?.pdfFile ?? files.first { chooseInternal(file) }
    }
    private func chooseInternal(_ file: String) {
        guard selectedFile != file else { return }
        releaseReference()
        remember(file, bookmark: nil, index: file == model.page?.pdfFile ? model.page?.pdfIndex ?? 0 : 0)
    }
    private func openReference(_ url: URL, index: Int = 0) throws {
        let access = url.startAccessingSecurityScopedResource()
        let slides = Self.isPresentation(url)
        let document = slides ? nil : PDFDocument(url: url)
        guard slides ? QLPreviewController.canPreview(url as NSURL) : (document?.isLocked == false && (document?.pageCount ?? 0) > 0) else {
            if access { url.stopAccessingSecurityScopedResource() }; throw PDFImportFailure.unreadable
        }
        let bookmark: Data
        do { bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) }
        catch { if access { url.stopAccessingSecurityScopedResource() }; throw error }
        releaseReference(); externalURL = url; scoped = access
        if let document { controller.preparedExternal = (url, document) }
        if slides {
            if let cached = SlideDocumentRenderer.cachedFile(for: url, showAnimatedObjects: showAnimatedObjects), FileManager.default.fileExists(atPath: cached.path),
               let pdf = PDFDocument(url: cached), pdf.pageCount > 0 {
                slidePDF = cached; controller.preparedExternal = (cached, pdf)
            }
            controller.detach(); controller.view = nil; controller.hasSelection = false
            clipping = false; searching = false; conceptMode = false; query = ""
        }
        remember(url.absoluteString, bookmark: bookmark, index: index); error = nil
    }
    private func releaseReference() {
        if scoped { externalURL?.stopAccessingSecurityScopedResource() }
        slidePDF = nil; slideFallback = false
        scoped = false; externalURL = nil; controller.preparedExternal = nil
    }
    private func mark(_ kind: PDFMarkupKind) {
        let marks = controller.markups(kind: kind, pages: model.pages)
        Task { await model.addPDFMarkups(marks) }
    }
}

@MainActor
extension EditorViewModel {
    func addPDFMarkups(_ marks: [(UUID, PDFMarkup)]) async {
        guard hasLease, !interactionBusy, !navigating, await flush() else { return }
        navigating = true; defer { navigating = false }
        do {
            let groups = Dictionary(grouping: marks, by: { $0.0 })
            for (id, values) in groups {
                guard var target = try await workspace.pages().first(where: { $0.id == id }) else { continue }
                let before = EditorContentState(page: target, drawing: nil)
                target.pdfMarkups = (target.pdfMarkups ?? []) + values.map(\.1)
                target.revision += 1
                let bytes = try await workspace.drawing(target) ?? PKDrawing().dataRepresentation()
                let saved = try await workspace.save(target, drawing: bytes)
                history.record(.content(before, EditorContentState(page: saved, drawing: nil)), label: "Evidenzia testo PDF")
                if page?.id == saved.id { page = saved }
            }
            pages = try await workspace.pages(); scheduleMaintenance()
        } catch { self.error = error.localizedDescription }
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
