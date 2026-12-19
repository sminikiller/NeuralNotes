import Foundation
import Observation
import PencilKit
import NeuralNotesCore

@MainActor @Observable
final class LibraryOCRIndexer {
    private(set) var running = false
    private(set) var status = ""
    private(set) var failures = 0
    private(set) var revision = 0
    @ObservationIgnored private var job: Task<Void, Never>?
    func start(_ library: LibraryViewModel) {
        guard !running else { return }; running = true; failures = 0
        let books = library.notebooks
        job = Task {
            var count = 0
            defer {
                running = false; job = nil
                // Refresh a pending query once per batch, even on pause.
                if count > 0 { revision += 1 }
            }
            for book in books {
                do {
                    try Task.checkCancellation()
                    let workspace = try library.workspace(book), ids = try await workspace.manifest().pageIDs
                    for (index, id) in ids.enumerated() {
                        try Task.checkCancellation(); status = "\(book.title) · pagina \(index + 1) di \(ids.count)"
                        if try await process(id, workspace: workspace) { count += 1 }
                        await Task.yield()
                    }
                } catch is CancellationError { status = "Indicizzazione sospesa. Le pagine completate restano ricercabili."; return }
                catch { failures += 1 }
            }
            status = "Indicizzate \(count) pagine · \(failures) quaderni da riprovare. I quaderni aperti vengono lasciati all’editor."
        }
    }
    func stop() { job?.cancel() }
    private func process(_ id: UUID, workspace: DocumentWorkspace) async throws -> Bool {
        // Share the same exclusive reservation as a cloud replacement, so a
        // package cannot be swapped while its image is being recognized.
        guard EditorLeases.shared.reserveCloud(workspace.documentID) else { return false }
        defer { EditorLeases.shared.releaseCloud(workspace.documentID) }
        let page = try await workspace.pageSnapshot(id)
        guard await workspace.needsAutomaticOCR(pageID: id, revision: page.revision) else { return false }
        let hasInk = !page.allDrawingFiles.isEmpty
        guard hasInk || !page.images.isEmpty || (page.pdfFile != nil && page.recognizedText.isEmpty) else { return false }
        if page.pdfFile != nil, !hasInk, page.images.isEmpty {
            let text = try await DocumentServices.pdfText(page: page, workspace: workspace)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try Task.checkCancellation()
                return try await workspace.storeAutomaticOCR(pageID: id, revision: page.revision, text: text)
            }
        }
        let bytes = try await workspace.drawing(page)
        let drawing = try bytes.map { try PKDrawing(data: $0) } ?? PKDrawing()
        var visual = page; visual.texts = []; visual.tapes = []; visual.shapes = []; visual.connectors = []
        let image = try await DocumentServices.compositeImage(page: visual, drawing: drawing, drawingLayerID: page.id, workspace: workspace, maxDimension: 1600, layers: .all)
        try Task.checkCancellation()
        guard let bitmap = image.cgImage else { throw CocoaError(.fileReadCorruptFile) }
        let text = try await VisionOCRService().recognize(bitmap: OCRBitmap(image: bitmap)).map(\.text).joined(separator: "\n")
        try Task.checkCancellation()
        return try await workspace.storeAutomaticOCR(pageID: id, revision: page.revision, text: text)
    }
}
