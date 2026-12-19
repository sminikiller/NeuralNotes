import SwiftUI
import PencilKit
import NeuralNotesCore

@MainActor
final class CanvasHost: UIView {
    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand]? { editorKeyCommands }
    override func didMoveToWindow() { super.didMoveToWindow(); if window != nil, model?.editingTextID == nil { becomeFirstResponder() } }
    let surface = PageSurfaceView()
    private(set) var paperDetail = VisiblePaperDetail()
    private(set) var emptyInkCover = VisiblePaperDetail()
    let foregroundObjects = ForegroundObjectsView()
    let layeredScene = LayerSceneView()
    let handwritingPreview = HandwritingPreview()
    let inkReplay = InkReplayOverlay()
    let markerReadability = MarkerReadabilityOverlay()
    let zoomNavigator = ZoomNavigator()
    let laserPointer = LaserPointerOverlay()
    let searchHighlight = SearchHighlightOverlay()
    let lensNotes = LensNotesOverlay()
    let lensBar = LensSelectionBar()
    private(set) var canvas: PKCanvasView
    private var lastSize = CGSize.zero
    // A first layout fits the sheet after aligning the layers. Center search
    // results only once the final scale and scroll limits are in place.
    private(set) var searchViewportReady = false
    private(set) var fitsPageWidth = false
    private(set) var viewportAnimationActive = false
    private var viewportAnimationGeneration = 0
    var interaction: CanvasInteraction?
    var selectionPageDrag: SelectionPageDragController?
    var textInput: CanvasTextInput?
    var drawingAssistant: CanvasDrawingAssistant?
    var rulerGuide: RulerGuideView?
    var protractorGuide: ProtractorGuideView?
    var pencilControls: PencilControls?
    var shapeHandles: ShapeHandlesOverlay?
    var snapGuides: SnapGuidesView?
    var diagramHandles: DiagramHandlesOverlay?
    var diagramPreview: DiagramDragPreview?
    weak var model: EditorViewModel?
    var flow: ContinuousCanvasFlow?
    var writingViewport: ZoomWritingGeometry?
    private var aligningWritingViewport = false
    private let inputShield = PendingPageInputShield()
    private var hintTask: Task<Void, Never>?
    let pullHint = UILabel()

    init(canvas: PKCanvasView) {
        self.canvas = canvas
        super.init(frame: .zero)
        backgroundColor = UIColor.secondarySystemBackground
        clipsToBounds = true
        surface.overrideUserInterfaceStyle = .light
        PaperInk.configure(canvas)
        PaperInk.configureNavigation(canvas, fingerDrawing: false)
        paperDetail.isHidden = true; paperDetail.isUserInteractionEnabled = false
        emptyInkCover.isHidden = true; emptyInkCover.isUserInteractionEnabled = false
        emptyInkCover.isOpaque = false; emptyInkCover.backgroundColor = .clear
        addSubview(surface); addSubview(paperDetail); addSubview(canvas); addSubview(emptyInkCover); addSubview(inkReplay)
        addSubview(markerReadability)
        foregroundObjects.isUserInteractionEnabled = false; foregroundObjects.isOpaque = false; foregroundObjects.backgroundColor = .clear
        addSubview(foregroundObjects)
        addSubview(layeredScene)
        handwritingPreview.attach(self); addSubview(handwritingPreview)
        canvas.backgroundColor = .clear; canvas.isOpaque = false
        canvas.alwaysBounceVertical = true
        pullHint.text = "Rilascia per avanzare · nuova pagina se sei all’ultima"
        pullHint.font = .preferredFont(forTextStyle: .caption1); pullHint.textAlignment = .center
        pullHint.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.95)
        pullHint.layer.cornerRadius = 12; pullHint.clipsToBounds = true; pullHint.isHidden = true
        pullHint.isUserInteractionEnabled = false; addSubview(pullHint)
        inputShield.isUserInteractionEnabled = true; inputShield.isOpaque = false; addSubview(inputShield)
        addSubview(zoomNavigator)
        insertSubview(searchHighlight, belowSubview: zoomNavigator)
        insertSubview(lensNotes, belowSubview: searchHighlight)
        addSubview(laserPointer)
        addSubview(lensBar)
        let guides = SnapGuidesView(host: self); snapGuides = guides; addSubview(guides)
        let preview = DiagramDragPreview(host: self); diagramPreview = preview; addSubview(preview)
    }
    required init?(coder: NSCoder) { return nil }

    /// Keep the host and viewport, but give each active page independent
    /// PencilKit tiles. Clearing a PKDrawing does not discard all native tiles.
    func replacePageCanvas() -> PKCanvasView {
        let previous = canvas
        let delegate = previous.delegate
        previous.delegate = nil
        previous.removeFromSuperview()
        viewportAnimationGeneration += 1
        viewportAnimationActive = false

        let fresh = PKCanvasView(frame: bounds)
        fresh.backgroundColor = .clear
        fresh.isOpaque = false
        fresh.alwaysBounceVertical = true
        fresh.accessibilityIdentifier = previous.accessibilityIdentifier
        fresh.maximumZoomScale = previous.maximumZoomScale
        fresh.minimumZoomScale = previous.minimumZoomScale
        fresh.contentSize = previous.contentSize
        fresh.contentInset = previous.contentInset
        fresh.setZoomScale(previous.zoomScale, animated: false)
        fresh.setContentOffset(previous.contentOffset, animated: false)
        PaperInk.configure(fresh)
        canvas = fresh
        insertSubview(fresh, belowSubview: emptyInkCover)
        interaction?.attach(to: fresh)
        drawingAssistant?.attach(to: fresh)
        fresh.delegate = delegate
        return fresh
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if lastSize != bounds.size { searchViewportReady = false }
        canvas.frame = bounds
        if writingViewport != nil { alignWritingViewport(); return }
        inputShield.frame = bounds
        pullHint.frame = CGRect(x: 12, y: max(0, bounds.height - 58), width: max(0, bounds.width - 24), height: 36)
        guard bounds.width > 0, bounds.height > 0 else { return }
        let size = CGSize(width: surface.page.width, height: surface.page.height)
        let reference = flow?.fitReference ?? size
        let fit = min((bounds.width - 24) / reference.width, (bounds.height - 24) / reference.height)
        let resized = lastSize != bounds.size
        let refit = lastSize == .zero || abs(lastSize.width - bounds.width) > 1
        let preservedZoom = canvas.zoomScale, preservedOffset = canvas.contentOffset
        if resized {
            if refit { canvas.zoomScale = 1 }
            canvas.contentSize = size
            canvas.minimumZoomScale = max(0.1, fit)
            canvas.maximumZoomScale = max(4, max(fit * 4, bounds.width / size.width))
            canvas.zoomScale = refit ? canvas.minimumZoomScale : max(canvas.minimumZoomScale, min(canvas.maximumZoomScale, preservedZoom))
            lastSize = bounds.size
        }
        // UIScrollView creates its pinch recognizer when zoom is enabled.
        // Configure it after setting the range, as well as on tool changes.
        PaperInk.configureNavigation(canvas, fingerDrawing: model?.fingerDrawing ?? false)
        if model?.tool == .shape { canvas.panGestureRecognizer.minimumNumberOfTouches = 2 }
        alignSurface()
        if resized && refit { fitPage(animated: false) }
        else if resized { canvas.setContentOffset(preservedOffset, animated: false); alignSurface() }
        if !searchViewportReady {
            searchViewportReady = true
            searchHighlight.update(self)
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let model, bounds.contains(point), model.loading || model.navigating { return inputShield }
        if model?.page?.layers != nil, bounds.contains(point), model?.inkReplayActive != true, !layeredScene.isReady { return inputShield }
        if let hit = super.hitTest(point, with: event) {
            if let handles = diagramHandles, hit.isDescendant(of: handles), hit !== handles { return hit }
            if let handles = shapeHandles, hit.isDescendant(of: handles), hit !== handles { return hit }
        }
        if let model, !model.zoomWritingOpen, !model.laserActive, let flow, flow.enabled, let touch = event?.allTouches?.first(where: { touch in
            let at = touch.location(in: self)
            return touch.phase == .began && hypot(at.x - point.x, at.y - point.y) < 2
        }), touch.type == .pencil || (model.fingerDrawing && touch.type == .direct) {
            if !flow.prepareInput(at: point) { return inputShield }
        }
        return super.hitTest(point, with: event)
    }

    private var pendingPDFDetail: Task<Void, Never>?

    /// Never delay the initial page preview. While drawing, collapse arriving
    /// high-resolution tiles into one refresh after the Pencil lifts.
    func deferPDFDetailIfWriting(_ note: Notification) -> Bool {
        guard model?.hasActiveStroke == true,
              !PDFRasterCache.affects(note, page: surface.page, package: surface.package, previewOnly: true) else { return false }
        if pendingPDFDetail == nil {
            let id = surface.page.id
            pendingPDFDetail = Task { [weak self] in
                repeat {
                    do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
                } while self?.model?.hasActiveStroke == true
                guard let self, !Task.isCancelled else { return }
                self.pendingPDFDetail = nil
                guard self.surface.page.id == id else { return }
                if !self.paperDetail.isHidden { self.paperDetail.setNeedsDisplay() }
                if !self.emptyInkCover.isHidden { self.emptyInkCover.setNeedsDisplay() }
                if !self.layeredScene.isHidden { self.layeredScene.setNeedsDisplay() }
                self.markerReadability.refreshPDFDetail()
            }
        }
        return true
    }

    func synchronizePage() {
        guard let model, let page = model.page else { return }
        if surface.page.id != page.id {
            pendingPDFDetail?.cancel(); pendingPDFDetail = nil
            // UIKit may keep the previous backing bitmap until the next draw.
            // Drop page-scoped presentation before exposing another document page.
            CATransaction.begin(); CATransaction.setDisableActions(true)
            interaction?.resetForPageChange()
            shapeHandles?.reset()
            diagramHandles?.cancel(); diagramPreview?.reset(); surface.interactionHiddenObjectIDs = []
            snapGuides?.show([])
            surface.layer.contents = nil
            surface.hiddenTextID = nil; surface.hiddenObjectID = nil
            paperDetail.resetForPageChange()
            emptyInkCover.resetForPageChange()
            markerReadability.reset()
            layeredScene.reset()
            foregroundObjects.layer.contents = nil
            inkReplay.resetForPageChange(self)
            searchHighlight.resetForPageChange()
            lensNotes.layer.contents = nil
            laserPointer.layer.contents = nil
            canvas.layer.removeAllAnimations()
            zoomNavigator.resetForPageChange()
            CATransaction.commit()
        }
        let changed = surface.page.id != page.id || surface.page.width != page.width || surface.page.height != page.height
        if surface.page != page { surface.page = page }
        let changedMode = flow?.updateSource() ?? false
        if changed || changedMode {
            if flow?.restorePendingViewport(for: page.id) != true { resetPage() }
        }
        interaction?.refresh(); textInput?.refresh(); alignSurface()
        pencilControls?.trackTool()
    }

    /// Cover stale native tiles with the current page, without changing the
    /// canvas opacity/alpha: UIKit must keep dispatching the first touch and
    /// scrolling gestures to the live canvas even when its drawing is empty.
    func updateNativeInkVisibility() {
        defer { handwritingPreview.update() }
        if model?.page?.layers != nil {
            if model?.inkReplayActive == true {
                layeredScene.reset(); emptyInkCover.resetForPageChange(); paperDetail.resetForPageChange()
                markerReadability.reset(); foregroundObjects.isHidden = true; return
            }
            canvas.layer.opacity = 1
            emptyInkCover.resetForPageChange(); paperDetail.resetForPageChange()
            markerReadability.reset(); foregroundObjects.isHidden = true
            layeredScene.update(self)
            return
        }
        if !layeredScene.isHidden { layeredScene.reset() }
        guard drawingAssistant?.hidesNativeStroke != true,
              !(model?.audio?.replayInk == true && model?.audio?.playingSessionID != nil) else {
            emptyInkCover.resetForPageChange(); return
        }
        canvas.layer.opacity = 1
        if canvas.drawing.strokes.isEmpty && model?.nativeInkInProgress != true {
            emptyInkCover.update(from: self, force: true)
            // The cover already renders the visible PDF/text at screen resolution.
            paperDetail.isHidden = true; paperDetail.layer.contents = nil
        } else {
            guard !emptyInkCover.isHidden else { return }
            // Reuse the already painted cover behind native ink. Re-rendering a
            // photograph or a PDF here would stall the first Pencil sample.
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let previous = paperDetail
            paperDetail = emptyInkCover
            emptyInkCover = previous
            emptyInkCover.resetForPageChange()
            insertSubview(paperDetail, belowSubview: canvas)
            insertSubview(emptyInkCover, aboveSubview: canvas)
            paperDetail.update(from: self)
            CATransaction.commit()
        }
    }

    func resetPage() {
        fitsPageWidth = false
        lastSize = .zero
        searchViewportReady = false
        // Fit and reset must target the same sheet even for the frame
        // before layout. The scroll view's top is the start of the book.
        canvas.setContentOffset(pageStartOffset, animated: false)
        setNeedsLayout()
    }

    func showPageInputHint(_ text: String) {
        hintTask?.cancel(); pullHint.text = text; pullHint.isHidden = false; bringSubviewToFront(pullHint)
        hintTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.pullHint.isHidden = true
        }
    }

    private var pageStartOffset: CGPoint {
        flow?.preferredOffset() ?? CGPoint(x: -canvas.contentInset.left, y: -canvas.contentInset.top)
    }

    func fitPage(animated: Bool) {
        let changes = {
            self.fitsPageWidth = false
            self.canvas.setZoomScale(self.canvas.minimumZoomScale, animated: false)
            self.alignSurface()
            self.canvas.setContentOffset(self.pageStartOffset, animated: false)
            self.alignSurface()
        }
        animateViewport(animated: animated, changes: changes)
    }

    /// Double tap alternates whole-page and edge-to-edge width. The explicit
    /// Pagina intera command still always restores the whole page.
    func togglePageZoom(animated: Bool) {
        layoutIfNeeded()
        guard bounds.width > 0, bounds.height > 0, surface.page.width > 0 else { return }
        if fitsPageWidth || canvas.zoomScale > canvas.minimumZoomScale * 1.01 {
            fitPage(animated: animated); return
        }
        let centerY = surface.convert(CGPoint(x: bounds.midX, y: bounds.midY), from: self).y
        let zoom = bounds.width / CGFloat(surface.page.width)
        let changes = {
            self.fitsPageWidth = true
            self.canvas.maximumZoomScale = max(self.canvas.maximumZoomScale, zoom)
            self.canvas.setZoomScale(zoom, animated: false)
            self.alignSurface()
            let height = CGFloat(self.surface.page.height) * zoom
            let y = height > self.bounds.height
                ? max(0, min(height - self.bounds.height, centerY * zoom - self.bounds.height / 2))
                : -(self.bounds.height - height) / 2
            self.canvas.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            self.alignSurface()
        }
        animateViewport(animated: animated, changes: changes)
    }

    private func animateViewport(animated: Bool, changes: @escaping () -> Void) {
        viewportAnimationGeneration += 1
        let generation = viewportAnimationGeneration
        viewportAnimationActive = animated
        publishViewportState()
        if animated {
            // Keep the same animation and touch handling as the device-tested
            // beta. Only publish "settled" after UIKit completes the animation.
            UIView.animate(withDuration: 0.25, animations: changes) { [weak self] _ in
                guard let self, self.viewportAnimationGeneration == generation else { return }
                self.viewportAnimationActive = false
                self.publishViewportState()
            }
        } else {
            changes()
            publishViewportState()
        }
    }

    func publishViewportState() {
        // Defer model writes out of updateUIView/layout; read current state
        // when the task runs, never a snapshot from an older zoom callback.
        Task { @MainActor [weak self] in
            guard let self, let model = self.model else { return }
            let moving = self.viewportAnimationActive || self.canvas.isZooming || self.canvas.isZoomBouncing
            let zoomed = self.fitsPageWidth || self.canvas.zoomScale > self.canvas.minimumZoomScale * 1.05
            if model.canvasViewportMoving != moving { model.canvasViewportMoving = moving }
            if model.canvasZoomed != zoomed { model.canvasZoomed = zoomed }
        }
    }

    func alignSurface() {
        if writingViewport != nil { alignWritingViewport(); return }
        defer { foregroundObjects.update(self); inkReplay.update(self); markerReadability.update(self); searchHighlight.update(self); lensNotes.update(self); lensBar.update(self); laserPointer.update(self); zoomNavigator.update(self); rulerGuide?.update(); protractorGuide?.update(); shapeHandles?.update(); diagramHandles?.update(); selectionPageDrag?.update(); updateNativeInkVisibility(); model?.zoomWritingController?.refreshOverview() }
        surface.updateResolution(zoom: 1, screenScale: window?.screen.scale ?? UIScreen.main.scale)
        if flow?.arrange() == true {
            if emptyInkCover.isHidden { paperDetail.update(from: self) }
            interaction?.refresh(); textInput?.layout(); return
        }
        let zoom = canvas.zoomScale
        let size = CGSize(width: surface.page.width, height: surface.page.height)
        let extent = CGSize(width: size.width * zoom, height: size.height * zoom)
        if canvas.contentSize != extent { canvas.contentSize = extent }
        surface.bounds = CGRect(origin: .zero, size: size)
        surface.transform = CGAffineTransform(scaleX: zoom, y: zoom)
        let sideMargin: CGFloat = fitsPageWidth ? 0 : 12
        let inset = UIEdgeInsets(top: max(12, (bounds.height - size.height * zoom) / 2),
            left: max(sideMargin, (bounds.width - size.width * zoom) / 2), bottom: 12, right: sideMargin)
        if canvas.contentInset != inset { canvas.contentInset = inset }
        surface.center = CGPoint(x: size.width * zoom / 2 - canvas.contentOffset.x,
                                 y: size.height * zoom / 2 - canvas.contentOffset.y)
        if emptyInkCover.isHidden { paperDetail.update(from: self) }
        interaction?.refresh()
        textInput?.layout()
    }
    func alignWritingViewport() {
        guard let viewport = writingViewport, !aligningWritingViewport else { return }
        aligningWritingViewport = true; defer { aligningWritingViewport = false }
        let z = CGFloat(viewport.zoom), size = CGSize(width: surface.page.width, height: surface.page.height)
        canvas.contentInset = .zero
        canvas.minimumZoomScale = z; canvas.maximumZoomScale = z
        canvas.zoomScale = z; canvas.contentSize = CGSize(width: size.width * z, height: size.height * z)
        let offset = CGPoint(x: viewport.x * z, y: viewport.y * z)
        if canvas.contentOffset != offset { canvas.setContentOffset(offset, animated: false) }
        surface.bounds = CGRect(origin: .zero, size: size); surface.transform = CGAffineTransform(scaleX: z, y: z)
        surface.center = CGPoint(x: size.width * z / 2 - offset.x, y: size.height * z / 2 - offset.y)
        paperDetail.update(from: self); updateNativeInkVisibility(); markerReadability.update(self); foregroundObjects.update(self)
    }
    func centerWritingArea(_ point: CGPoint, zoomFactor: CGFloat = 3) {
        guard let model, !model.interactionBusy, !model.navigating, !model.loading else { return }
        fitsPageWidth = false
        let zoom = min(canvas.maximumZoomScale, max(canvas.zoomScale, canvas.minimumZoomScale * zoomFactor))
        canvas.setZoomScale(zoom, animated: false); alignSurface()
        let x = max(-canvas.contentInset.left, min(canvas.contentSize.width + canvas.contentInset.right - bounds.width, point.x * zoom - bounds.width / 2))
        let y = max(-canvas.contentInset.top, min(canvas.contentSize.height + canvas.contentInset.bottom - bounds.height, point.y * zoom - bounds.height / 2))
        canvas.setContentOffset(CGPoint(x: x, y: y), animated: false); alignSurface()
    }
}

