import SwiftUI
import PencilKit
import NeuralNotesCore

@MainActor
extension EditorViewModel {
    var arrangementCount: Int {
        guard canEditActiveLayer, let page else { return 0 }
        // The toolbar only needs a count. Computing every rich text layout
        // belongs to the actual alignment gesture, never to a view refresh.
        let ink = selectionIncludesInk ? 1 : 0
        guard !selectedIDs.isEmpty else { return ink }
        var eligible = selectedIDs.subtracting(page.lockedObjects ?? [])
        if page.layers != nil {
            eligible.formIntersection(PageLayers.editableObjectIDs(in: page, layerID: activeLayerID ?? page.id))
        }
        var count = ink
        for item in page.texts where eligible.contains(item.id) { count += 1 }
        for item in page.images where eligible.contains(item.id) { count += 1 }
        for item in page.shapes ?? [] where eligible.contains(item.id) { count += 1 }
        for item in page.tapes ?? [] where eligible.contains(item.id) { count += 1 }
        return count
    }
    func arrangeSelection(_ action: SelectionArrangement) {
        finishInkGesture(); endTextEdit()
        guard canEditActiveLayer, hasLease, !interactionBusy, !loading, !navigating, var page else { return }
        var originals = Dictionary(uniqueKeysWithValues: snapObjects(page).filter { selectedIDs.contains($0.id) && !$0.locked }.map { ($0.id, $0.rect) })
        let inkID = UUID(), inkBounds = selectedInkBounds
        if selectionIncludesInk, !inkBounds.isNull, !inkBounds.isEmpty { originals[inkID] = SnapRect(inkBounds) }
        guard originals.count >= action.minimumCount else { return }
        let arranged = action.applying(originals), before = captureEdit(ink: selectionIncludesInk)
        for i in page.images.indices {
            guard let r = arranged[page.images[i].id] else { continue }
            page.images[i].x = r.x; page.images[i].y = r.y; page.images[i].width = r.width; page.images[i].height = r.height
        }
        if var shapes = page.shapes {
            for i in shapes.indices {
                guard let r = arranged[shapes[i].id] else { continue }
                shapes[i].x = r.x; shapes[i].y = r.y; shapes[i].width = r.width; shapes[i].height = r.height
                if [.star, .polygon, .arc].contains(shapes[i].kind) {
                    if action == .width { shapes[i].height = r.width }
                    if action == .height { shapes[i].width = r.height }
                }
                if let radius = shapes[i].cornerRadius { shapes[i].cornerRadius = min(radius, min(r.width, r.height) / 2) }
            }; page.shapes = shapes
        }
        if var tapes = page.tapes {
            for i in tapes.indices {
                guard let r = arranged[tapes[i].id] else { continue }
                tapes[i].x = r.x; tapes[i].y = r.y; tapes[i].width = r.width; tapes[i].height = r.height
            }; page.tapes = tapes
        }
        for i in page.texts.indices {
            let id = page.texts[i].id
            guard let r = arranged[id], let original = originals[id] else { continue }
            page.texts[i].x = r.x; page.texts[i].y = r.y; page.texts[i].width = r.width
            if action == .height {
                page.texts[i].width = original.width
                page.texts[i] = RichText.fittingHeight(page.texts[i], height: r.height, pageHeight: page.height)
            }
        }
        self.page = page
        if let target = arranged[inkID] {
            let sx = target.width / inkBounds.width, sy = target.height / inkBounds.height
            let transform = CGAffineTransform(translationX: -inkBounds.minX, y: -inkBounds.minY)
                .concatenating(CGAffineTransform(scaleX: sx, y: sy)).concatenating(CGAffineTransform(translationX: target.x, y: target.y))
            canvas.drawing = PKDrawing(strokes: canvas.drawing.strokes.enumerated().map { index, stroke in
                guard selectedStrokeIndices == nil || selectedStrokeIndices?.contains(index) == true else { return stroke }
                return PKStroke(ink: stroke.ink, path: stroke.path, transform: stroke.transform.concatenating(transform), mask: stroke.mask, randomSeed: stroke.randomSeed)
            })
        }
        recordEdit(before, label: action.title); drawingChanged()
    }
}

@MainActor
struct SelectionAlignmentMenu: View {
    @Bindable var model: EditorViewModel
    var body: some View {
        let count = model.arrangementCount
        Menu {
            ForEach(SelectionArrangement.allCases, id: \.self) { action in
                Button(action.title) { model.arrangeSelection(action) }.disabled(count < action.minimumCount)
            }
        } label: { Label("Allinea", systemImage: "align.horizontal.left") }
            .accessibilityLabel("Allinea e distribuisci").accessibilityIdentifier("selectionAlignment")
            .disabled(count < 2)
    }
}
