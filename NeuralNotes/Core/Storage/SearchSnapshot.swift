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
        let snapshot = try await workspace.searchSnapshot()
        let canSpanMinutes = text.contains(where: { $0.isWhitespace })
        var matches: [IndexedChunk] = []
        for (index, chunk) in snapshot.chunks.enumerated() {
            try Task.checkCancellation()
            guard kind == nil || kind == chunk.kind else { continue }
            if chunk.kind == .audio {
                guard let hit = snapshot.audioMatch(at: index, query: text, canSpanMinutes: canSpanMinutes) else { continue }
                matches.append(hit)
            } else {
                guard chunk.text.localizedStandardContains(text) else { continue }
                matches.append(chunk)
            }
            if matches.count == limit { break }
        }
        return matches
    }
}

/// Rebuildable derived data; never a source of notebook contents or backup data.
struct SearchSnapshot: Codable, Sendable {
    static let currentFormat = 4
    let format: Int
    let generation: String
    let chunks: [IndexedChunk]

    // Keep minute references stable for AI citations. Only a literal search
    // result gets a playback position for the first matching spoken phrase.
    private struct PhraseStart: Codable, Sendable {
        let utf8Offset: Int
        let seconds: Double
    }
    private let audioTimings: [Int: [PhraseStart]]

    fileprivate func audioMatch(at index: Int, query: String, canSpanMinutes: Bool) -> IndexedChunk? {
        let chunk = chunks[index]
        guard let session = chunk.reference.audioSessionID, let minute = chunk.reference.seconds else { return nil }
        var context = chunk.text
        if canSpanMinutes, index + 1 < chunks.count {
            let next = chunks[index + 1]
            if next.kind == .audio, next.reference.audioSessionID == session, next.reference.seconds == minute + 60 {
                context += " " + next.text
            }
        }
        guard let match = context.localizedStandardRange(of: query) else { return nil }
        let offset = context.utf8.distance(from: context.startIndex, to: match.lowerBound)
        // A hit wholly in the following minute belongs to its own result.
        guard offset < chunk.text.utf8.count,
              let phrase = audioTimings[index]?.last(where: { $0.utf8Offset <= offset }) else { return nil }
        let crossesBoundary = offset + context[match].utf8.count > chunk.text.utf8.count
        let reference = SourceReference(documentID: chunk.reference.documentID, audioSessionID: session, seconds: phrase.seconds)
        return IndexedChunk(text: crossesBoundary ? context : chunk.text, reference: reference, kind: .audio)
    }

    static func make(pages: [PageSnapshot], catalog: DocumentCatalog, documentID: UUID, generation: String, automaticOCR: [String: AutomaticOCRPage] = [:]) -> Self {
        var chunks: [IndexedChunk] = []
        var audioTimings: [Int: [PhraseStart]] = [:]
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
            for block in TranscriptText.groupedMinutes(session.readableTranscript) {
                var text = ""
                var starts: [PhraseStart] = []
                for phrase in block.phrases {
                    if !text.isEmpty { text += " " }
                    starts.append(PhraseStart(utf8Offset: text.utf8.count, seconds: phrase.start))
                    text += phrase.text
                }
                audioTimings[chunks.count] = starts
                chunks.append(IndexedChunk(text: text, reference: SourceReference(documentID: documentID, audioSessionID: session.id, seconds: block.start), kind: .audio))
            }
        }
        return Self(format: currentFormat, generation: generation, chunks: chunks, audioTimings: audioTimings)
    }
}
