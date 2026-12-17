import UIKit
import PencilKit
import NeuralNotesCore

/// The PKCanvasView is the only scroll view. Adjacent paper/ink previews share
/// its coordinates; changing the active page rebases the offset without snapping.
@MainActor
final class ContinuousCanvasFlow {
    private struct Cached {
        let page: PageSnapshot
        var drawing: PKDrawing?
        let image: UIImage
        let imageCost: Int
        var drawingCost: Int
    }
    private struct Viewport {
        let documentPoint: CGPoint, zoom: CGFloat, bounds: CGSize, target: UUID
    }
    weak var host: CanvasHost?
    weak var model: EditorViewModel?
    private(set) var layout = ContinuousPageLayout(pages: [])
    private var cache: [UUID: Cached] = [:]
    private var previews: [UUID: UIImageView] = [:]
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private struct LiveSize: Equatable {
        let id: UUID
        let width, height: Double
    }
    private var layoutRevision: UInt64?
    private var liveSize: LiveSize?
    private(set) var layoutBuilds = 0
    private var previewTail: Task<Void, Never>?
    private var previewAfterInk: Task<Void, Never>?
    private var tokens: [UUID: UUID] = [:]
    private var failures: [UUID: PageSnapshot] = [:]
    private var pending: Viewport?
    private var arranging = false
    private var previouslyEnabled = false
    private var pendingInputHint = false
    var enabled: Bool { model?.pageNavigation == .vertical }

    init(host: CanvasHost, model: EditorViewModel) { self.host = host; self.model = model; _ = updateSource() }

    @discardableResult
    func updateSource() -> Bool {
        guard let model else { return false }
        let changedMode = enabled != previouslyEnabled; previouslyEnabled = enabled
        if enabled {
            // The live template may differ from the last saved header. A pen
            // update, by contrast, must not scan every page to decide this.
            var overrideSize: LiveSize?
            if let active = model.page, let stored = model.storedPage(active.id),
               active.width != stored.width || active.height != stored.height {
                overrideSize = LiveSize(id: active.id, width: active.width, height: active.height)
            }
            if layoutRevision != model.pageLayoutRevision || liveSize != overrideSize {
                var source = model.pages
                if let size = overrideSize, let index = model.pageOrder[size.id] {
                    source[index].width = size.width; source[index].height = size.height
                }
                layout = ContinuousPageLayout(pages: source)
                layoutRevision = model.pageLayoutRevision
                liveSize = overrideSize
                layoutBuilds += 1
            }
        }
        if !enabled {
            previewAfterInk?.cancel(); previewAfterInk = nil
            for task in tasks.values { task.cancel() }; tasks = [:]; tokens = [:]
            for view in previews.values { view.removeFromSuperview() }; previews = [:]; cache = [:]; failures = [:]; pending = nil
        }
        return changedMode
    }

    var fitReference: CGSize? {
        enabled ? CGSize(width: layout.width, height: layout.maximumPageHeight) : nil
    }

    func preferredOffset() -> CGPoint? {
        guard enabled, let host else { return nil }
        let margin = max(12, (host.bounds.height - CGFloat(layout.maximumPageHeight) * host.canvas.zoomScale) / 2)
        return CGPoint(x: -host.canvas.contentInset.left, y: -margin)
    }

    @discardableResult
    func arrange() -> Bool {
        guard enabled, !arranging, let host, let frame = layout.frame(host.surface.page.id) else { return enabled }
        arranging = true; defer { arranging = false }
        let canvas = host.canvas, z = max(0.001, canvas.zoomScale)
        let size = CGSize(width: frame.width, height: frame.height)
        let extent = CGSize(width: size.width * z, height: size.height * z)
        if canvas.contentSize != extent { canvas.contentSize = extent }
        // A document-wide margin is independent of which sheet is active.
        // Mixed PDF page heights must not change the scroll limits on rebasing.
        let topMargin = max(12, (host.bounds.height - CGFloat(layout.maximumPageHeight) * z) / 2)
        let side = max(host.fitsPageWidth ? 0 : 12, (host.bounds.width - extent.width) / 2)
        let insets = UIEdgeInsets(top: CGFloat(frame.y) * z + topMargin, left: side,
            bottom: CGFloat(max(0, layout.height - frame.maxY)) * z + topMargin, right: side)
        if canvas.contentInset != insets { canvas.contentInset = insets }
        host.surface.bounds = CGRect(origin: .zero, size: size)
        host.surface.transform = CGAffineTransform(scaleX: z, y: z)
        host.surface.center = CGPoint(x: extent.width / 2 - canvas.contentOffset.x, y: extent.height / 2 - canvas.contentOffset.y)
        updatePreviews(active: frame)
        return true
    }

