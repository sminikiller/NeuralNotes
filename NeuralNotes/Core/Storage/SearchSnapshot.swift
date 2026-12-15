import Foundation

/// The same normalized input identifies a library search, its snippets and the
/// text to highlight when a result opens. The library resolves the folder tree.
public struct LibrarySearchRequest: Equatable, Sendable {
    public let text: String
    public let kind: SearchContentKind?
    public let folderID: UUID?

    public init?(_ query: String, kind: SearchContentKind? = nil, folderID: UUID? = nil) {
        self.init(query, kind: kind, folderID: folderID, minimum: 2)
    }

    // Within one notebook a single digit, variable or symbol is a useful query.
    public init?(inDocument query: String, kind: SearchContentKind? = nil) {
        self.init(query, kind: kind, folderID: nil, minimum: 1)
    }

    private init?(_ query: String, kind: SearchContentKind?, folderID: UUID?, minimum: Int) {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= minimum else { return nil }
        self.text = text
        self.kind = kind
        self.folderID = folderID
    }

    /// Scan the immutable snapshot outside the UI and document writer actors.
    public func matches(in workspace: DocumentWorkspace, limit: Int) async throws -> [IndexedChunk] {
        try Task.checkCancellation()
        guard limit > 0 else { return [] }
        let chunks = try await workspace.indexedChunks()
        var matches: [IndexedChunk] = []
        for chunk in chunks {
            try Task.checkCancellation()
            guard kind == nil || kind == chunk.kind, chunk.text.localizedStandardContains(text) else { continue }
            matches.append(chunk)
            if matches.count == limit { break }
        }
        return matches
    }
}

/// Rebuildable derived data; never a source of notebook contents or backup data.
struct SearchSnapshot: Codable {
    static let currentFormat = 3
    let format: Int
    let generation: String
    let chunks: [IndexedChunk]
    static func make(pages: [PageSnapshot], catalog: DocumentCatalog, documentID: UUID, generation: String, automaticOCR: [String: AutomaticOCRPage] = [:]) -> Self {
        var chunks: [IndexedChunk] = []
        for page in pages {
            let labels = (page.shapes ?? []).compactMap(\.label) + (page.connectors ?? []).compactMap(\.label)
            var sources: [(String, SearchContentKind)] = [((page.texts.map(\.text) + labels).joined(separator: "\n"), .text), (page.recognizedText, page.pdfFile == nil ? .handwriting : .pdf)]
            if let ocr = automaticOCR[page.id.uuidString], ocr.revision == page.revision { sources.append((ocr.text, page.pdfFile == nil ? .handwriting : .pdf)) }
            for (text, kind) in sources { for line in text.split(separator: "\n") {
                let value = String(line); var start = value.startIndex
                while start < value.endIndex {
                    let end = value.index(start, offsetBy: 2000, limitedBy: value.endIndex) ?? value.endIndex
                    chunks.append(IndexedChunk(text: String(value[start..<end]), reference: SourceReference(documentID: documentID, pageID: page.id, pageRevision: page.revision), kind: kind))
                    start = end
                }
            } }
        }
        for entry in catalog.glossary ?? [] {
            chunks.append(IndexedChunk(text: entry.term + "\n" + entry.definition, reference: entry.references.first ?? SourceReference(documentID: documentID), kind: .glossary))
        }
        for session in catalog.sessions where session.trashedAt == nil {
            for block in TranscriptText.minutes(session.readableTranscript) {
                chunks.append(IndexedChunk(text: block.text, reference: SourceReference(documentID: documentID, audioSessionID: session.id, seconds: block.start), kind: .audio))
            }
        }
        return Self(format: currentFormat, generation: generation, chunks: chunks)
    }
}
