import SwiftUI
import NeuralNotesCore

@MainActor
struct FocusToolButton: View {
    @Bindable var model: EditorViewModel
    let item: WorkspaceTool
    @State private var options = false
    var body: some View {
        let selected = model.isToolSelected(item)
        Button { model.chooseTool(item) } label: {
            Image(systemName: item.icon).frame(width: 44, height: 44).contentShape(Rectangle())
        }
            .background(selected ? Brand.accent.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 14))
            .foregroundStyle(selected ? Brand.accent : .primary)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityLabel(item.title).accessibilityIdentifier("focusTool-\(item.rawValue)")
            .highPriorityGesture(LongPressGesture(minimumDuration: 0.35).onEnded { _ in
                model.openToolOptions(item)
                options = true
            })
            // The floating bar can be moved to any edge. Let UIKit choose
            // a fitting arrow rather than forcing the popover off screen.
            .popover(isPresented: $options) { ToolOptionsPopover(model: model, tool: item) }
    }
}

@MainActor
struct FocusSelectionActions: View {
    @Bindable var model: EditorViewModel
    @State private var transfer = false
    private var hasSelection: Bool { !model.selectedIDs.isEmpty || model.selectionIncludesInk }
    var body: some View {
        Menu {
            Button("Seleziona tutto", systemImage: "checkmark.square") { model.selectAll() }
            if !model.selectedShapes.isEmpty {
                Button("Stile forme", systemImage: "slider.horizontal.3") { model.editSelection() }
            }
            if model.selectionIncludesInk { HandwritingMenu(model: model) }
            Section {
                Button("Taglia", systemImage: "scissors") { model.cutSelection() }
                Button("Copia o sposta in un’altra pagina", systemImage: "doc.badge.arrow.up") { transfer = true }
                Button("Trascina sulle miniature", systemImage: "rectangle.grid.1x2") { model.selectionPageDragMode.toggle() }
                Button("Copia come immagine", systemImage: "photo.on.rectangle") { model.copySelectionImage() }
                Button("Condividi immagine", systemImage: "square.and.arrow.up") { model.selectionImageShareRequest += 1 }
            }.disabled(!hasSelection)
        } label: { Image(systemName: "selection.pin.in.out").frame(width: 44, height: 44) }
            .accessibilityLabel("Azioni sulla selezione").accessibilityIdentifier("focusSelectionActions")
            .sheet(isPresented: $transfer) { SelectionDestinationPanel(model: model) }
    }
}