@MainActor
struct PencilCanvas: UIViewRepresentable {
    let model: EditorViewModel

    func makeUIView(context: Context) -> CanvasHost {
        let host = CanvasHost(canvas: model.canvas)
        host.surface.package = model.workspace.package
        host.surface.page = model.page ?? PageSnapshot()
        host.model = model
        host.flow = ContinuousCanvasFlow(host: host, model: model)
        model.pagePresenter = host
        model.canvas.delegate = context.coordinator
        context.coordinator.host = host
        host.interaction = CanvasInteraction(host: host, model: model)
        host.selectionPageDrag = SelectionPageDragController(host: host, model: model)
        host.textInput = CanvasTextInput(host: host, model: model)
        host.drawingAssistant = CanvasDrawingAssistant(host: host, model: model)
        model.drawingAssistant = host.drawingAssistant
        host.rulerGuide = RulerGuideView(host: host, model: model)
        host.protractorGuide = ProtractorGuideView(host: host, model: model)
        host.pencilControls = PencilControls(host: host, model: model)
        let shapeHandles = ShapeHandlesOverlay(host: host, model: model)
        host.shapeHandles = shapeHandles; host.addSubview(shapeHandles)
        let diagramHandles = DiagramHandlesOverlay(host: host, model: model)
        host.diagramHandles = diagramHandles; host.addSubview(diagramHandles)
        PaperInk.configureNavigation(model.canvas, fingerDrawing: model.fingerDrawing)
        return host
    }