    func restorePendingViewport(for id: UUID) -> Bool {
        guard let pending, pending.target == id, let host, pending.bounds == host.bounds.size,
              let frame = layout.frame(id) else { self.pending = nil; return false }
        self.pending = nil
        host.canvas.setZoomScale(pending.zoom, animated: false)
        _ = arrange()
        host.canvas.setContentOffset(CGPoint(x: (pending.documentPoint.x - CGFloat(frame.x)) * pending.zoom,
            y: (pending.documentPoint.y - CGFloat(frame.y)) * pending.zoom), animated: false)
        _ = arrange()
        return true
    }

    func dragBegan() {
        guard enabled, let model, !model.interactionBusy else { return }
        // A page switch flushes dirty ink before handing off ownership.
        // Serializing the drawing at finger-down stalls the first scroll frame.
        _ = arrange()
    }

    func prepareVisiblePages() async {
        _ = arrange()
        let jobs = Array(tasks.values)
        for task in jobs { await task.value }
    }

    func scrollSettled() {
        guard enabled, pending == nil, let host, let model, !model.interactionBusy,
              !model.loading, !model.navigating, let active = layout.frame(host.surface.page.id) else { return }
        let z = max(0.001, host.canvas.zoomScale)
        let top = Double(host.canvas.contentOffset.y / z) + active.y
        guard let id = layout.mostVisible(top: top, height: Double(host.bounds.height / z)), id != model.page?.id else { return }
        activate(id)
    }

    func page(at point: CGPoint) -> UUID? {
        guard enabled, let host, let active = layout.frame(host.surface.page.id) else { return nil }
        let z = max(0.001, host.canvas.zoomScale)
        return layout.page(atX: Double((point.x + host.canvas.contentOffset.x) / z) + active.x,
                           y: Double((point.y + host.canvas.contentOffset.y) / z) + active.y)
    }

    /// Return true only if native PencilKit can receive this very touch safely.
    func prepareInput(at point: CGPoint) -> Bool {
        guard enabled, let host, let model else { return true }
        guard let id = page(at: point) else { return false } // the small paper gap
        if id == model.page?.id { return true }
        guard !model.interactionBusy else { return false }
        captureViewport(target: id)
        if let ready = cache[id], let drawing = ready.drawing, model.activatePreparedPage(ready.page, drawing: drawing) {
            host.synchronizePage(); return true
        }
        // A cold, small native drawing can be installed synchronously before
        // UIKit dispatches the very first Pencil touch. No preview rasterization
        // belongs on this input path; larger files keep the safe async route.
        if cache[id] == nil, !model.dirty, !model.saving, let target = model.storedPage(id) {
            do {
                let drawing: PKDrawing
                if let file = target.drawingFile {
                    let url = try NativeArchive.fileURL(file, in: model.workspace.package)
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size <= 8 * 1024 * 1024 else { throw WorkspaceFailure.oversizedImport }
                    drawing = try PKDrawing(data: Data(contentsOf: url, options: .mappedIfSafe))
                } else { drawing = PKDrawing() }
                if model.activatePreparedPage(target, drawing: drawing) { host.synchronizePage(); return true }
            } catch { /* The asynchronous reader retains recovery/error handling. */ }
        }
        pending = nil
        pendingInputHint = true
        host.showPageInputHint("Apertura pagina…")
        activate(id)
        return false
    }

    func activateAtPoint(_ point: CGPoint) {
        guard let id = page(at: point), id != model?.page?.id else { return }
        activate(id)
    }

