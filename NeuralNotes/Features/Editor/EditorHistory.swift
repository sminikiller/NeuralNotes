import SwiftUI
import PencilKit
import NeuralNotesCore

struct EditorContentState: Equatable {
    var page: PageSnapshot
    var drawing: Data?
    var layerID: UUID? = nil
    var normalized: PageSnapshot {
        var copy = page; copy.revision = 0; copy.drawingFile = nil; copy.previousDrawingFile = nil; copy.lastEditedAt = nil
        if var layers = copy.layers {
            for i in layers.indices { layers[i].drawingFile = nil; layers[i].previousDrawingFile = nil }
            copy.layers = layers
        }
        return copy
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.normalized == rhs.normalized && lhs.drawing == rhs.drawing &&
        (lhs.layerID ?? lhs.page.id) == (rhs.layerID ?? rhs.page.id)
    }
}

enum EditorEdit {
    case content(EditorContentState, EditorContentState)
    case order([UUID], [UUID], UUID?, UUID?)
    case pages([EditorContentState], [EditorContentState], UUID, UUID)
    case studyMarks([UUID: [PDFMarkup]])
    case disk(EditorDiskChange)
    case sections([NotebookSection], [NotebookSection])
}

@MainActor
extension EditorViewModel {
    var canUndo: Bool { handwriting != nil || history.undo != nil }
    var canRedo: Bool { handwriting == nil && history.redo != nil }

    func captureEdit(ink: Bool = false) -> EditorContentState? {
        page.map { EditorContentState(page: $0, drawing: ink ? canvas.drawing.dataRepresentation() : nil, layerID: activeLayerID) }
    }

    func recordEdit(_ before: EditorContentState?, label: String, layerScoped: Bool = true, committedInk: Data? = nil) {
        var snapshot = committedInk
        if layerScoped, !applyingHistory, let before, let current = page,
           before.page.id == current.id, before.page.layers != nil {
            let owner = before.layerID ?? before.page.id
            guard owner == drawingLayerID else { return }
            page = LayerObjectEdits.restricted(current, from: before.page, activeLayerID: owner)
            if !PageLayers.editable(owner, page: before.page), let data = before.drawing,
               let original = try? PKDrawing(data: data) { replaceInkSession(with: original); snapshot = nil }
        }
        guard !applyingHistory, let before, let current = page else { return }
        if before.page.id == current.id, current.connectors?.isEmpty == false,
           !before.page.hasSamePaperContent(as: current) || before.page.layers != current.layers {
            settleDiagramReferences(from: before.page)
        }
        guard let finalPage = page else { return }
        let bytes: Data? = before.drawing == nil ? nil : (snapshot ?? canvas.drawing.dataRepresentation())
        let after = EditorContentState(page: finalPage, drawing: bytes, layerID: activeLayerID)
        guard before != after else { return }
        recognitionNoticeTask?.cancel(); recognitionNotice = nil
        let metadata = historyMetadataBytes(before.page)
        history.record(.content(before, after), label: label,
            cost: (before.drawing?.count ?? 0) + (after.drawing?.count ?? 0) + metadata * 2)
    }

    func mutatePage(_ label: String, preservingRecognizedWords: Bool = false, paperOnly: Bool = false,
                    _ action: (inout PageSnapshot) -> Void) {
        cancelHandwriting()
        finishInkGesture()
        commitTextEdit()
        guard hasLease, !navigating, !loading, !hasActiveStroke, var value = page else { return }
        let before = captureEdit()
        let original = value
        action(&value)
        value = LayerObjectEdits.restricted(value, from: original, activeLayerID: activeLayerID ?? original.id)
        value.pruneObjectReferences(); page = value; recordEdit(before, label: label)
        drawingChanged(preservingRecognizedWords: preservingRecognizedWords, markupOnly: paperOnly)
    }

    func recordOrder(_ before: [UUID], selectedBefore: UUID?, label: String) {
        let after = pages.map(\.id)
        if before != after { history.record(.order(before, after, selectedBefore, page?.id), label: label) }
    }

    func performUndo() async { await applyHistory(undo: true) }
    func performRedo() async { await applyHistory(undo: false) }

