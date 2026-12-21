import SwiftUI
import PencilKit
import NeuralNotesCore

extension PageSnapshot {
    /// Apply one uniform scale and translation to every part of a clipboard
    /// selection or page transfer, including connector fallback positions.
    @MainActor mutating func transformForInsertion(_ transform: CGAffineTransform) {
        let scale = transform.a
        for i in self.texts.indices {
            let value = self.texts[i], point = CGPoint(x: value.x, y: value.y).applying(transform)
            self.texts[i].x = point.x; self.texts[i].y = point.y; self.texts[i].width *= Double(scale)
            self.texts[i].fontSize = max(1, value.fontSize * Double(scale))
            if scale != 1 {
                let rich = NSMutableAttributedString(attributedString: RichText.attributed(value))
                rich.enumerateAttribute(.font, in: NSRange(location: 0, length: rich.length)) { font, range, _ in
                    if let font = font as? UIFont { rich.addAttribute(.font, value: font.withSize(max(1, font.pointSize * scale)), range: range) }
                }; self.texts[i].rtf = RichText.data(rich)
            }
        }
        for i in self.images.indices {
            let point = CGPoint(x: self.images[i].x, y: self.images[i].y).applying(transform)
            self.images[i].x = point.x; self.images[i].y = point.y; self.images[i].width *= Double(scale); self.images[i].height *= Double(scale)
        }
        if var shapes = self.shapes {
            for i in shapes.indices {
                let point = CGPoint(x: shapes[i].x, y: shapes[i].y).applying(transform)
                shapes[i].x = point.x; shapes[i].y = point.y; shapes[i].width *= Double(scale); shapes[i].height *= Double(scale); shapes[i].lineWidth *= Double(scale)
                guard scale != 1 else { continue }
                shapes[i] = DiagramLabels.scaling(shapes[i], by: Double(scale))
                if let radius = shapes[i].cornerRadius { shapes[i].cornerRadius = min(radius * Double(scale), min(shapes[i].width, shapes[i].height) / 2) }
            }; self.shapes = shapes
        }
        if var tapes = self.tapes {
            for i in tapes.indices {
                let point = CGPoint(x: tapes[i].x, y: tapes[i].y).applying(transform)
                tapes[i].x = point.x; tapes[i].y = point.y; tapes[i].width *= Double(scale); tapes[i].height *= Double(scale)
            }; self.tapes = tapes
        }
        self.connectors = self.connectors?.map { edge in
            let value = edge.transformed(scale: Double(scale), dx: Double(transform.tx), dy: Double(transform.ty))
            return scale == 1 ? value : DiagramLabels.scaling(value, by: Double(scale))
        }
    }
}

