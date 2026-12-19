import SwiftUI
import NeuralNotesCore

@MainActor
struct DocumentSearchPanel: View {
    let model: EditorViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    private struct SearchKey: Equatable {
        let request: LibrarySearchRequest
        let semantic: Bool
        let indexVersion: Int
    }
    private struct Response {
        let key: SearchKey
        let hits: [IndexedChunk]
        let failure: String?
    }
    @State private var response: Response?
    @State private var kind: SearchContentKind?
    @State private var indexVersion = 0
    @State private var attachments: [Attachment] = []
    @State private var error: String?
    @State private var shareURL: URL?
    @State private var sharing = false
    @State private var semantic = false
    @State private var indexing: String?

    private var searchKey: SearchKey? {
        guard let request = LibrarySearchRequest(inDocument: query, kind: semantic ? nil : kind) else { return nil }
        return SearchKey(request: request, semantic: semantic, indexVersion: indexVersion)
    }

    var body: some View {
        let key = searchKey
        NavigationStack {
            List {
                if let indexing { Section { HStack { ProgressView(); Text(indexing).font(.caption) } } }
                Section {
                    Toggle("Cerca per significato con il modello locale", isOn: $semantic)
                    if semantic { Text("Usa gli embedding italiani disponibili nel sistema. La disponibilità dipende dai modelli installati.").font(.caption) }
                }
                if let key, indexVersion > 0 || error == nil { searchResults(for: key) }
                Section("Allegati originali") {
                    ForEach(attachments) { attachment in
                        Button(attachment.originalName, systemImage: "paperclip") {
                            Task {
                                do { shareURL = try await model.workspace.url(attachment.file); sharing = true }
                                catch { self.error = error.localizedDescription }
                            }
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Ricerca e allegati")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Testo, OCR, PDF e trascrizioni")
            .task(id: key) { await search(key) }
            .task { await prepare() }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Chiudi") { dismiss() } } }
            .sheet(isPresented: $sharing) { if let shareURL { ShareDocument(url: shareURL) } }
        }
    }

    @ViewBuilder private func searchResults(for key: SearchKey) -> some View {
        Section("Risultati nel documento") {
            if !key.semantic {
                Picker("Contenuto", selection: $kind) {
                    Text("Tutto").tag(nil as SearchContentKind?)
                    ForEach(SearchContentKind.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }.pickerStyle(.menu).accessibilityIdentifier("documentSearchFilter")
            }
            if let response, response.key == key {
                if let failure = response.failure {
                    Text(failure).foregroundStyle(.red)
                } else if response.hits.isEmpty {
                    if indexing != nil {
                        Text("Nessun risultato nelle pagine già lette.").foregroundStyle(.secondary)
                    } else if key.request.kind != nil {
                        Button("Nessun risultato. Cerca in tutti i contenuti") { kind = nil }
                            .accessibilityIdentifier("documentSearchClearFilter")
                    } else {
                        Text("Nessun risultato. Per cercare nella grafia esegui l’OCR.").foregroundStyle(.secondary)
                    }
                } else {
                    if !key.semantic && response.hits.count == 200 {
                        Text("Primi 200 risultati. Restringi la ricerca con il filtro Contenuto.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(response.hits.indices, id: \.self) { index in
                        let hit = response.hits[index]
                        Button {
                            guard key == searchKey else { return }
                            Task { await navigate(hit, key: key) }
                        } label: {
                            VStack(alignment: .leading) {
                                SearchResultText(text: hit.text, query: key.request.text)
                                Text(resultLocation(hit))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.accessibilityIdentifier("documentSearchHit-\(index)")
                    }
                }
            } else {
                ProgressView("Ricerca nel quaderno…")
            }
        }
    }

    /// Opens with the words picked with the Lens, and reads once the text layer of the
    /// PDF pages that were not read at import, so numbers, names and terms are found.
    private func prepare() async {
        if let pending = model.pendingSearchQuery { model.pendingSearchQuery = nil; query = pending }
        guard await model.flush() else {
            error = model.error ?? "Impossibile salvare la pagina prima della ricerca."
            return
        }
        // Load attachments once. Opening the panel without typing should not
        // read and filter the entire notebook's search index.
        do { attachments = try await model.workspace.catalog().attachments }
        catch { self.error = error.localizedDescription }
        indexVersion += 1
        var batch: [(pageID: UUID, revision: Int, text: String)] = []
        var storedPages = 0
        defer {
            indexing = nil
            if storedPages > 0 { indexVersion += 1 }
        }
        do {
            let missing = try await model.workspace.pagesNeedingPDFText()
            for (number, page) in missing.enumerated() {
                try Task.checkCancellation()
                indexing = "Leggo il testo del PDF: pagina \(number + 1) di \(missing.count)…"
                let text = try await DocumentServices.pdfText(page: page, workspace: model.workspace)
                // A successful empty probe is remembered, while scans remain eligible for OCR.
                batch.append((page.id, page.revision, text.trimmingCharacters(in: .whitespacesAndNewlines)))
                if batch.count >= 50 { storedPages += try await model.workspace.storePDFText(batch); batch = [] }
            }
            if !batch.isEmpty { storedPages += try await model.workspace.storePDFText(batch) }
        } catch is CancellationError {
            // Completed batches persist; the next opening resumes the rest.
        } catch {
            self.error = "Lettura PDF non completata: \(error.localizedDescription). Riapri la ricerca per riprendere."
        }
    }

    private func search(_ key: SearchKey?) async {
        guard !Task.isCancelled, key == searchKey else { return }
        response = nil
        guard let key, key.indexVersion > 0 else { return }
        do {
            try await Task.sleep(for: .milliseconds(200))
            let hits: [IndexedChunk]
            if key.semantic {
                let chunks = try await model.workspace.indexedChunks()
                try Task.checkCancellation()
                hits = try await SemanticRetrievalService(embeddings: AppleEmbeddingService())
                    .retrieve(question: key.request.text, from: chunks, limit: 12)
            } else {
                hits = try await key.request.matches(in: model.workspace, limit: 200)
            }
            guard !Task.isCancelled, key == searchKey else { return }
            response = Response(key: key, hits: hits, failure: nil)
        } catch is CancellationError { }
        catch {
            guard !Task.isCancelled, key == searchKey else { return }
            response = Response(key: key, hits: [], failure: error.localizedDescription)
        }
    }

    private func resultLocation(_ hit: IndexedChunk) -> String {
        let source = location(hit.reference)
        guard let kind = hit.kind, kind != .audio else { return source }
        return source + " · " + kind.title
    }

    private func location(_ source: SourceReference) -> String {
        if let id = source.pageID, let index = model.pages.firstIndex(where: { $0.id == id }) { return "Pagina \(index + 1)" }
        if let seconds = source.seconds { return "Audio · \(TranscriptText.clock(seconds))" }
        return "Documento"
    }

    private func navigate(_ hit: IndexedChunk, key: SearchKey) async {
        guard key == searchKey else { return }
        let destination = EditorSearchDestination(hit: hit, query: key.request.text)
        let source = destination.reference
        if let id = source.pageID, let page = model.pages.first(where: { $0.id == id }) {
            await model.select(page)
            if model.page?.id == id, key.request == searchKey?.request, key.semantic == semantic {
                model.searchFocus = destination.focus
                dismiss()
            }
        }
        else if let id = source.audioSessionID, let session = model.audio?.sessions.first(where: { $0.id == id }) {
            await model.audio?.play(session, at: source.seconds ?? 0)
        }
    }
}

@MainActor
struct AreaRecognitionPanel: View {
    let image: UIImage
    var workspace: DocumentWorkspace? = nil
    var pageID: UUID? = nil
    let onRecognized: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var start: CGPoint?
    @State private var selection = CGRect.zero
    @State private var displaySize = CGSize.zero
    @State private var busy = false
    @State private var text = ""
    @State private var error: String?
    @State private var outline: String?

    var body: some View {
        NavigationStack {
            VStack {
                Text("Trascina un rettangolo sull’area da riconoscere.").font(.callout)
                GeometryReader { geometry in
                    let fit = min(geometry.size.width / image.size.width, geometry.size.height / image.size.height)
                    let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: image).resizable().frame(width: size.width, height: size.height)
                        Rectangle().stroke(.teal, lineWidth: 2).background(.teal.opacity(0.12))
                            .frame(width: selection.width, height: selection.height)
                            .offset(x: selection.minX, y: selection.minY)
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        displaySize = size
                        if start == nil { start = value.startLocation }
                        let a = start ?? value.startLocation
                        selection = CGRect(x: min(a.x, value.location.x), y: min(a.y, value.location.y),
                            width: abs(a.x - value.location.x), height: abs(a.y - value.location.y))
                            .intersection(CGRect(origin: .zero, size: size))
                    }.onEnded { _ in start = nil })
                }
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
                if !text.isEmpty { ScrollView { Text(text).textSelection(.enabled) }.frame(maxHeight: 150) }
                Button("Riconosci area") { Task { await recognize() } }.disabled(busy || selection.width < 8 || selection.height < 8)
                if !text.isEmpty, workspace != nil {
                    Button("Crea schema dell’area", systemImage: "list.bullet.indent") { Task { await makeOutline() } }.disabled(busy)
                }
                if let outline { ScrollView { Text(outline).textSelection(.enabled) }.frame(maxHeight: 180) }
            }.padding()
            .navigationTitle("OCR di una selezione")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Chiudi") { dismiss() } } }
        }
    }

    private func recognize() async {
        guard let cg = image.cgImage, displaySize.width > 0 else { return }
        busy = true; defer { busy = false }
        let scale = Double(cg.width) / displaySize.width
        let rect = CGRect(x: selection.minX * scale, y: selection.minY * scale,
                          width: selection.width * scale, height: selection.height * scale)
        guard let cropped = cg.cropping(to: rect), let data = UIImage(cgImage: cropped).pngData() else { return }
        do {
            text = try await VisionOCRService().recognize(image: data).map(\.text).joined(separator: "\n")
            onRecognized(text)
        } catch { self.error = error.localizedDescription }
    }

    private func makeOutline() async {
        guard let workspace else { return }
        busy = true; defer { busy = false }
        do {
            let manifest = try await workspace.manifest()
            let reference = SourceReference(documentID: manifest.documentID, pageID: pageID)
            let artifact = try await ExtractiveStudyProvider().generate(AIRequest(task: .outline, question: "",
                sources: [IndexedChunk(text: text, reference: reference)]))
            try await workspace.saveArtifact(artifact); outline = artifact.text
        } catch { self.error = error.localizedDescription }
    }
}
