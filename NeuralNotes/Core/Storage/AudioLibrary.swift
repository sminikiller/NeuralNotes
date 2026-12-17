import Foundation

public enum AudioLibraryScope: String, CaseIterable, Sendable { case recent, archived, trash }
public enum AudioLibraryAction: Sendable { case rename(String), archive(Bool), trash, restore, clearTranscript }

public enum AudioLibraryQuery {
    public static func sessions(_ sessions: [AudioSession], scope: AudioLibraryScope, query: String = "") -> [AudioSession] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return sessions.filter { value in
            let included: Bool
            switch scope {
            case .recent: included = value.trashedAt == nil && value.isArchived != true
            case .archived: included = value.trashedAt == nil && value.isArchived == true
            case .trash: included = value.trashedAt != nil
            }
            return included && (term.isEmpty || value.title.localizedStandardContains(term)
                || firstMatch(in: value, query: term) != nil)
        }.sorted { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt > $1.createdAt }
    }

    /// A title can match a lesson without identifying a playback position.
    /// A bookmark wins a tie with a phrase at the same time.
    public static func firstMatch(in session: AudioSession, query: String) -> (text: String, seconds: Double)? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return nil }
        var best: (text: String, seconds: Double)?
        for bookmark in session.bookmarks ?? [] where bookmark.isValid && bookmark.seconds < (best?.seconds ?? .infinity) {
            if bookmark.title.localizedStandardContains(term) { best = (bookmark.title, bookmark.seconds) }
        }
        guard best?.seconds != 0 else { return best }
        let phrases = session.readableTranscript
        if !term.contains(where: { $0.isWhitespace }) {
            for phrase in phrases where phrase.start.isFinite && phrase.start >= 0 && phrase.start < (best?.seconds ?? .infinity) {
                if phrase.text.localizedStandardContains(term) { best = (phrase.text, phrase.start) }
            }
            return best
        }

        // Recognition splits a sentence across phrases and checkpoint windows.
        // Seek to the phrase containing the first word, even across a boundary.
        let ordered = phrases.filter { $0.start.isFinite && $0.start >= 0 && !$0.text.isEmpty }.sorted { $0.start < $1.start }
        let text = ordered.map(\.text).joined(separator: " ")
        guard let match = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) else { return best }
        var offset = text.utf8.distance(from: text.startIndex, to: match.lowerBound)
        for phrase in ordered where phrase.start < (best?.seconds ?? .infinity) {
            let length = phrase.text.utf8.count
            if offset < length {
                return (offset + text[match].utf8.count <= length ? phrase.text : String(text[match]), phrase.start)
            }
            offset -= length + 1
        }
        return best
    }
}

public extension DocumentWorkspace {
    @discardableResult
    func changeAudioSession(_ id: UUID, expectedRevision: Int, action: AudioLibraryAction, now: Date = Date()) throws -> AudioSession {
        var index = try catalog()
        guard let position = index.sessions.firstIndex(where: { $0.id == id }) else { throw LibraryFailure.missingItem }
        var value = index.sessions[position]
        guard value.state == "finished", (value.revision ?? 0) == expectedRevision, expectedRevision < 1_000_000_000,
              now.timeIntervalSince1970.isFinite, now.timeIntervalSince1970 >= 0 else { throw WorkspaceFailure.staleRevision }
        switch action {
        case .rename(let title): value.title = try LibraryName.validated(title)
        case .archive(let enabled):
            guard value.trashedAt == nil else { throw WorkspaceFailure.staleRevision }; value.isArchived = enabled
        case .trash: value.trashedAt = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970))
        case .restore: value.trashedAt = nil
        case .clearTranscript:
            value.transcript = []; value.transcriptionChunks = nil; value.transcriptCorrections = nil; value.transcriptionComplete = nil
        }
        value.revision = expectedRevision + 1; index.sessions[position] = value
        // Soft deletion preserves the audio and all stroke/time references.
        // Physical cleanup is a separate operation, never hidden in this action.
        try write(index, "catalog.json"); return value
    }
}