    private func applyHistory(undo: Bool) async {
        markerRecovery = nil
        // A preview is not a document edit: Undo dismisses it first and must
        // not also erase the last real stroke or move the history cursor.
        if handwriting != nil { cancelHandwriting(); return }
        let textBeingEdited = editingTextID
        let hadKeyboard = (pagePresenter as? CanvasHost)?.textInput?.view.isFirstResponder == true
        defer { restoreTextAfterHistory(textBeingEdited, keyboard: hadKeyboard) }
        finishInkGesture(); endTextEdit()
        guard hasLease, !navigating, !loading, !hasActiveStroke else { return }
        // CanvasHost shields new touches while navigating. Keep the native
        // responder alive so PencilKit can finish its pending drawing callbacks.
        navigating = true; defer { navigating = false }
        guard await settleInkBeforeHistory(),
              let immediate = undo ? history.undo : history.redo else { return }
        // Same-page edits already contain both complete states. Installing one
        // must not wait for a writer, rescan page headers or write two revisions.
        // An in-flight save rebases its revision/file pointers onto this live
        // state; dirty stays set so the normal save loop drains the latest edit.
        if case .content(let before, let after) = immediate.event,
           let current = page, current.id == before.page.id, current.id == after.page.id,
           (before.layerID ?? current.id) == drawingLayerID,
           (after.layerID ?? current.id) == drawingLayerID {
            do {
                let target = undo ? before : after
                let ink = try target.drawing.map { try PKDrawing(data: $0) }
                let preserveWords = scanWordsUnchanged(from: current, to: target.page, drawing: ink)
                applyingHistory = true; defer { applyingHistory = false }
                page = PageLayers.rebasingDrawingReferences(target.page, from: current)
                if let ink { replaceInkSession(with: ink) }
                selectedObjectID = nil
                if undo { history.didUndo() } else { history.didRedo() }
                drawingChanged(preservingRecognizedWords: preserveWords)
                status = "\(undo ? "Annullato" : "Ripristinato"): \(immediate.label)"
            } catch { self.error = error.localizedDescription }
            return
        }
        guard await flush(), let entry = undo ? history.undo : history.redo else { return }
        applyingHistory = true; defer { applyingHistory = false }
        do {
            switch entry.event {
            case .content(let before, let after):
                let target = undo ? before : after
                let latest = try await workspace.pages()
                guard let stored = latest.first(where: { $0.id == target.page.id }) else { throw LibraryFailure.missingItem }
                if page?.id != stored.id { try await load(stored) }
                let owner = target.layerID ?? stored.id
                let restored = PageLayers.rebasingDrawingReferences(target.page, from: stored)
                // Metadata-only edits on another owner need its persisted ink,
                // not the canvas that happens to be active when Undo is pressed.
                let ink: PKDrawing
                let recovered: Bool
                if let bytes = target.drawing { ink = try PKDrawing(data: bytes); recovered = false }
                else {
                    let value = try await LayerDrawingReader.read(page: restored, layerID: owner, workspace: workspace)
                    ink = value.drawing; recovered = value.recoveredFromPrevious
                }
                page = restored
                installLayerInk(ink, owner: owner, recovered: recovered)
                selectedObjectID = nil; drawingChanged()
                guard await flush() else { return }
            case .order(let before, let after, let beforePage, let afterPage):
                let order = undo ? before : after
                try await workspace.restorePageOrder(order, expected: undo ? after : before)
                pages = try await workspace.pages()
                let selected = undo ? beforePage : afterPage
                if let target = pages.first(where: { $0.id == selected }) ?? pages.first { try await load(target) }
            case .pages(let before, let after, let beforeID, let afterID):
                let targets = undo ? before : after
                var changes: [PageMutation] = []
                for target in targets {
                    let latest = try await workspace.pageSnapshot(target.page.id)
                    let bytes: Data
                    if let stored = target.drawing { bytes = stored }
                    else { bytes = try await workspace.drawing(latest) ?? PKDrawing().dataRepresentation() }
                    changes.append(PageMutation(page: target.page, expectedRevision: latest.revision, drawing: bytes))
                }
                try await workspace.applyPageBatch(changes)
                pages = try await workspace.pages()
                if let target = pages.first(where: { $0.id == (undo ? beforeID : afterID) }) { try await load(target) }
            case .sections(let before, let after):
                let target = undo ? before : after
                try await workspace.replaceSections(target, expected: undo ? after : before)
                sections = target
            case .studyMarks(let groups):
                try await commitStudyMarkups(groups, removing: undo)
            case .disk(let change):
                try await restoreDiskChange(change, undo: undo)
            }
            if undo { history.didUndo() } else { history.didRedo() }
            status = "\(undo ? "Annullato" : "Ripristinato"): \(entry.label)"
        } catch { self.error = error.localizedDescription }
    }

    private func restoreTextAfterHistory(_ id: UUID?, keyboard: Bool) {
        guard let id, hasLease, !loading, tool == .text, page?.texts.contains(where: { $0.id == id }) == true else { return }
        if let page, page.layers != nil, !PageLayers.editableObjectIDs(in: page, layerID: activeLayerID ?? page.id).contains(id) { return }
        editingTextID = id; textEditBefore = captureEdit()
        let input = (pagePresenter as? CanvasHost)?.textInput
        input?.refresh()
        if keyboard { input?.view.becomeFirstResponder() }
    }

