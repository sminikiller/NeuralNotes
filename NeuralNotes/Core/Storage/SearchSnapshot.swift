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

    public func matches(in workspace: DocumentWorkspace, limit: Int) async throws -> [IndexedChunk] {
        try await results(in: workspace, limit: limit).map(\.chunk)
    }

    /// The page order and all destinations come from the same immutable index.
    /// No notebook reads are needed to display or distinguish result rows.
    public func results(in workspace: DocumentWorkspace, limit: Int) async throws -> [LibrarySearchResult] {
        try Task.checkCancellation()
        guard limit > 0 else { return [] }
        let snapshot = try await workspace.searchSnapshot()
        let canSpanMinutes = text.contains(where: { $0.isWhitespace })
        var matches: [LibrarySearchResult] = []
        var wordOccurrence = 0
        var hitsPerPage: [UUID: Int] = [:]
        for (index, fragment) in snapshot.chunks.enumerated() {
            try Task.checkCancellation()
            guard kind == nil || kind == fragment.kind, !snapshot.continuations.contains(index) else { continue }
            // AI retrieval keeps its bounded fragments. Literal search treats a
            // split line as one result, including a word crossing the boundary.
            var chunk = fragment
            if snapshot.continuations.contains(index + 1) {
                var line = fragment.text, next = index + 1
                while next < snapshot.chunks.count, snapshot.continuations.contains(next) {
                    try Task.checkCancellation()
                    line += snapshot.chunks[next].text
                    next += 1
                }
                chunk = IndexedChunk(text: line, reference: fragment.reference, kind: fragment.kind)
            }
            if snapshot.wordSources.contains(index) { wordOccurrence = 0 }
            if chunk.kind == .audio {
                guard let hit = snapshot.audioMatch(at: index, query: text, canSpanMinutes: canSpanMinutes) else { continue }
                matches.append(LibrarySearchResult(chunk: hit))
            } else {
                guard let match = chunk.text.localizedStandardRange(of: text), !match.isEmpty else { continue }
                let object = snapshot.textOrigins[index]
                let target: PageSearchTarget?
                if let object {
                    var range = NSRange(match, in: chunk.text)
                    range.location += object.offset
                    target = .text(objectID: object.id, range: range)
                } else if chunk.kind == .pdf || chunk.kind == .handwriting {
                    // One result per excerpt, but the preceding excerpt may
                    // contain more than one occurrence of the same word.
                    target = .words(occurrence: wordOccurrence)
                    wordOccurrence += 1
                    var cursor = match.upperBound
                    while cursor < chunk.text.endIndex, let next = chunk.text.range(of: text,
                        options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                        range: cursor..<chunk.text.endIndex, locale: .current), next.upperBound > cursor {
                        try Task.checkCancellation()
                        wordOccurrence += 1
                        cursor = next.upperBound
                    }
                } else { target = nil }
                let page = chunk.reference.pageID
                let number = page.flatMap { snapshot.pageNumbers[$0] }
                var result = LibrarySearchResult(chunk: chunk, pageNumber: number, target: target,
                                                 hiddenLayer: object?.hiddenLayer)
                if let page {
                    hitsPerPage[page, default: 0] += 1
                    result.positionOnPage = hitsPerPage[page]
                }
                matches.append(result)
            }
            if matches.count == limit { break }
        }
        for index in matches.indices {
            if let page = matches[index].chunk.reference.pageID, hitsPerPage[page] == 1 {
                matches[index].positionOnPage = nil
            }
        }
        return matches
    }
}

/// Search-only hints. AI citations and saved notebook references remain stable.
public enum PageSearchTarget: Equatable, Sendable {
    case text(objectID: UUID, range: NSRange)
    case words(occurrence: Int)
}

public struct LibrarySearchResult: Sendable {
    public let chunk: IndexedChunk
    public let pageNumber: Int?
    public let target: PageSearchTarget?
    public let hiddenLayer: String?
    public fileprivate(set) var positionOnPage: Int?

    public init(chunk: IndexedChunk, pageNumber: Int? = nil, target: PageSearchTarget? = nil, hiddenLayer: String? = nil) {
        self.chunk = chunk
        self.pageNumber = pageNumber
        self.target = target
        self.hiddenLayer = hiddenLayer
    }
}

/// Rebuildable derived data; never a source of notebook contents or backup data.
struct SearchSnapshot: Codable, Sendable {
    static let currentFormat = 5
    let format: Int
    let generation: String
    let chunks: [IndexedChunk]
    fileprivate let pageNumbers: [UUID: Int]
    fileprivate struct TextOrigin: Codable, Sendable {
        let id: UUID
        let offset: Int // UTF-16 in the original text box or diagram label.
        let hiddenLayer: String?
    }
    fileprivate let textOrigins: [Int: TextOrigin]
    fileprivate let wordSources: Set<Int>
    fileprivate let continuations: Set<Int>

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
        var pageNumbers: [UUID: Int] = [:]
        var textOrigins: [Int: TextOrigin] = [:]
        var wordSources: Set<Int> = []
        var continuations: Set<Int> = []
        for (number, page) in pages.enumerated() {
            pageNumbers[page.id] = number + 1
            let reference = SourceReference(documentID: documentID, pageID: page.id, pageRevision: page.revision)
            let layers = PageLayers.ordered(in: page)
            func append(_ text: String, kind: SearchContentKind, object: UUID? = nil, layer: UUID? = nil) {
                guard !text.isEmpty else { return }
                let owner = layers.first { $0.id == (layer ?? page.id) }
                let hidden = owner.flatMap { !$0.isVisible || ($0.opacity ?? 1) == 0 ? $0.name : nil }
                var previous = text.startIndex, offset = 0
                let first = chunks.count
                for line in text.split(whereSeparator: \.isNewline) {
                    var start = line.startIndex
                    if let object {
                        // Include blank lines and CRLF, not just the non-empty fragments.
                        offset += text[previous..<start].utf16.count
                        previous = start
                        textOrigins[chunks.count] = TextOrigin(id: object, offset: offset, hiddenLayer: hidden)
                    }
                    while start < line.endIndex {
                        let end = line.index(start, offsetBy: 2000, limitedBy: line.endIndex) ?? line.endIndex
                        if start != line.startIndex { continuations.insert(chunks.count) }
                        chunks.append(IndexedChunk(text: String(line[start..<end]), reference: reference, kind: kind))
                        start = end
                    }
                }
                if object == nil && first < chunks.count { wordSources.insert(first) }
            }
            for box in page.texts { append(box.text, kind: .text, object: box.id, layer: box.layerID) }
            for shape in page.shapes ?? [] {
                if let label = shape.label { append(label, kind: .text, object: shape.id, layer: shape.layerID) }
            }
            for edge in page.connectors ?? [] {
                if let label = edge.label { append(label, kind: .text, object: edge.id, layer: edge.layerID) }
            }
            let kind: SearchContentKind = page.pdfFile == nil ? .handwriting : .pdf
            append(page.recognizedText, kind: kind)
            if let ocr = automaticOCR[page.id.uuidString], ocr.revision == page.revision { append(ocr.text, kind: kind) }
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
        return Self(format: currentFormat, generation: generation, chunks: chunks, pageNumbers: pageNumbers,
                    textOrigins: textOrigins, wordSources: wordSources, continuations: continuations,
                    audioTimings: audioTimings)
    }
}
