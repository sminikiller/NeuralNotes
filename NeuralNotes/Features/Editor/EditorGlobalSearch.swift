import Foundation
import NeuralNotesCore

struct EditorSearchDestination: Equatable {
    let reference: SourceReference
    let query: String
    let kind: SearchContentKind?
    let target: PageSearchTarget?
    let hiddenLayer: String?

    init(hit: IndexedChunk, query: String) {
        self.init(result: LibrarySearchResult(chunk: hit), query: query)
    }

    init(result: LibrarySearchResult, query: String) {
        reference = result.chunk.reference
        self.query = String(query.prefix(200))
        kind = result.chunk.kind
        target = result.target
        hiddenLayer = result.hiddenLayer
    }

    var focus: SearchFocusRequest? {
        guard hiddenLayer == nil else { return nil }
        return reference.pageID.map { SearchFocusRequest(pageID: $0, query: query, kind: kind, target: target) }
    }
}

@MainActor
extension EditorViewModel {
    func enqueueGlobalSearch(_ destination: EditorSearchDestination) {
        pendingGlobalSearch = destination
        globalSearchDestinationRequest += 1
    }
    func consumeGlobalSearch() async {
        guard let destination = pendingGlobalSearch, hasLease, page != nil, !loading, !navigating, !hasActiveStroke else { return }
        pendingGlobalSearch = nil
        if let id = destination.reference.pageID, let page = storedPage(id) {
            await select(page)
            if self.page?.id == id { searchFocus = destination.focus }
        }
        if let id = destination.reference.audioSessionID, let session = audio?.sessions.first(where: { $0.id == id }) {
            await audio?.play(session, at: destination.reference.seconds ?? 0)
        }
    }
}