@MainActor
extension EditorViewModel {
    func moveSelection(to pageID: UUID) async { await transferSelection(to: pageID, copy: false) }
    func transferSelection(to pageID: UUID?, copy: Bool, newPageAfter: Bool = true, newPageAtEnd: Bool = false) async {
        finishInkGesture(); endTextEdit()
        guard hasLease, canEditActiveLayer, !navigating, !loading, !hasActiveStroke, let origin = page, pageID != origin.id, pageID != nil || pages.count < DocumentWorkspace.maximumPageEditPages else { return }
        let ids = scopedSelectionIDs(in: origin).subtracting(origin.lockedObjects ?? [])
        let selectedInk = selectionIncludesInk ? Set(selectedStrokeIndices ?? Set(canvas.drawing.strokes.indices)) : []
        guard !ids.isEmpty || !selectedInk.isEmpty else { return }
        selectedIDs = ids
        let bounds = selectionBounds
        guard !bounds.isNull, !bounds.isEmpty, [bounds.minX, bounds.minY, bounds.width, bounds.height].allSatisfy(\.isFinite) else { return }
        navigating = true
        let interactive = canvas.isUserInteractionEnabled; canvas.isUserInteractionEnabled = false
        defer { navigating = false; canvas.isUserInteractionEnabled = interactive }
        guard await flush(), var source = page else { return }
        do {
            let oldOrder = pages.map(\.id)
            var newOrder = oldOrder
            var destination: PageSnapshot
            if let pageID { destination = try await workspace.pageSnapshot(pageID) }
            else {
                destination = PageSnapshot(); destination.width = source.width; destination.height = source.height
                destination.paper = source.paper; destination.appearance = source.appearance
                guard let index = oldOrder.firstIndex(of: source.id) else { throw WorkspaceFailure.staleRevision }
                let insertion = newPageAtEnd ? oldOrder.endIndex : index + (newPageAfter ? 1 : 0)
                newOrder.insert(destination.id, at: insertion)
            }
            let sourceBefore = source, destinationBefore = destination
            let layered = source.layers != nil || destination.layers != nil
            let sourceOwner = drawingLayerID ?? source.id
            let destinationOwner = PageLayers.ordered(in: destination).first(where: { PageLayers.editable($0.id, page: destination) })?.id
            guard let destinationOwner else { throw PageLayerFailure.locked }
            let target = try await LayerDrawingReader.read(page: destination, layerID: destinationOwner, workspace: workspace)
            let originalInk = canvas.drawing, destinationInk = target.drawing
            let beforeBuilder = try PageEditSnapshotBuilder(documentID: workspace.documentID, preservingBaseReferences: layered)
            if !copy { try await beforeBuilder.append(source, drawing: layered ? nil : originalInk.dataRepresentation(), sourcePackage: workspace.package) }
            try await beforeBuilder.append(destination, drawing: layered ? nil : destinationInk.dataRepresentation(), sourcePackage: workspace.package)
            let before = try await beforeBuilder.finish()
            let sourceObjects = DiagramObjects.make(source)
            source.refreshConnectorFallbacks(objects: sourceObjects)
            let mx: CGFloat = min(24, CGFloat(destination.width) * 0.05), my: CGFloat = min(24, CGFloat(destination.height) * 0.05)
            let scale: CGFloat = min(1, (CGFloat(destination.width) - mx * 2) / bounds.width, (CGFloat(destination.height) - my * 2) / bounds.height)
            guard scale >= 0.05 else { throw WorkspaceFailure.oversizedImport }
            let transform = CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)
                .concatenating(CGAffineTransform(scaleX: scale, y: scale)).concatenating(CGAffineTransform(translationX: mx, y: my))
            var moving = source.selectingObjects(ids, objects: sourceObjects, allowedIDs: ids)
            let movingIDs = moving.renewObjectIDs()
            moving.assignObjectOwner(destinationOwner == destination.id ? nil : destinationOwner)
            moving.transformForInsertion(transform)
            if !copy {
                source.texts.removeAll { ids.contains($0.id) }; source.images.removeAll { ids.contains($0.id) }
                source.shapes?.removeAll { ids.contains($0.id) }; source.tapes?.removeAll { ids.contains($0.id) }
                source.connectors?.removeAll { ids.contains($0.id) }; source.pruneObjectReferences()
            }
            destination.texts += moving.texts; destination.images += moving.images
            destination.shapes = (destination.shapes ?? []) + (moving.shapes ?? [])
            destination.tapes = (destination.tapes ?? []) + (moving.tapes ?? [])
            destination.connectors = (destination.connectors ?? []) + (moving.connectors ?? [])
            destination.objectOrder = destinationBefore.orderedObjectIDs + moving.orderedObjectIDs
            destination.aboveInkObjects = (destination.aboveInkObjects ?? []) + (moving.aboveInkObjects ?? [])
            let originalStrokes = originalInk.strokes, targetStrokes = destinationInk.strokes
            let keptIndices = copy ? [] : originalStrokes.indices.filter { !selectedInk.contains($0) }
            let movedIndices = originalStrokes.indices.filter { selectedInk.contains($0) }
            let remaining = copy ? originalInk : PKDrawing(strokes: keptIndices.map { originalStrokes[$0] })
            var freshDate = copy && !movedIndices.isEmpty ? EditorInkSignatures.nextDate(originalStrokes, targetStrokes) : 0
            let appended = PKDrawing(strokes: targetStrokes + movedIndices.map { i in
                let stroke = originalStrokes[i]
                let path: PKStrokePath
                if copy {
                    path = PKStrokePath(controlPoints: Array(stroke.path), creationDate: Date(timeIntervalSince1970: freshDate)); freshDate += 0.001
                } else { path = stroke.path }
                return PKStroke(ink: stroke.ink, path: path, transform: stroke.transform.concatenating(transform), mask: stroke.mask, randomSeed: stroke.randomSeed)
            })
            let oldSignatures = EditorInkSignatures.make(originalInk), keptSignatures = EditorInkSignatures.make(remaining), appendedSignatures = EditorInkSignatures.make(appended)
            if layered {
                let sourceKeys = LayerStrokeTimeline.keys(signatures: oldSignatures, pageID: source.id, layerID: sourceOwner)
                let targetKeys = LayerStrokeTimeline.keys(signatures: appendedSignatures, pageID: destination.id, layerID: destinationOwner)
                let matching = source.anchors.filter { ($0.layerID ?? source.id) == sourceOwner }
                if !copy {
                    source.anchors = LayerStrokeTimeline.replacing(anchors: source.anchors, oldSignatures: oldSignatures,
                        newSignatures: keptSignatures, retainedOriginalIndices: keptIndices, pageID: source.id, layerID: sourceOwner)
                }
                for (offset, oldIndex) in movedIndices.enumerated() {
                    let key = sourceKeys[oldIndex], newKey = targetKeys[targetStrokes.count + offset]
                    for anchor in matching where anchor.signature == key.signature && (anchor.strokeOccurrence == nil || anchor.strokeOccurrence == key.occurrence) {
                        var value = anchor; value.id = UUID(); value.signature = newKey.signature
                        value.layerID = destinationOwner == destination.id ? nil : destinationOwner; value.strokeOccurrence = newKey.occurrence
                        destination.anchors.append(value)
                    }
                }
            } else {
            let anchors = Dictionary(grouping: source.anchors, by: \.signature)
            if !copy { source.anchors = keptIndices.enumerated().flatMap { offset, oldIndex in
                (anchors[oldSignatures[oldIndex]] ?? []).map { anchor in var value = anchor; value.signature = keptSignatures[offset]; return value }
            }
            }
            for (offset, oldIndex) in movedIndices.enumerated() {
                destination.anchors += (anchors[oldSignatures[oldIndex]] ?? []).map { anchor in
                    StrokeAnchor(signature: appendedSignatures[targetStrokes.count + offset], audioSessionID: anchor.audioSessionID, seconds: anchor.seconds)
                }
            }
            }
            if let payload = sourceBefore.selectionComposition(owner: sourceOwner, signatures: oldSignatures,
                inkIndices: selectedInk, objectIDs: ids) {
                let mapping = Dictionary(zip(movedIndices.map { oldSignatures[$0] }, appendedSignatures.dropFirst(targetStrokes.count)),
                    uniquingKeysWith: { first, _ in first })
                try destination.appendComposition(payload.remapping(objects: movingIDs, strokes: mapping), owner: destinationOwner,
                    original: destinationBefore, originalInk: EditorInkSignatures.make(destinationInk))
            }
            if !copy, let index = source.layers?.firstIndex(where: { $0.id == sourceOwner }) {
                let composition = source.layers?[index].composition
                source.layers?[index].composition = composition?.replacingStrokes(old: oldSignatures,
                    new: keptSignatures, retainedIndices: keptIndices)
            }
            source.recognizedText = ""; destination.recognizedText = ""
            let afterBuilder = try PageEditSnapshotBuilder(documentID: workspace.documentID, preservingBaseReferences: layered)
            if layered {
                if !copy {
                    source = try await workspace.preparingLayerDrawing(remaining.dataRepresentation(), in: source, layerID: sourceOwner)
                    try await afterBuilder.append(source, drawing: nil, sourcePackage: workspace.package)
                }
                destination = try await workspace.preparingLayerDrawing(appended.dataRepresentation(), in: destination, layerID: destinationOwner,
                    recoveredFromPrevious: target.recoveredFromPrevious)
                try await afterBuilder.append(destination, drawing: nil, sourcePackage: workspace.package)
            } else {
                if !copy { try await afterBuilder.append(source, drawing: remaining.dataRepresentation(), sourcePackage: workspace.package) }
                try await afterBuilder.append(destination, drawing: appended.dataRepresentation(), sourcePackage: workspace.package)
            }
            let after = try await afterBuilder.finish()
            let change = EditorDiskChange(before: before, after: after, beforeOrder: oldOrder, afterOrder: newOrder,
                beforePage: source.id, afterPage: destination.id, beforeLayerID: sourceOwner, afterLayerID: destinationOwner)
            try await applyDiskChange(change, label: copy ? "Copia selezione tra pagine" : "Sposta selezione tra pagine")
            // The disk commit can succeed even if reloading the destination fails.
            // Never project the transferred selection onto a different page or layer.
            if page?.id == destination.id, drawingLayerID == destinationOwner,
               canvas.drawing.strokes.count == appended.strokes.count {
                if tool != .objects && tool != .lasso { chooseTool(.objects) }
                selectInsertedContent(Set(movingIDs.values), strokes: targetStrokes.count..<appended.strokes.count)
            }
            scheduleMaintenance()
        } catch { self.error = error.localizedDescription }
    }
}

enum EditorInkSignatures {
    static func nextDate(_ existing: [PKStroke], _ incoming: [PKStroke]) -> TimeInterval {
        var latest = Date().timeIntervalSince1970
        for stroke in existing { latest = max(latest, stroke.path.creationDate.timeIntervalSince1970) }
        for stroke in incoming { latest = max(latest, stroke.path.creationDate.timeIntervalSince1970) }
        return latest + 1
    }

    static func make(_ drawing: PKDrawing) -> [String] {
        var occurrences: [String: Int] = [:]
        return drawing.strokes.map { stroke in
            let base = String(stroke.path.creationDate.timeIntervalSince1970), count = occurrences[base, default: 0]
            occurrences[base] = count + 1; return "\(base):\(count)"
        }
    }
}