    private func activate(_ id: UUID) {
        guard pending == nil, let host, let model, !model.interactionBusy, !model.navigating,
              let target = model.storedPage(id) else { return }
        captureViewport(target: id)
        // installPage rebases the existing viewport. Use the prefetched native ink
        // before switching through the asynchronous navigation/loading states.
        if let ready = cache[id], let drawing = ready.drawing, model.activatePreparedPage(ready.page, drawing: drawing) {
            if host.surface.page.id != id { host.synchronizePage() }
            if pendingInputHint { host.showPageInputHint("Pagina pronta: inizia a scrivere."); pendingInputHint = false }
            return
        }
        Task { [weak self, weak model] in
            guard let self, let model else { return }
            await model.select(target)
            if model.page?.id == id {
                self.host?.synchronizePage()
                if self.pendingInputHint { self.host?.showPageInputHint("Pagina pronta: inizia a scrivere.") }
            }
            else { self.pending = nil }
            self.pendingInputHint = false
        }
    }

    private func captureViewport(target: UUID) {
        guard let host, let active = layout.frame(host.surface.page.id) else { return }
        let z = max(0.001, host.canvas.zoomScale)
        pending = Viewport(documentPoint: CGPoint(x: host.canvas.contentOffset.x / z + CGFloat(active.x),
            y: host.canvas.contentOffset.y / z + CGFloat(active.y)), zoom: z, bounds: host.bounds.size, target: target)
    }

    private func updatePreviews(active: ContinuousPageLayout.Frame) {
        guard let host, let model else { return }
        let z = max(0.001, host.canvas.zoomScale)
        let top = Double(host.canvas.contentOffset.y / z) + active.y
        let visibleHeight = Double(host.bounds.height / z)
        let candidates = layout.frames(intersecting: top - visibleHeight, through: top + visibleHeight * 2)
            .filter { $0.id != active.id }
            .sorted { abs(($0.y + $0.height / 2) - (top + visibleHeight / 2)) < abs(($1.y + $1.height / 2) - (top + visibleHeight / 2)) }
        let wanted = Set(candidates.prefix(PreviewBudget.maximumPrefetchedPages).map(\.id))
        for id in Array(previews.keys) where !wanted.contains(id) { previews.removeValue(forKey: id)?.removeFromSuperview() }
        for id in Array(cache.keys) where !wanted.contains(id) && id != active.id { cache.removeValue(forKey: id) }
        for id in Array(failures.keys) where !wanted.contains(id) { failures.removeValue(forKey: id) }
        for id in Array(tasks.keys) where !wanted.contains(id) { tasks.removeValue(forKey: id)?.cancel(); tokens.removeValue(forKey: id) }
        for frame in candidates.prefix(PreviewBudget.maximumPrefetchedPages) {
            let view: UIImageView
            if let existing = previews[frame.id] { view = existing }
            else {
                view = UIImageView(); view.contentMode = .scaleToFill; view.backgroundColor = .secondarySystemBackground
                view.isUserInteractionEnabled = false; view.accessibilityIdentifier = "continuousPagePreview-\(frame.id)"
                view.isAccessibilityElement = true; view.accessibilityLabel = "Anteprima pagina"
                let label = UILabel(); label.tag = 81; label.text = "Caricamento pagina…"
                label.font = .preferredFont(forTextStyle: .caption1); label.textAlignment = .center; label.numberOfLines = 0
                label.autoresizingMask = [.flexibleWidth, .flexibleHeight]; label.frame = view.bounds
                view.addSubview(label)
                host.insertSubview(view, belowSubview: host.surface); previews[frame.id] = view
            }
            view.frame = CGRect(x: CGFloat(frame.x - active.x) * z - host.canvas.contentOffset.x,
                y: CGFloat(frame.y - active.y) * z - host.canvas.contentOffset.y,
                width: CGFloat(frame.width) * z, height: CGFloat(frame.height) * z)
            guard let page = model.storedPage(frame.id) else { continue }
            if let ready = cache[page.id], ready.page == page {
                if view.image !== ready.image { view.image = ready.image }
                view.viewWithTag(81)?.isHidden = true
            }
            else {
                // The preview view belongs exclusively to this UUID. Keep its
                // previous bitmap on screen while its replacement is being drawn.
                view.viewWithTag(81)?.isHidden = view.image != nil
                if failures[page.id] != page { loadPreview(page) }
            }
        }
    }

