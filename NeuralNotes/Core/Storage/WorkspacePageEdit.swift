import Foundation

public extension DocumentWorkspace {
    static var maximumPageEditPages: Int { PageEditRecovery.maximumPages }
    /// Retained page headers let redo reuse a newly-created page after undo put
    /// it in the trash, without creating a second identity or losing its media.
    func retainedPageSnapshot(_ id: UUID) throws -> PageSnapshot? {
        _ = try manifest()
        guard FileManager.default.fileExists(atPath: try url("pages/\(id).json").path) else { return nil }
        return try readPage(id)
    }

    /// One sidebar gesture owns just its annotations. Keep the current drawings,
    /// media, and all other page fields, including edits made since a previous undo.
    func applyStudyMarkups(_ marks: [UUID: [PDFMarkup]], removing: Bool,
                           expectedRevisions: [UUID: Int]) throws -> [PageSnapshot] {
        let index = try manifest()
        let ids = Set(marks.keys), members = Set(index.pageIDs)
        guard !ids.isEmpty, ids == Set(expectedRevisions.keys), ids.isSubset(of: members),
              members.count == index.pageIDs.count,
              index.pageIDs.count <= PageEditRecovery.maximumPages else { throw WorkspaceFailure.staleRevision }
        var changes: [PageSnapshot] = []
        for id in index.pageIDs where ids.contains(id) {
            var target = try readPage(id)
            guard target.revision == expectedRevisions[id], target.revision < 1_000_000_000,
                  target.pdfFile != nil, let batch = marks[id], !batch.isEmpty else { throw WorkspaceFailure.staleRevision }
            let owners = Set(batch.map { $0.layerID ?? id })
            guard owners.allSatisfy({ PageLayers.editable($0, page: target) }) else { throw PageLayerFailure.locked }
            let changedIDs = Set(batch.map(\.id))
            guard changedIDs.count == batch.count else { throw WorkspaceFailure.staleRevision }
            let previous = target.pdfMarkups ?? []
            if removing {
                guard previous.filter({ changedIDs.contains($0.id) }) == batch else { throw WorkspaceFailure.staleRevision }
                let kept = previous.filter { !changedIDs.contains($0.id) }
                target.pdfMarkups = kept.isEmpty ? nil : kept
            } else {
                guard !previous.contains(where: { changedIDs.contains($0.id) }) else { throw WorkspaceFailure.staleRevision }
                target.pdfMarkups = previous + batch
            }
            target.revision += 1
            target.lastEditedAt = Date().timeIntervalSince1970
            try PageValidation.validate(target)
            guard target.allDrawingFiles.allSatisfy({ $0.hasPrefix("drawings/") && $0.hasSuffix(".drawing") }) else {
                throw LibraryFailure.corruptDocument
            }
            changes.append(target)
        }
        try Task.checkCancellation()
        if changes.count == 1, let target = changes.first {
            try write(target, "pages/\(target.id).json")
        } else {
            // Validate and stage every changed header before committing the journal.
            let journal = PageEditJournal(operationID: UUID(), documentID: documentID, notebookID: index.notebookID,
                oldOrder: index.pageIDs, newOrder: index.pageIDs,
                entries: changes.map { .init(pageID: $0.id, expectedRevision: expectedRevisions[$0.id]) })
            let staging = try url(journal.directory)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            var published = false
            defer { if !published { try? FileManager.default.removeItem(at: staging) } }
            for target in changes {
                try Task.checkCancellation()
                for path in target.mediaFiles {
                    guard try url(path).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw LibraryFailure.corruptDocument }
                }
                try write(target, journal.header(target.id))
            }
            try Task.checkCancellation()
            try write(journal, PageEditRecovery.path)
            published = true; markPendingPageBatch()
            try settlePageBatch()
        }
        invalidateDerivedSearch()
        return changes
    }

    /// The snapshot is file-backed. Preparation keeps one page in memory and
    /// cancellation is allowed until publishing the recovery pointer. After
    /// that commit point, recovery finishes the edit before returning.
    func applyPageEdit(_ snapshot: PageEditSnapshot, expectedOrder: [UUID], newOrder: [UUID], expectedRevisions: [UUID: Int]) throws {
        let index = try manifest(), ids = Set(snapshot.pageIDs)
        guard snapshot.documentID == documentID, index.pageIDs == expectedOrder,
              (1...PageEditRecovery.maximumPages).contains(snapshot.pageIDs.count),
              !newOrder.isEmpty, newOrder.count <= PageEditRecovery.maximumPages,
              Set(newOrder).count == newOrder.count, Set(expectedRevisions.keys).isSubset(of: ids),
              ids.isSubset(of: Set(expectedOrder).union(newOrder)),
              Set(newOrder).subtracting(expectedOrder).isSubset(of: ids) else { throw WorkspaceFailure.staleRevision }
        // Check every expected revision before copying or publishing anything.
        for id in snapshot.pageIDs {
            try Task.checkCancellation()
            if let expected = expectedRevisions[id] {
                guard expected >= 0, expected < 1_000_000_000, try readPage(id).revision == expected else { throw WorkspaceFailure.staleRevision }
            } else {
                guard !FileManager.default.fileExists(atPath: try url("pages/\(id).json").path) else { throw WorkspaceFailure.staleRevision }
            }
            _ = try snapshot.page(id); _ = try snapshot.drawingURL(id)
        }
        let operation = UUID()
        let journal = PageEditJournal(operationID: operation, documentID: documentID, notebookID: index.notebookID,
            oldOrder: expectedOrder, newOrder: newOrder,
            entries: snapshot.pageIDs.map { .init(pageID: $0, expectedRevision: expectedRevisions[$0]) })
        let staging = try url(journal.directory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: staging) } }
        try snapshot.restoreMedia(in: package)
        for id in snapshot.pageIDs {
            try Task.checkCancellation()
            let current = try expectedRevisions[id].map { _ in try readPage(id) }
            var next = try snapshot.page(id)
            next.revision = (expectedRevisions[id] ?? -1) + 1
            next.lastEditedAt = Date().timeIntervalSince1970
            if let ink = try snapshot.drawingURL(id) {
                let file = "drawings/\(id)-\(UUID()).drawing"
                try FileManager.default.copyItem(at: ink, to: url(file))
                next.drawingFile = file; next.previousDrawingFile = current?.drawingFile
            } else if !snapshot.preservesBaseReferences {
                next.drawingFile = current?.drawingFile; next.previousDrawingFile = current?.previousDrawingFile
            }
            try PageValidation.validate(next)
            for path in next.mediaFiles {
                guard try url(path).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw LibraryFailure.corruptDocument }
            }
            try write(next, journal.header(id))
        }
        try Task.checkCancellation()
        try write(journal, PageEditRecovery.path)
        published = true; markPendingPageBatch()
        try settlePageBatch(); invalidateDerivedSearch()
    }
}