    func updateUIView(_ host: CanvasHost, context: Context) {
        host.synchronizePage()
        if context.coordinator.lastFitRequest != model.fitPageRequest {
            context.coordinator.lastFitRequest = model.fitPageRequest
            host.layoutIfNeeded(); host.fitPage(animated: true)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let model: EditorViewModel
        weak var host: CanvasHost?
        var lastFitRequest = 0
        init(model: EditorViewModel) { self.model = model }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard canvasView === model.canvas else { return }
            let start = model.tool == .pen ? model.inkGestureBaseline?.strokes.count : nil
            model.drawingChanged(penStart: start)
        }
        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) { model.strokeBegan() }
        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) { model.strokeEnded() }
        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            host?.alignSurface()
            host?.publishViewportState()
        }
        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
            host?.publishViewportState()
        }
        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            host?.alignSurface(); host?.publishViewportState()
        }
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            host?.alignSurface()
            let ready = scrollView.isDragging && readyForNext(scrollView)
            if ready { host?.pullHint.text = "Rilascia per avanzare · nuova pagina se sei all’ultima" }
            host?.pullHint.isHidden = !ready
        }
        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { host?.flow?.dragBegan() }
        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { host?.flow?.scrollSettled() }
        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            let advance = readyForNext(scrollView); host?.pullHint.isHidden = true
            if advance { Task { await model.advanceOrAddPage() } }
            else if !decelerate { host?.flow?.scrollSettled() }
        }
        private func readyForNext(_ scroll: UIScrollView) -> Bool {
            let enabled = model.currentWorkspace.pullNext
            guard enabled, model.pageNavigation == .single, model.hasLease, !model.interactionBusy, !model.navigating, !model.loading,
                  model.canvas.zoomScale <= model.canvas.minimumZoomScale * 1.05, let page = model.page else { return false }
            let height = CGFloat(page.height) * model.canvas.zoomScale
            let end = max(-scroll.contentInset.top, height - scroll.bounds.height + scroll.contentInset.bottom)
            return scroll.contentOffset.y - end > 110
        }
    }
}
