import UIKit
import PencilKit
import NeuralNotesCore

@MainActor
extension EditorViewModel {
    func turnPage(_ delta: Int) async {
        guard !interactionBusy, hasLease, let current = page, let index = pages.firstIndex(where: { $0.id == current.id }), !navigating, !loading else { return }
        let next = index + delta
        if pages.indices.contains(next) { await select(pages[next]) }
    }
    func advanceOrAddPage() async {
        guard !interactionBusy, hasLease, let current = page, let index = pages.firstIndex(where: { $0.id == current.id }), !navigating else { return }
        if pages.indices.contains(index + 1) { await select(pages[index + 1]) }
        else { await addPage() }
    }

    func eraseScratchIfNeeded() -> Bool {
        guard currentWorkspace.scratchErase, canEditActiveLayer, tool == .pen,
              let bytes = editBeforeGesture?.drawing, let previous = inkGestureBaseline ?? (try? PKDrawing(data: bytes)) else { return false }
        let delivered = canvas.drawing
        guard delivered.strokes.count == previous.strokes.count + 1,
              let scratch = delivered.strokes.last, let page else { return false }
        let samples = scratch.path.interpolatedPoints(by: .distance(3)).prefix(1500).map { point -> StrokeSample in
            let location = point.location.applying(scratch.transform)
            return StrokeSample(x: Double(location.x), y: Double(location.y))
        }
        guard ScratchGesture.matches(samples) else { return false }
        let area = InkScratchEraser.coverage(of: scratch)
        let editable = page.layers == nil
            ? Set(page.texts.map(\.id)).subtracting(page.lockedObjects ?? [])
            : PageLayers.editableObjectIDs(in: page, layerID: drawingLayerID ?? page.id)
        var textChanged = false
        let texts = page.texts.compactMap { text -> TextElement? in
            guard editable.contains(text.id) else { return text }
            let corrected = TextScratchEraser.eraseFormattedWords(text, in: area, pageHeight: page.height)
            guard corrected.text != text.text else { return text }
            textChanged = true
            return corrected.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : corrected
        }
        let erased = InkScratchEraser.erase(previous, in: area, wholeStroke: true)
        guard textChanged || erased.erased else { return false }
        canvas.drawing = erased.drawing
        // The last stroke already has its recording time. It is not among the
        // retained indices, so remove its anchor along with the erased ink.
        rebaseLayerInkMembership(from: page, old: delivered, new: erased.drawing, retainedIndices: erased.retainedIndices)
        if textChanged {
            self.page?.texts = texts
            self.page?.pruneObjectReferences()
        }
        selectedObjectID = nil
        return true
    }
}
