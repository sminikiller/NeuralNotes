import SwiftUI
import NeuralNotesCore

/// Only the final release opens a page, even in a 1,500-page notebook.
@MainActor
struct EditorPageScrubber: View {
    let pageCount: Int
    let orderID: UUID
    let currentIndex: Int
    let select: (Int) -> Void
    var model: EditorViewModel? = nil
    @GestureState private var preview: Int?
    @Environment(\.layoutDirection) private var direction

    private let thumb: CGFloat = 16
    private var displayedIndex: Int { preview ?? currentIndex }

    var body: some View {
        GeometryReader { geometry in
            let travel = max(1, geometry.size.width - thumb)
            let unit = PageScrubberPosition.fraction(index: displayedIndex, count: pageCount)
            let x = thumb / 2 + CGFloat(direction == .rightToLeft ? 1 - unit : unit) * travel
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.12)).frame(height: preview == nil ? 3 : 6)
                    .padding(.horizontal, thumb / 2)
                Circle().fill(Brand.accent).frame(width: thumb, height: thumb)
                    .scaleEffect(preview == nil ? 0.75 : 1.2)
                    .position(x: x, y: geometry.size.height / 2)
            }
            .frame(height: geometry.size.height)
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) {
                if preview != nil {
                    VStack(spacing: 6) {
                        if let model, model.pages.indices.contains(displayedIndex) {
                            PageScrubberPreview(page: model.pages[displayedIndex], model: model)
                                .frame(width: 112, height: 136)
                        }
                        Text("\(displayedIndex + 1) / \(pageCount)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                    }
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.primary.opacity(0.12)))
                        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                        .fixedSize()
                        .position(x: min(max(68, x), max(68, geometry.size.width - 68)), y: model == nil ? -20 : -92)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .updating($preview) { value, state, _ in
                    state = target(value.location.x, travel: travel)
                }
                .onEnded { value in
                    if let index = target(value.location.x, travel: travel) { select(index) }
                })
            .animation(.easeOut(duration: 0.12), value: preview != nil)
        }
        .frame(minWidth: 60, minHeight: 44, maxHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Scorri le pagine")
        .accessibilityValue("Pagina \(currentIndex + 1) di \(pageCount)")
        .accessibilityHint("Trascina e rilascia per aprire una pagina. Regolabile con VoiceOver.")
        .accessibilityAdjustableAction { adjustment in
            let offset: Int
            switch adjustment { case .increment: offset = 1; case .decrement: offset = -1; @unknown default: return }
            let next = min(pageCount - 1, max(0, currentIndex + offset))
            if next != currentIndex { select(next) }
        }
        .accessibilityIdentifier("editorPageScrubber")
        // Cancels an unfinished drag if the document's page order changes.
        .id(orderID)
    }

    private func target(_ x: CGFloat, travel: CGFloat) -> Int? {
        let unit = Double((x - thumb / 2) / travel)
        return PageScrubberPosition.index(fraction: direction == .rightToLeft ? 1 - unit : unit, count: pageCount)
    }
}

@MainActor
struct PageJumpPopover: View {
    let count: Int
    let currentIndex: Int
    let select: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Vai alla pagina").font(.headline)
                Spacer()
                Button("Chiudi", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
            }
            HStack(spacing: 12) {
                TextField("Numero", text: $number).keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder).onSubmit(jump)
                    .accessibilityIdentifier("editorPageNumber")
                Text("di \(count)").foregroundStyle(.secondary).font(.subheadline)
                Button("Vai", action: jump).buttonStyle(.borderedProminent)
                    .disabled(PageScrubberPosition.pageNumber(number, count: count) == nil)
                    .accessibilityIdentifier("editorJumpConfirm")
            }
            Text("Trascina la barra per sfogliare rapidamente; la pagina si apre al rilascio.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20).frame(idealWidth: 320, maxWidth: 360)
        .onAppear { number = "\(currentIndex + 1)" }
        .presentationCompactAdaptation(.popover)
    }

    private func jump() {
        guard let index = PageScrubberPosition.pageNumber(number, count: count) else { return }
        dismiss(); select(index)
    }
}

/// Session-local and bounded. A revision alone cannot identify unsaved
/// ink, so live pages also carry the current canvas generation.
@MainActor
final class ScrubThumbnailCache {
    private struct Entry {
        let page: PageSnapshot
        let liveGeneration: UUID?
        let image: UIImage
    }
    private var entries: [Entry] = []
    func lookup(_ page: PageSnapshot, live: UUID?) -> UIImage? {
        guard let index = entries.firstIndex(where: { $0.page.id == page.id && $0.liveGeneration == live && $0.page == page }) else { return nil }
        let hit = entries.remove(at: index)
        entries.append(hit)
        return hit.image
    }
    func store(_ image: UIImage, for page: PageSnapshot, live: UUID?) {
        entries.removeAll { $0.page.id == page.id }
        entries.append(Entry(page: page, liveGeneration: live, image: image))
        if entries.count > 8 { entries.removeFirst() }
    }
}

/// A cancelled scrub never opens a page or writes it. Throttle expensive previews
/// until the finger pauses briefly; do not enqueue all 1,500 pages along its path.
@MainActor
private struct PageScrubberPreview: View {
    let page: PageSnapshot
    let model: EditorViewModel
    @State private var image: UIImage?
    @State private var imagePage: UUID?
    @State private var failedPage: UUID?
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(.white)
            if imagePage == page.id, let image { Image(uiImage: image).resizable().scaledToFit() }
            else if failedPage == page.id { Image(systemName: "doc.questionmark").foregroundStyle(.gray) }
            else { ProgressView().tint(.gray) }
        }
        .accessibilityIdentifier("pageScrubberPreview")
        .task(id: "\(page.id)-\(page.revision)") {
            image = nil; imagePage = nil; failedPage = nil
            let active = model.page?.id == page.id
            let candidate = active ? (model.page ?? page) : page
            if let cached = model.scrubThumbnails.lookup(candidate, live: active ? model.inkDisplayGeneration : nil) {
                image = cached; imagePage = page.id; return
            }
            do {
                try await Task.sleep(for: .milliseconds(65))
                let current = model.page?.id == page.id
                let source = current ? (model.page ?? page) : page
                let generation = current ? model.inkDisplayGeneration : nil
                let drawing = current ? model.canvas.drawing : nil
                await PDFRasterCache.shared.preparePreview(page: source, package: model.workspace.package)
                try Task.checkCancellation()
                let result = try await DocumentServices.compositeImage(page: source, drawing: drawing,
                    drawingLayerID: current ? model.drawingLayerID : nil, workspace: model.workspace,
                    maxDimension: 280, pdfMode: .preview)
                try Task.checkCancellation()
                model.scrubThumbnails.store(result, for: source, live: generation)
                image = result; imagePage = page.id
            } catch is CancellationError { }
            catch { if !Task.isCancelled { failedPage = page.id } }
        }
    }
}
