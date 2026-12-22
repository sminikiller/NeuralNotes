import SwiftUI
import PencilKit
import NeuralNotesCore

@MainActor
private enum EditorClipboard {
    static var current: SelectionSnapshot?
    static var changeCount: Int?
    static var documentID: UUID?
}

@MainActor
extension EditorViewModel {
    func selectAll() {
        guard let page else { return }
        selectedIDs = Set(page.objectIDs).subtracting(page.lockedObjects ?? [])
        selectionIncludesInk = canEditActiveLayer && !canvas.drawing.strokes.isEmpty
        selectedStrokeIndices = nil
    }
    func rotateSelectedImage() {
        guard selectedIDs.count == 1, let id = selectedObjectID else { return }
        mutatePage("Ruota immagine") { page in
            if let i = page.images.firstIndex(where: { $0.id == id }) {
                let angle = ((page.images[i].rotation ?? 0) + 90).truncatingRemainder(dividingBy: 360)
                page.images[i].setSelectionRotation(angle)
                if page.images[i].width > page.width - 32 {
                    let factor = max(24, page.width - 32) / page.images[i].width
                    page.images[i].width *= factor; page.images[i].height *= factor
                }
                page.images[i].x = min(page.images[i].x, max(0, page.width - page.images[i].width))
            }
        }
    }
    // Build the selected content in memory. Only an explicit Copy/Cut should
    // write a clipboard snapshot, serialize its ink or stage its media.
    private func selectionContent(from original: PageSnapshot, ink: PKDrawing, duplicating: Bool)
        -> (page: PageSnapshot, drawing: PKDrawing?)? {
        guard !selectedIDs.isEmpty || selectionIncludesInk else { return nil }
        let ids = scopedSelectionIDs(in: original), owner = drawingLayerID ?? original.id
        let needsEndpoints = original.connectors?.contains { ids.contains($0.id) } == true
        var copy = original.selectingObjects(ids, objects: needsEndpoints ? DiagramObjects.make(original) : [:], allowedIDs: ids)
        let strokes = selectionIncludesInk ? ink.strokes : []
        let indices = strokes.indices.filter { selectedStrokeIndices?.contains($0) ?? true }
        guard !copy.objectIDs.isEmpty || !indices.isEmpty else { return nil }
        let drawing = indices.isEmpty ? nil : PKDrawing(strokes: indices.map { strokes[$0] })
        copy.assignObjectOwner(nil); copy.drawingFile = nil; copy.previousDrawingFile = nil
        copy.pdfFile = nil; copy.pdfIndex = nil; copy.pdfMarkups = nil; copy.anchors = []; copy.layers = nil
        let layer = original.layers?.first { $0.id == owner }
        let needsComposition = layer?.composition != nil || (!duplicating && (layer?.opacity ?? 1) != 1)
        // Preserve the time of each selected stroke in a notebook-local
        // clipboard. Strip references at paste if the notebook changes.
        let needsAudio = drawing != nil && !original.anchors.isEmpty
        if needsComposition || needsAudio {
            let old = EditorInkSignatures.make(ink), keys = drawing.map(EditorInkSignatures.make) ?? []
            if needsComposition {
                // A local duplicate is already under the source layer's opacity.
                var source = original
                if duplicating, let i = source.layers?.firstIndex(where: { $0.id == owner }) { source.layers?[i].opacity = 1 }
                let composition = source.selectionComposition(owner: owner, signatures: old, inkIndices: Set(indices), objectIDs: ids)?
                    .replacingStrokes(old: old, new: keys, retainedIndices: indices)
                var base = PageLayer(id: copy.id, name: "Selezione"); base.composition = composition; copy.layers = [base]
            }
            if needsAudio {
                let selected = Dictionary(uniqueKeysWithValues: zip(indices.map { old[$0] }, keys))
                copy.anchors = original.anchors.compactMap { anchor in
                    guard (anchor.layerID ?? original.id) == owner, (anchor.strokeOccurrence ?? 0) == 0,
                          let key = selected[anchor.signature] else { return nil }
                    var value = anchor; value.layerID = nil; value.signature = key
                    return value
                }
            }
        }
        return (copy, drawing)
    }