    /// Comparing ordinary ink is needed only for a cached scan, once per undo.
    /// A marker-only undo keeps its recognized words; undoing pen/image edits
    /// invalidates them even when the currently selected tool is the marker.
    private func scanWordsUnchanged(from current: PageSnapshot, to restored: PageSnapshot, drawing: PKDrawing?) -> Bool {
        guard current.pdfFile == restored.pdfFile,
              current.pdfIndex == restored.pdfIndex, current.width == restored.width, current.height == restored.height,
              current.images == restored.images, current.paper == restored.paper,
              current.appearance == restored.appearance else { return false }
        guard let drawing else { return true }
        return NativeInkComparison.equal(canvas.drawing, drawing, ignoringMarkers: true)
    }

    func reorder(_ ids: [UUID]) async {
        guard hasLease, !navigating, !loading, !hasActiveStroke else { return }
        navigating = true; defer { navigating = false }
        guard await flush() else { return }
        let before = pages.map(\.id), selected = page?.id
        do {
            try await workspace.reorderPages(ids); pages = try await workspace.pages()
            recordOrder(before, selectedBefore: selected, label: "Riordina pagine")
        } catch { self.error = error.localizedDescription }
    }

    func addText() {
        guard canEditActiveLayer, hasLease, !loading, !navigating, !hasActiveStroke else { return }
        let text = TextElement(text: "Nuovo testo")
        mutatePage("Aggiungi testo") { $0.texts.append(text) }; selectedObjectID = text.id; tool = .objects
    }
    func addImage(_ image: ImageElement) {
        guard canEditActiveLayer, hasLease, !loading, !navigating, !hasActiveStroke else { return }
        // An image changes the paper and OCR, not PencilKit's stroke index.
        let paperOnly = page?.layers == nil && !inkReplayActive && !zoomWritingOpen && tool == .objects
        mutatePage("Inserisci immagine", paperOnly: paperOnly) { $0.images.append(image) }
        selectedObjectID = image.id
        tool = .objects
    }
    func addShape(_ kind: ShapeKind) {
        guard canEditActiveLayer, hasLease, !loading, !navigating, !hasActiveStroke else { return }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        PaperInk.color(ink).getRed(&r, green: &g, blue: &b, alpha: &a)
        let shape = ShapeElement(kind: kind, red: Double(r), green: Double(g), blue: Double(b), lineWidth: thickness)
        mutatePage("Inserisci \(kind.title)") { $0.shapes = ($0.shapes ?? []) + [shape] }
        selectedObjectID = shape.id; tool = .objects
    }
    func cropSelectedImage(_ crop: NormalizedCrop) {
        guard let id = selectedObjectID else { return }
        mutatePage("Ritaglia immagine") { page in
            guard let i = page.images.firstIndex(where: { $0.id == id }) else { return }
            let old = page.images[i].crop ?? .full
            let sideways = abs((page.images[i].rotation ?? 0).truncatingRemainder(dividingBy: 180)) == 90
            let factor = sideways ? crop.width / old.width * old.height / crop.height : crop.height / old.height * old.width / crop.width
            page.images[i].height = max(24, page.images[i].height * factor)
            let maximum = max(24, page.height - 32)
            if page.images[i].height > maximum {
                page.images[i].width *= maximum / page.images[i].height; page.images[i].height = maximum
            }
            page.images[i].y = min(page.images[i].y, max(0, page.height - page.images[i].height))
            page.images[i].crop = crop
        }
    }

    func straightenSelectedImage(_ edit: PhotoAdjustment) {
        guard let id = selectedObjectID, let old = page?.images.first(where: { $0.id == id }),
              edit.perspective?.isConvex != false, (0...3).contains(edit.quarterTurns),
              let source = DocumentRenderCache.shared.image(workspace.package.appendingPathComponent(old.file)),
              let result = PhotoPerspective.render(source, adjustment: edit, maxDimension: 800) else { return }
        let sourceRatio = Double(result.size.height / max(1, result.size.width))
        // Object rotation predates photo adjustments and swaps its bounding box.
        // Keep that transform when correcting a photo that was already rotated.
        let sideways = abs((old.rotation ?? 0).truncatingRemainder(dividingBy: 180)) == 90
        let ratio = sideways ? 1 / sourceRatio : sourceRatio
        mutatePage("Raddrizza e ritaglia immagine") { page in
            guard let i = page.images.firstIndex(where: { $0.id == id }) else { return }
            page.images[i].perspective = edit.perspective; page.images[i].crop = edit.crop
            page.images[i].photoQuarterTurns = edit.quarterTurns; page.images[i].photoEnhanced = edit.enhanced
            page.images[i].height = max(24, page.images[i].width * ratio)
            let maximum = max(24, page.height - 32)
            if page.images[i].height > maximum {
                page.images[i].width *= maximum / page.images[i].height; page.images[i].height = maximum
            }
            page.images[i].y = min(page.images[i].y, max(0, page.height - page.images[i].height))
        }
    }
}