    // Keep only one wake-up for the viewport. A long pen stroke must not
    // accumulate waiting page snapshots, decoded drawings or stale requests.
    private func deferPreviewDuringInk() -> Bool {
        guard model?.hasActiveStroke == true else { return false }
        if previewAfterInk == nil {
            previewAfterInk = Task { [weak self] in
                while self?.host != nil && self?.model?.hasActiveStroke == true {
                    do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                }
                guard !Task.isCancelled, let self else { return }
                self.previewAfterInk = nil
                guard self.enabled, let id = self.host?.surface.page.id, self.model?.page?.id == id,
                      let active = self.layout.frame(id) else { return }
                self.updatePreviews(active: active)
            }
        }
        return true
    }

    private func loadPreview(_ page: PageSnapshot) {
        guard tokens[page.id] == nil, let model, !deferPreviewDuringInk() else { return }
        let token = UUID(); tokens[page.id] = token
        let previous = previewTail
        tasks[page.id] = Task { [weak self, workspace = model.workspace] in
            // Decode/rasterize one neighbour at a time, with bounded prefetch.
            await previous?.value
            guard let self else { return }
            defer { if self.tokens[page.id] == token { self.tokens.removeValue(forKey: page.id); self.tasks.removeValue(forKey: page.id) } }
            do {
                try Task.checkCancellation()
                guard !self.deferPreviewDuringInk() else { return }
                await PDFRasterCache.shared.preparePreview(page: page, package: workspace.package)
                try Task.checkCancellation()
                guard !self.deferPreviewDuringInk() else { return }
                let bytes = try await workspace.drawing(page)
                try Task.checkCancellation()
                guard !self.deferPreviewDuringInk() else { return }
                let drawing = try bytes.map { try PKDrawing(data: $0) } ?? PKDrawing()
                let image = try await DocumentServices.compositeImage(page: page, drawing: drawing, drawingLayerID: page.id, workspace: workspace, maxDimension: CGFloat(PreviewBudget.previewDimension), pdfMode: .preview)
                try Task.checkCancellation()
                // Layered pages can suspend while reading the other layers.
                guard self.tokens[page.id] == token, !self.deferPreviewDuringInk(),
                      self.model?.storedPage(page.id) == page else { return }
                let imageCost = (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0)
                let points = drawing.strokes.reduce(0) { $0 + $1.path.count }
                let keep = PreviewBudget.canRetainDrawing(encodedBytes: bytes?.count ?? 0, controlPoints: points, imageBytes: imageCost)
                self.cache[page.id] = Cached(page: page, drawing: keep ? drawing : nil, image: image,
                    imageCost: imageCost, drawingCost: keep ? PreviewBudget.drawingCost(encodedBytes: bytes?.count ?? 0, controlPoints: points) : 0)
                self.enforceBudget()
                self.previews[page.id]?.image = image
                self.previews[page.id]?.viewWithTag(81)?.isHidden = true
                self.failures.removeValue(forKey: page.id)
            } catch is CancellationError { }
            catch {
                self.failures[page.id] = page
                self.previews[page.id]?.accessibilityLabel = "Anteprima non disponibile: tocca per aprire la pagina"
                (self.previews[page.id]?.viewWithTag(81) as? UILabel)?.text = "Anteprima non disponibile\nTocca per aprire"
            }
        }
        previewTail = tasks[page.id]
    }
    private func enforceBudget() {
        var cost = cache.values.reduce(0) { $0 + $1.imageCost + $1.drawingCost }
        // Keep all visible thumbnails. Releasing the heaviest prefetched vector
        // snapshots avoids a reload loop and lets the active canvas own the ink.
        for id in cache.keys.sorted(by: { (cache[$0]?.drawingCost ?? 0) > (cache[$1]?.drawingCost ?? 0) }) {
            guard cost > PreviewBudget.maximumBytes else { break }
            cost -= cache[id]?.drawingCost ?? 0; cache[id]?.drawing = nil; cache[id]?.drawingCost = 0
        }
    }
}

/// Only used while an uncached page is being opened, or for the paper gap.
/// It prevents a first stroke from being written into the wrong page's file.
@MainActor
final class PendingPageInputShield: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
}