    func duplicateSelectedObject() {
        guard canEditActiveLayer, hasLease, !loading, !navigating, !hasActiveStroke else { return }
        finishInkGesture(); endTextEdit()
        guard let original = page else { return }
        let ink = canvas.drawing
        guard let content = selectionContent(from: original, ink: ink, duplicating: true) else { return }
        do {
            try insertSelection(content.page, drawing: content.drawing, on: original, ink: ink,
                                owner: drawingLayerID ?? original.id, duplicating: true)
        } catch { self.error = error.localizedDescription }
    }

    @discardableResult
    func copySelection(maximumBytes: Int = 32 * 1024 * 1024) -> Bool {
        guard canEditActiveLayer, let original = page,
              let content = selectionContent(from: original, ink: canvas.drawing, duplicating: false) else { return false }
        let copy = content.page, bytes = content.drawing?.dataRepresentation()
        do { EditorClipboard.current = try SelectionSnapshot(page: copy, drawing: bytes, source: workspace.package, maximumBytes: maximumBytes) }
        catch { self.error = "Selezione non copiata: controlla che i media esistano e scegli una parte più piccola (limite \(max(0, maximumBytes) / (1024 * 1024)) MB). Gli originali restano nel foglio."; return false }
        if content.drawing == nil, copy.objectIDs.count == 1, let text = copy.texts.first {
            TextPasteboard.write(text)
        }
        EditorClipboard.documentID = workspace.documentID
        EditorClipboard.changeCount = UIPasteboard.general.changeCount
        status = "Selezione copiata"
        return true
    }
    func cutSelection(maximumBytes: Int = 32 * 1024 * 1024) {
        guard hasLease, canEditActiveLayer, !loading, !navigating, !hasActiveStroke,
              copySelection(maximumBytes: maximumBytes), let snapshot = EditorClipboard.current else { return }
        // Copy expands an object group to include its unlocked internal arrows.
        // Cut the exact same group. External connectors stay on the original page.
        selectedIDs = Set(snapshot.page.objectIDs)
        deleteSelectedObject()
    }
    func pasteSelection(plainText: Bool = false) async {
        finishInkGesture(); endTextEdit()
        guard hasLease, canEditActiveLayer, !loading, !navigating, !hasActiveStroke, let original = page else { return }
        // Keep this snapshot alive across awaits even if another window copies
        // a different selection while the media are being pasted.
        if EditorClipboard.current == nil || EditorClipboard.changeCount != UIPasteboard.general.changeCount {
            pasteSystemText(plain: plainText); return
        }
        guard let clipboard = EditorClipboard.current else { return }
        defer { withExtendedLifetime(clipboard) { } }
        var copy = clipboard.page; let source = clipboard.package
        let sameDocument = EditorClipboard.documentID == workspace.documentID
        let owner = drawingLayerID ?? original.id
        if plainText { for i in copy.texts.indices { copy.texts[i].rtf = nil; copy.texts[i].fontSize = 18 } }
        if !sameDocument {
            copy.anchors = []
            if var values = copy.shapes { for i in values.indices { values[i].audioAnchor = nil }; copy.shapes = values }
            if var values = copy.connectors { for i in values.indices { values[i].audioAnchor = nil }; copy.connectors = values }
        }
        navigating = true; defer { navigating = false }
        do {
            // Decode before mutating page objects: a corrupt clipboard must not
            // leave a partially pasted page that was never marked dirty.
            let copiedDrawing = try clipboard.drawing.map { try PKDrawing(data: $0) }
            var images = copy.images
            if source != workspace.package {
                for i in images.indices {
                    let url = try NativeArchive.fileURL(images[i].file, in: source)
                    let data = try await Task.detached(priority: .utility) { try Data(contentsOf: url, options: .mappedIfSafe) }.value
                    images[i].file = try await workspace.storeImage(data)
                }
            }
            copy.images = images
            // The media import can suspend. Keep edits and save revisions that
            // arrived meanwhile, and never redirect the paste to another owner.
            guard !Task.isCancelled, hasLease, !loading, !hasActiveStroke, canEditActiveLayer,
                  let current = page, current.id == original.id, drawingLayerID == owner else {
                throw WorkspaceFailure.staleRevision
            }
            try insertSelection(copy, drawing: copiedDrawing, on: current, ink: canvas.drawing,
                                owner: owner, duplicating: false)
        } catch { self.error = error.localizedDescription }
    }

