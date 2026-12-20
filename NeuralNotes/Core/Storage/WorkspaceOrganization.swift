import Foundation

public extension DocumentWorkspace {
    func saveGlossaryEntry(_ entry: GlossaryEntry) throws {
        guard entry.isValid else { throw LibraryFailure.invalidName }
        var value = try catalog(), entries = value.glossary ?? []
        entries.removeAll { $0.id == entry.id || $0.term.localizedCaseInsensitiveCompare(entry.term) == .orderedSame }
        guard entries.count < 1000 else { throw WorkspaceFailure.oversizedImport }
        entries.append(entry); value.glossary = entries; try write(value, "catalog.json")
    }
    func removeGlossaryEntry(_ id: UUID) throws {
        var value = try catalog(); value.glossary?.removeAll { $0.id == id }; try write(value, "catalog.json")
    }
    func cacheLensAnswer(key: String, artifact: AIArtifact) throws {
        guard key.count == 64, key.allSatisfy(\.isHexDigit), artifact.text.count <= 16000 else { return }
        var value = try catalog(), entries = value.lensCache ?? []
        entries.removeAll { $0.key == key }; entries.append(CachedLensAnswer(key: key, artifact: artifact))
        value.lensCache = Array(entries.suffix(32)); try write(value, "catalog.json")
    }
    func cachedLensAnswer(key: String) throws -> AIArtifact? { try catalog().lensCache?.first(where: { $0.key == key })?.artifact }
    func notebookOrganization() throws -> NotebookOrganization {
        try catalog().organization ?? NotebookOrganization()
    }

    /// The library cache may be empty or belong to an older revision. Apply
    /// the requested action to the latest catalog in one actor operation.
    func setPinned(_ pinned: Bool) throws -> NotebookOrganization {
        try updateOrganization { $0.pinned = pinned }
    }

    @discardableResult
    func setOrganization(_ draft: NotebookOrganization, replacing original: NotebookOrganization? = nil) throws -> NotebookOrganization {
        try updateOrganization { current in
            guard let original else { current = draft; return }
            if draft.tags != original.tags {
                guard current.tags == original.tags || current.tags == draft.tags else {
                    throw NotebookOrganization.TagConflict(current: current.tags)
                }
                current.tags = draft.tags
            }
            if draft.pinned != original.pinned { current.pinned = draft.pinned }
            if draft.inbox != original.inbox { current.inbox = draft.inbox }
        }
    }

    private func updateOrganization(_ change: (inout NotebookOrganization) throws -> Void) throws -> NotebookOrganization {
        var index = try catalog()
        var current = index.organization ?? NotebookOrganization()
        try change(&current)
        guard current.isValid else { throw LibraryFailure.invalidName }
        if current != index.organization {
            index.organization = current
            try write(index, "catalog.json")
        }
        return current
    }
}
