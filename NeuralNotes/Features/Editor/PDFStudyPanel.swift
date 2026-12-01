import SwiftUI
import PDFKit
import QuickLook
import WebKit
import CryptoKit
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
    var matches: [PDFSelection] = []
    var finding = false
    private(set) var currentIndex = 0
    private(set) var pageCount = 0
    @ObservationIgnored private(set) var markupPageVisits = 0
    @ObservationIgnored private var searchTerm = ""
    @ObservationIgnored private weak var searchedDocument: PDFDocument?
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
                self?.hasSelection = view?.currentSelection != nil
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
        searchedDocument?.cancelFindString()
        NotificationCenter.default.removeObserver(self, name: .PDFDocumentDidFindMatch, object: nil)
        NotificationCenter.default.removeObserver(self, name: .PDFDocumentDidEndFind, object: nil)
        searchedDocument = nil; finding = false; matches = []; view?.highlightedSelections = nil
    }
    func search(_ query: String) {
        searchTerm = String(query.prefix(200)); stopSearch()
        guard searchTerm.count >= 2, let document = view?.document else { return }
        searchedDocument = document; finding = true
        NotificationCenter.default.addObserver(self, selector: #selector(found(_:)), name: .PDFDocumentDidFindMatch, object: document)
        NotificationCenter.default.addObserver(self, selector: #selector(ended(_:)), name: .PDFDocumentDidEndFind, object: document)
        document.beginFindString(searchTerm, withOptions: [.caseInsensitive, .diacriticInsensitive])
    }
    @objc private func found(_ notification: Notification) {
        guard let document = notification.object as? PDFDocument, document === searchedDocument,
              let selection = notification.userInfo?["PDFDocumentFoundSelection"] as? PDFSelection else { return }
        guard matches.count < 200 else { document.cancelFindString(); finding = false; return }
        selection.color = .systemOrange.withAlphaComponent(0.45); matches.append(selection)
        view?.highlightedSelections = matches
    }
    @objc private func ended(_ notification: Notification) { if (notification.object as? PDFDocument) === searchedDocument { finding = false } }
    func load(file: String, package: URL, index: Int, external: URL? = nil) {
        guard let view, self.file != file || view.document == nil else { return }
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
        search(searchTerm)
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

@MainActor
struct PDFStudyPanel: View {
    @Bindable var model: EditorViewModel
    var close: () -> Void = {}
    @State private var controller = PDFStudyController()
    @State private var initialIndex = 0
    @State private var selectedFile = ""
    @State private var query = ""
    @State private var matchIndex = 0
    @State private var importing = false
    @State private var externalURL: URL?
    @State private var slidePDF: URL?
    @State private var slideFallback = false
    @State private var showAnimatedObjects = false
    @State private var scrubSlide: Int?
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
            if searching { searchControls.padding(.vertical, 6) }
            if clipping || conceptMode {
                HStack {
                    Text(clipping ? "Trascina un rettangolo sul PDF: verrà inserito come immagine nel foglio." : "Cerchia o sottolinea con Pencil per scegliere un termine.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Annulla") { clipping = false; conceptMode = false }
                }.padding(8)
            }
            HStack(spacing: 0) {
                documentView.frame(maxWidth: .infinity, maxHeight: .infinity)
                if showingSlides, slidePDF != nil, controller.pageCount > 1 { slideScrubber }
            }
            if showingSlides, slidePDF != nil, controller.pageCount > 0 { slideCount }
            if controller.hasSelection { selectionCommands }
            if inserting { ProgressView("Inserimento ritaglio…").font(.caption).padding(6) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pdfStudyPanel")
        .onAppear { restorePosition() }
        .task(id: selectedFile + "|" + query) {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            matchIndex = 0; controller.search(query)
        }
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
                .accessibilityLabel(showingSlides ? "Cerca nelle slide" : "Cerca nel PDF")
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
                    Toggle("Mostra anche gli elementi animati", isOn: $showAnimatedObjects)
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
    private var slideCount: some View {
        HStack {
            Button("Slide precedente", systemImage: "chevron.up") { controller.go(to: controller.currentIndex - 1) }
                .disabled(controller.currentIndex == 0)
            Text("Slide \((scrubSlide ?? controller.currentIndex) + 1) di \(controller.pageCount)")
                .font(.caption.monospacedDigit()).frame(maxWidth: .infinity)
                .accessibilityIdentifier("studySlideCount")
            Button("Slide successiva", systemImage: "chevron.down") { controller.go(to: controller.currentIndex + 1) }
                .disabled(controller.currentIndex + 1 == controller.pageCount)
        }.labelStyle(.iconOnly).buttonStyle(.plain)
            .padding(.horizontal, 14).frame(height: 40).background(.bar)
    }
    private var slideScrubber: some View {
        GeometryReader { geometry in
            let end = max(1, controller.pageCount - 1)
            let span = max(1, geometry.size.height - 24)
            let current = scrubSlide ?? controller.currentIndex
            let y = 12 + span * CGFloat(current) / CGFloat(end)
            ZStack(alignment: .top) {
                Capsule().fill(.secondary.opacity(0.35)).frame(width: 3, height: span).offset(y: 12)
                Capsule().fill(Brand.accent).frame(width: 8, height: 24).position(x: geometry.size.width / 2, y: y)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged {
                    let fraction = min(1, max(0, ($0.location.y - 12) / span))
                    scrubSlide = Int((fraction * CGFloat(end)).rounded())
                }.onEnded { _ in
                    if let scrubSlide { controller.go(to: scrubSlide) }
                    scrubSlide = nil
                })
        }.frame(width: 28).background(.bar)
            .accessibilityElement(children: .ignore).accessibilityLabel("Scorri le slide")
            .accessibilityValue("\(controller.currentIndex + 1) di \(controller.pageCount)")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: controller.go(to: controller.currentIndex + 1)
                case .decrement: controller.go(to: controller.currentIndex - 1)
                @unknown default: break
                }
            }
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
        HStack {
            TextField(showingSlides ? "Cerca nelle slide" : "Cerca nel PDF", text: $query).textFieldStyle(.roundedBorder)
            if controller.finding { ProgressView().controlSize(.small) }
            Text("\(controller.matches.count)").font(.caption.monospacedDigit())
            Button("Precedente", systemImage: "chevron.up") { showMatch(-1) }.labelStyle(.iconOnly).disabled(controller.matches.isEmpty)
            Button("Successivo", systemImage: "chevron.down") { showMatch(1) }.labelStyle(.iconOnly).disabled(controller.matches.isEmpty)
        }.padding(.horizontal, 8)
    }
    @ViewBuilder private var documentView: some View {
        if showingSlides, slidePDF == nil, let externalURL {
            if slideFallback {
                PresentationReader(url: externalURL).id(externalURL)
            } else {
                SlidePrintReader(url: externalURL, showAnimatedObjects: showAnimatedObjects) { result in
                    guard self.externalURL == externalURL else { return }
                    switch result {
                    case .success(let file): slidePDF = file
                    case .failure: slideFallback = true; error = "iPadOS non riesce a preparare questa presentazione per lo studio. È disponibile l’anteprima originale."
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
    private func showMatch(_ delta: Int) {
        guard !controller.matches.isEmpty else { return }
        matchIndex = (matchIndex + delta + controller.matches.count) % controller.matches.count
        let selection = controller.matches[matchIndex]; controller.view?.setCurrentSelection(selection, animate: true); controller.view?.go(to: selection)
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
            if let cached = SlidePrintReader.cachedFile(for: url, showAnimatedObjects: showAnimatedObjects), FileManager.default.fileExists(atPath: cached.path),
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

/// Use the local Office print representation so PDFKit can address pages, text and crop coordinates.
@MainActor
private struct SlidePrintReader: UIViewRepresentable {
    let url: URL
    let showAnimatedObjects: Bool
    let finish: (Result<URL, Error>) -> Void
    static func cachedFile(for url: URL, showAnimatedObjects: Bool) -> URL? {
        guard let metadata = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = metadata.contentModificationDate, let size = metadata.fileSize else { return nil }
        let key = "static-study-v2|" + url.absoluteString + "|" + String(date.timeIntervalSince1970) + "|" + String(size) + "|" + String(showAnimatedObjects)
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.temporaryDirectory.appendingPathComponent("slides-" + digest + ".pdf")
    }
    func makeCoordinator() -> Coordinator { Coordinator(url: url, showAnimatedObjects: showAnimatedObjects, finish: finish) }
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        context.coordinator.load(into: view)
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.cancel(); view.navigationDelegate = nil; view.stopLoading()
    }
    final class Coordinator: NSObject, WKNavigationDelegate {
        let url: URL
        let showAnimatedObjects: Bool
        let finish: (Result<URL, Error>) -> Void
        private var task: Task<Void, Never>?
        private var temporaryCopy: StaticPresentation.Result?
        init(url: URL, showAnimatedObjects: Bool, finish: @escaping (Result<URL, Error>) -> Void) {
            self.url = url; self.showAnimatedObjects = showAnimatedObjects; self.finish = finish
        }
        func load(into webView: WKWebView) {
            task = Task {
                let source = url, allObjects = showAnimatedObjects
                let worker = Task.detached(priority: .userInitiated) {
                    try? StaticPresentation.prepare(source, showAnimatedObjects: allObjects)
                }
                let copy = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled else {
                    if let copy { try? FileManager.default.removeItem(at: copy.url) }
                    return
                }
                temporaryCopy = copy
                let input = copy?.url ?? source
                webView.loadFileURL(input, allowingReadAccessTo: input)
            }
        }
        func cancel() {
            task?.cancel()
            if let temporaryCopy { try? FileManager.default.removeItem(at: temporaryCopy.url) }
            temporaryCopy = nil
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url == (temporaryCopy?.url ?? url) ? .allow : .cancel)
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(PDFImportFailure.unreadable)) }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            task?.cancel()
            task = Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled else { return }
                webView.layoutIfNeeded()
                let renderer = SlidePageRenderer(size: temporaryCopy?.paperSize ?? CGSize(width: 960, height: 540))
                renderer.addPrintFormatter(webView.viewPrintFormatter(), startingAtPageAt: 0)
                let count = renderer.numberOfPages
                guard count > 0 else { finish(.failure(PDFImportFailure.unreadable)); return }
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
                do {
                    try UIGraphicsPDFRenderer(bounds: renderer.paperRect).writePDF(to: file) { context in
                        renderer.prepare(forDrawingPages: NSRange(location: 0, length: count))
                        for index in 0..<count {
                            context.beginPage()
                            renderer.drawPage(at: index, in: renderer.paperRect)
                        }
                    }
                    guard PDFDocument(url: file)?.pageCount == count else { throw PDFImportFailure.unreadable }
                    if let cached = SlidePrintReader.cachedFile(for: url, showAnimatedObjects: showAnimatedObjects) {
                        let manager = FileManager.default
                        if manager.fileExists(atPath: cached.path) { _ = try manager.replaceItemAt(cached, withItemAt: file) }
                        else { try manager.moveItem(at: file, to: cached) }
                        finish(.success(cached))
                    } else { finish(.success(file)) }
                } catch { try? FileManager.default.removeItem(at: file); finish(.failure(error)) }
            }
        }
    }
    private final class SlidePageRenderer: UIPrintPageRenderer {
        let size: CGSize
        init(size: CGSize) { self.size = size; super.init() }
        override var paperRect: CGRect { CGRect(origin: .zero, size: size) }
        override var printableRect: CGRect { paperRect }
    }
}