    private func insertionTransform(for copy: PageSnapshot, ids: Set<UUID>, ink: CGRect,
                                    on page: PageSnapshot) throws -> CGAffineTransform {
        let bounds = Self.contentBounds(of: copy, ids: ids, ink: ink)
        guard !bounds.isNull, [bounds.minX, bounds.minY, bounds.width, bounds.height].allSatisfy(\.isFinite)
        else { throw LibraryFailure.corruptDocument }
        let paper = CGRect(x: 0, y: 0, width: page.width, height: page.height)
        let viewport = visiblePaperArea(on: page)
        // A change of zoom alone must never shrink the copied content.
        let scale = min(1, paper.width / max(1, bounds.width), paper.height / max(1, bounds.height))
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        let area = size.width <= viewport.width && size.height <= viewport.height ? viewport : paper
        let photo = ids.count == 1 && copy.images.count == 1 && ink.isNull
        let offset = CGPoint(x: bounds.minX + 20, y: bounds.minY + 20)
        if !photo, scale == 1, area.contains(bounds.offsetBy(dx: 20, dy: 20)) {
            return CGAffineTransform(translationX: 20, y: 20)
        }
        let origin: CGPoint
        if photo {
            origin = excerptOrigin(size, in: area, on: page, near: offset)
        } else {
            // Flip the offset at an edge so duplicating a group flush against
            // the right/bottom corner doesn't leave it exactly on the original.
            let x = offset.x + size.width > area.maxX ? bounds.minX - 20 : offset.x
            let y = offset.y + size.height > area.maxY ? bounds.minY - 20 : offset.y
            origin = PagePlacement.origin(for: size, in: area, near: CGPoint(x: x, y: y), avoiding: [])
        }
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                 tx: origin.x - bounds.minX * scale, ty: origin.y - bounds.minY * scale)
    }

    private func insertSelection(_ selection: PageSnapshot, drawing copiedDrawing: PKDrawing?,
                                 on original: PageSnapshot, ink originalInk: PKDrawing,
                                 owner: UUID, duplicating: Bool) throws {
        var copy = selection, result = original
        copy.renewObjectIDs()
        copy.assignObjectOwner(owner == original.id ? nil : owner)
        let ids = Set(copy.objectIDs)
        let singleObject = ids.count == 1 && copiedDrawing == nil && (copy.connectors ?? []).isEmpty
        let transform = try insertionTransform(for: copy, ids: ids, ink: copiedDrawing?.bounds ?? .null, on: original)
        copy.transformForInsertion(transform)
        if singleObject, var text = copy.texts.first, (text.rotation ?? 0) == 0 {
            placePastedText(&text, on: original)
            copy.texts[0] = text
        }
        result.texts += copy.texts
        result.images += copy.images
        func copiedAnchor(_ anchor: StrokeAnchor?, prefix: String, id: UUID) -> StrokeAnchor? {
            guard var value = anchor else { return nil }
            value.id = UUID()
            if value.signature.hasPrefix(prefix) { value.signature = prefix + id.uuidString }
            return value
        }
        for var shape in copy.shapes ?? [] {
            shape.audioAnchor = copiedAnchor(shape.audioAnchor, prefix: "shape:", id: shape.id)
            if result.shapes == nil { result.shapes = [] }
            result.shapes?.append(shape)
        }
        for tape in copy.tapes ?? [] {
            if result.tapes == nil { result.tapes = [] }
            result.tapes?.append(tape)
        }
        for var edge in copy.connectors ?? [] {
            edge.audioAnchor = copiedAnchor(edge.audioAnchor, prefix: "connector:", id: edge.id)
            if result.connectors == nil { result.connectors = [] }
            result.connectors?.append(edge)
        }
        var delivered = originalInk
        var appended: Range<Int>?
        if let copied = copiedDrawing {
            var strokes = originalInk.strokes
            let additions = copied.strokes, count = strokes.count
            var freshDate = EditorInkSignatures.nextDate(strokes, additions)
            strokes.reserveCapacity(count + additions.count)
            for stroke in additions {
                let path = PKStrokePath(controlPoints: Array(stroke.path), creationDate: Date(timeIntervalSince1970: freshDate))
                strokes.append(PKStroke(ink: stroke.ink, path: path,
                    transform: stroke.transform.concatenating(transform),
                    mask: stroke.mask, randomSeed: stroke.randomSeed))
                freshDate += 0.001
            }
            delivered = PKDrawing(strokes: strokes)
            appended = count..<strokes.count
        }
        if !ids.isEmpty && (!duplicating || !singleObject || original.objectOrder != nil) {
            result.objectOrder = original.orderedObjectIDs + copy.orderedObjectIDs
        }
        if let above = copy.aboveInkObjects, !above.isEmpty {
            result.aboveInkObjects = (original.aboveInkObjects ?? []) + above
        }
        if copy.layers?.first?.composition != nil || !copy.anchors.isEmpty {
            let oldKeys = copiedDrawing.map(EditorInkSignatures.make) ?? []
            let addedKeys = EditorInkSignatures.make(delivered).dropFirst(originalInk.strokes.count)
            let mapping = Dictionary(zip(oldKeys, addedKeys), uniquingKeysWith: { first, _ in first })
            for var anchor in copy.anchors {
                guard let signature = mapping[anchor.signature] else { continue }
                // Each paste needs a distinct identity and the new layer owner.
                anchor.id = UUID(); anchor.layerID = owner == original.id ? nil : owner
                anchor.signature = signature; result.anchors.append(anchor)
            }
            if let composition = copy.layers?.first?.composition {
                try result.appendComposition(composition.remapping(strokes: mapping), owner: owner, original: original,
                    originalInk: EditorInkSignatures.make(originalInk))
            }
        }
        try PageValidation.validate(result)
        let before = captureEdit(ink: copiedDrawing != nil)
        page = result
        if copiedDrawing != nil { installNativeInk(delivered) }
        if tool != .objects && (!duplicating || !singleObject) { chooseTool(.objects) }
        selectInsertedContent(ids, strokes: appended)
        let label = duplicating ? (singleObject ? "Duplica oggetto" : "Duplica selezione") : "Incolla selezione"
        recordEdit(before, label: label); drawingChanged()
    }

    func selectInsertedContent(_ ids: Set<UUID>, strokes: Range<Int>?) {
        if selectionPageDragMode { selectionPageDragMode = false }
        selectedIDs = ids
        selectionIncludesInk = strokes?.isEmpty == false
        selectedStrokeIndices = selectionIncludesInk ? strokes.map { Set($0) } : nil
    }

    private func pasteSystemText(plain: Bool) {
        guard let value = TextPasteboard.read(plain: plain, attributes: [.font: UIFont.systemFont(ofSize: 18), .foregroundColor: UIColor.black]),
              !value.string.isEmpty, let current = page else { return }
        var text = TextElement(text: value.string)
        text.rtf = RichText.data(value)
        let margin = min(24, current.width * 0.1)
        text.width = min(480, current.width - 2 * margin); text.x = margin; text.y = 48
        if let host = pagePresenter as? CanvasHost {
            let point = host.surface.convert(CGPoint(x: host.bounds.midX, y: host.bounds.midY), from: host)
            text.x = min(max(0, point.x - text.width / 2), current.width - text.width)
            text.y = min(max(0, point.y), current.height - 40)
        }
        placePastedText(&text, on: current)
        text.layerID = activeLayerID
        mutatePage(plain ? "Incolla testo semplice" : "Incolla testo formattato") { $0.texts.append(text) }
        if tool != .objects { chooseTool(.objects) }
        selectedObjectID = text.id
    }

    func placePastedText(_ text: inout TextElement, on page: PageSnapshot) {
        text.x = min(max(0, text.x), max(0, page.width - text.width))
        let height = Double(RichText.bounds(text, pageHeight: max(page.height, text.y + page.height)).height)
        let limit = max(0, page.height - height)
        let start = min(max(0, text.y), limit)
        let right = text.x + text.width, left = text.x
        let obstacles = page.texts.filter { $0.x < right && $0.x + $0.width > left }
            .map { RichText.bounds($0, pageHeight: page.height) }.sorted { $0.minY < $1.minY }
        func freePosition(from y: Double) -> Double? {
            var next = y
            let gap = 8.0
            for box in obstacles where Double(box.maxY) + gap > next {
                if next + height + gap <= Double(box.minY) { break }
                next = Double(box.maxY) + gap
            }
            return next <= limit ? next : nil
        }
        text.y = freePosition(from: start) ?? freePosition(from: 0) ?? start
    }
}
