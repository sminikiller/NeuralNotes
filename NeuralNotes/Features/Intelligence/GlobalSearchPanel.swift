import SwiftUI
import NeuralNotesCore

@MainActor
struct GlobalSearchPanel: View {
    let library: LibraryViewModel
    var editor: EditorViewModel? = nil
    let open: (Notebook, EditorSearchDestination) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var response: SearchResponse?
    @State private var kind: SearchContentKind?
    @State private var onlyFolder = false
    @State private var indexer = LibraryOCRIndexer()
    @AppStorage("search.automaticOCR") private var automaticOCR = true
    @AppStorage("search.spotlight") private var spotlight = false
    private struct Hit: Identifiable {
        let id: Int
        let notebook: Notebook
        let chunk: IndexedChunk
    }
    private struct SearchKey: Equatable {
        let request: LibrarySearchRequest
        let libraryRevision: Int
        let indexRevision: Int
    }
    private struct SearchResponse {
        let key: SearchKey
        let hits: [Hit]
        let error: String?
    }
    private static let resultLimit = 200

    var body: some View {
        let key = searchKey
        NavigationStack {
            List {
                filters
                results(for: key)
                Section("Indicizzazione") {
                    indexControls
                    indexingPreferences
                }
            }.navigationTitle("Cerca negli appunti")
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Tutti i quaderni")
                .task(id: spotlight) { await SpotlightIndexer.shared.update(library) }
                .task(id: key) { await search(key) }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Chiudi") { dismiss() } } }
                .onDisappear { indexer.stop() }
        }
    }

    private var searchKey: SearchKey? {
        guard let request = LibrarySearchRequest(query, kind: kind, folderID: onlyFolder ? library.currentFolderID : nil) else { return nil }
        return SearchKey(request: request, libraryRevision: LibraryRevision.shared.value, indexRevision: indexer.revision)
    }

    @ViewBuilder private var indexingPreferences: some View {
        Toggle("Indicizza la grafia nelle pause di scrittura", isOn: $automaticOCR)
        Toggle("Quaderni in Spotlight", isOn: $spotlight)
        Text("Spotlight usa soltanto titoli e tag dei quaderni. Il testo degli appunti resta nella ricerca interna.")
            .font(.caption).foregroundStyle(.secondary)
        if !SpotlightIndexer.shared.message.isEmpty {
            Text(SpotlightIndexer.shared.message).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var indexControls: some View {
        DisclosureGroup("Testo PDF e grafia dei quaderni") {
            Button(indexer.running ? "Sospendi indicizzazione" : "Indicizza i quaderni esistenti",
                   systemImage: indexer.running ? "pause.circle" : "text.viewfinder") {
                if indexer.running { indexer.stop() } else { indexer.start(library) }
            }
            if !indexer.status.isEmpty { Text(indexer.status).font(.caption).foregroundStyle(.secondary) }
            Text("Una pagina per volta: testo digitale dei PDF, poi OCR quando serve. Riprende dalle revisioni completate; i quaderni aperti vengono saltati.").font(.caption)
        }
    }

    @ViewBuilder private var filters: some View {
        Picker("Contenuto", selection: $kind) {
            Text("Tutto").tag(nil as SearchContentKind?)
            ForEach(SearchContentKind.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
        if library.currentFolderID != nil { Toggle("Solo questa cartella e sottocartelle", isOn: $onlyFolder) }
    }

    @ViewBuilder private func results(for key: SearchKey?) -> some View {
        if let key {
            let request = key.request
            if let response, response.key == key {
                if let error = response.error { Text(error).foregroundStyle(.orange) }
                ForEach(response.hits) { hit in resultButton(hit, key: key) }
                if response.hits.isEmpty && response.error == nil {
                    if request.kind != nil || request.folderID != nil {
                        Button("Nessun risultato. Rimuovi i filtri") { kind = nil; onlyFolder = false }
                    } else {
                        Text("Nessun risultato.").foregroundStyle(.secondary)
                    }
                } else if response.hits.count == Self.resultLimit {
                    Text("Limite di \(Self.resultLimit) risultati raggiunto. Restringi la ricerca con i filtri.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                ProgressView("Ricerca nei quaderni…")
            }
        } else {
            Text("Cerca almeno due caratteri in testi, PDF, OCR e trascrizioni.")
                .foregroundStyle(.secondary)
        }
    }

    private func resultButton(_ hit: Hit, key: SearchKey) -> some View {
        Button {
            guard key == searchKey else { return }
            open(hit.notebook, EditorSearchDestination(hit: hit.chunk, query: key.request.text))
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(hit.notebook.title).font(.headline)
                SearchResultText(text: hit.chunk.text, query: key.request.text)
                if let time = hit.chunk.reference.seconds { Text("Audio · \(TranscriptText.clock(time))").font(.caption) }
                else { Text(hit.chunk.kind?.title ?? "Pagina del quaderno").font(.caption).foregroundStyle(.secondary) }
            }
        }.accessibilityIdentifier("globalSearchHit-\(hit.id)")
    }
    private func search(_ key: SearchKey?) async {
        guard !Task.isCancelled, key == searchKey else { return }
        response = nil
        guard let key else { return }
        let request = key.request
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        // The global sheet can open before the editor's debounced save.
        if let editor, editor.dirty || editor.saving || editor.editingTextID != nil {
            guard !editor.hasActiveStroke, await editor.flush() else {
                if !Task.isCancelled, key == searchKey {
                    response = SearchResponse(key: key, hits: [], error: editor.error ?? "Pagina non ancora salvata. Riprova la ricerca.")
                }
                return
            }
        }
        guard !Task.isCancelled, key == searchKey else { return }
        guard library.refresh() else {
            response = SearchResponse(key: key, hits: [], error: library.errorMessage ?? "Impossibile aggiornare la libreria.")
            return
        }
        var hits: [Hit] = []
        var failure: String?
        let books = request.folderID.map { library.notebooksInFolderTree($0) } ?? library.notebooks
        for book in books {
            do {
                try Task.checkCancellation()
                let chunks = try await request.matches(in: library.workspace(book), limit: Self.resultLimit - hits.count)
                for chunk in chunks {
                    hits.append(Hit(id: hits.count, notebook: book, chunk: chunk))
                }
                if hits.count == Self.resultLimit { break }
            } catch is CancellationError { return }
            catch { failure = "Alcuni quaderni non sono leggibili: \(book.title). Puoi verificarli in Recupero quaderni." }
        }
        guard !Task.isCancelled, key == searchKey else { return }
        response = SearchResponse(key: key, hits: hits, error: failure)
    }
}
