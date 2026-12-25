import SwiftUI
import PencilKit
import Observation
import NeuralNotesCore

enum InkTool: String, CaseIterable {
    case pen = "Penna", marker = "Evidenziatore", eraser = "Gomma", lasso = "Lazo"
    case objects = "Oggetti", audioLink = "Ascolta tratto", text = "Testo con Pencil", shape = "Forme"
    case lens = "Lente AI"
    var icon: String {
        switch self {
        case .pen: return "pencil.tip"; case .marker: return "highlighter"; case .eraser: return "eraser"
        case .lasso: return "lasso"; case .objects: return "cursorarrow.and.square.on.square.dashed"; case .audioLink: return "waveform"
        case .text: return "character.cursor.ibeam"
        case .shape: return "circle.square"
        case .lens: return "sparkle.magnifyingglass"
        }
    }
}

@MainActor
protocol EditorPagePresenter: AnyObject {
    func presentPage(_ target: PageSnapshot, load: @MainActor () async throws -> Void) async throws
}

/// Page numbers and scrubber identity change with the order, never with ink.
struct EditorPageOrder {
    let identity = UUID()
    let ids: [UUID]
    private let positions: [UUID: Int]

    init(_ ids: [UUID]) {
        self.ids = ids
        positions = Dictionary(zip(ids, ids.indices), uniquingKeysWith: { first, _ in first })
    }

    subscript(_ id: UUID) -> Int? { positions[id] }
}

@MainActor @Observable
final class EditorViewModel {
    let workspace: DocumentWorkspace
    @ObservationIgnored private(set) var canvas = PKCanvasView()
    @ObservationIgnored weak var pagePresenter: (any EditorPagePresenter)?
    @ObservationIgnored let scrubThumbnails = ScrubThumbnailCache()
    private var storedPages: [PageSnapshot] = []
    private(set) var pageOrder = EditorPageOrder([])
    private(set) var pageLayoutRevision: UInt64 = 0
    private(set) var studyPagesRevision: UInt64 = 0
    @ObservationIgnored private(set) var studyUpdatedIndices: [Int]?

    // Bulk replacements include import, deletion, reordering and disk history.
    // Individual saves take the narrow path below, without copying the list
    // into the PDF inspector or invalidating the entire document on each save.
    var pages: [PageSnapshot] {
        get { storedPages }
        set {
            storedPages = newValue
            let ids = newValue.map(\.id)
            if ids != pageOrder.ids { pageOrder = EditorPageOrder(ids) }
            pageLayoutRevision &+= 1
            cachedStudyFiles = nil
            studyUpdatedIndices = nil
            studyPagesRevision &+= 1
        }
    }

    func storedPage(_ id: UUID) -> PageSnapshot? {
        guard let index = pageOrder[id] else { return nil }
        return storedPages[index]
    }

    func updateStoredPages(_ updates: [PageSnapshot]) {
        var changed: [Int] = []
        var rebuild = false, resized = false
        for current in updates {
            guard let index = pageOrder[current.id] else { continue }
            let old = storedPages[index]
            storedPages[index] = current
            let sizeChanged = old.width != current.width || old.height != current.height
            if sizeChanged { resized = true }
            if old.pdfFile != current.pdfFile || old.pdfIndex != current.pdfIndex {
                rebuild = true
            } else if current.pdfFile != nil, sizeChanged || Self.studyMarksChanged(old, current) {
                changed.append(index)
            }
        }
        if resized { pageLayoutRevision &+= 1 }
        guard rebuild || !changed.isEmpty else { return }
        if rebuild { cachedStudyFiles = nil }
        studyUpdatedIndices = rebuild ? nil : changed
        studyPagesRevision &+= 1
    }

    private static func studyMarksChanged(_ old: PageSnapshot, _ current: PageSnapshot) -> Bool {
        guard old.pdfMarkups == current.pdfMarkups else { return true }
        guard current.pdfMarkups?.isEmpty == false else { return false }
        // Layer drawing filenames rotate on every save. Only visibility,
        // opacity and membership can change the PDF annotation projection.
        return !(old.layers ?? []).elementsEqual(current.layers ?? []) {
            $0.id == $1.id && $0.isVisible == $1.isVisible && $0.opacity == $1.opacity &&
                $0.composition == $1.composition
        }
    }

    @ObservationIgnored private var cachedStudyFiles: [String]?
    var studyPDFFiles: [String] {
        _ = studyPagesRevision
        if let cachedStudyFiles { return cachedStudyFiles }
        let files = Set(pages.compactMap(\.pdfFile)).sorted()
        cachedStudyFiles = files
        return files
    }
    var sections: [NotebookSection] = []
    var page: PageSnapshot?
    var studyReview = false
    var studyToolBeforeReview = InkTool.pen
    var tool = InkTool.pen
    @ObservationIgnored var toolBeforeLens = InkTool.pen
    var lensArea: CGRect?
    var lensTextSelection: String?
    var lensPrefersPopup = false
    var lensRequest = 0
    /// The Lens conversation about the last selection, the tab of the Lens side panel,
    /// a request to show that panel, the note outlined after a jump and the note to edit.
    var lensSession: LensSession?
    var lensTab = LensTab.selection
    var lensPanelRequest = 0
    var lensNoteFocus: LensNoteFocus?
    var lensNoteEditor: LensNoteEditTarget?
    /// Words picked with the Lens and waiting for a command, their highlight, and a
    /// search to start from them.
    var lensPick: LensPick?
    var lensHighlight: LensHighlight?
    var pendingSearchQuery: String?
    /// Where the last Lens gesture was, in editor view coordinates, and the notebook title as subject.
    @ObservationIgnored var lensAnchor: CGRect?
    var lensSubject = ""
    var searchRequest = 0
    var globalSearchRequest = 0
    var openNotebookRequest = 0
    var closeNotebookRequest = 0
    var globalSearchDestinationRequest = 0
    var pendingGlobalSearch: EditorSearchDestination?
    var focusRequest = 0
    var selectionImageShareRequest = 0
    var objectEditorRequest = 0
    var imageStraightenRequest = 0
    var imageCropRequest = 0
    var ink = Color.black
    var thickness: Double = 3
    var selectionWidth: Double = 3
    var fingerDrawing = false
    var workspaces = NotebookWorkspaces.starter()
    var shapeKind = ShapeKind.line
    var rulerActive = false
    var rulerGuide = RulerGuide()
    var protractorActive = false
    var protractorGuide = ProtractorGuide()
    var protractorMeasure = false
    var protractorRays: [Double] = []
    var guideReadout: String?
    @ObservationIgnored var protractorDrawing = false
    @ObservationIgnored var workspaceSettingsDirty = false
    @ObservationIgnored var workspaceSaveTask: Task<Void, Never>?
    @ObservationIgnored weak var drawingAssistant: CanvasDrawingAssistant?
    @ObservationIgnored var inkDisplayGeneration = UUID()
    @ObservationIgnored var inkGestureGeneration = UUID()
    @ObservationIgnored var inkGestureBaseline: PKDrawing?
    @ObservationIgnored var eraserCompositionToken: UUID?
    @ObservationIgnored var pendingHeldShape: (page: UUID, kind: ShapeKind, samples: [StrokeSample])?
    @ObservationIgnored var pendingShapeRecognition: ShapeRecognitionResult?
    @ObservationIgnored var pendingAutomaticRecognition = false
    var markerRecovery: MarkerRecovery?
    var recognitionNotice: String?
    @ObservationIgnored var recognitionNoticeTask: Task<Void, Never>?
    var shapeStyleRequest = 0
    var connectorStyleRequest = 0
    var diagramLabelEditor: DiagramLabelEditTarget?
    var pageNavigation = PageNavigationMode.single {
        didSet {
            UserDefaults.standard.set(pageNavigation.rawValue, forKey: "editor.navigation.\(workspace.documentID)")
            canvasZoomed = false; fitPageRequest += 1
        }
    }
    var drawingShape = false
    @ObservationIgnored var movingObjects = false
    var nativeInkInProgress: Bool { usingInkTool }
    var hasActiveStroke: Bool { usingInkTool || drawingShape || movingObjects }
    var handwriting: HandwritingSession?
    var interactionBusy: Bool { usingInkTool || editingTextID != nil || drawingShape || movingObjects || handwriting != nil }
    var fitPageRequest = 0
    var canvasZoomed = false
    var canvasViewportMoving = false
    var showZoomNavigator = false
    var zoomWritingOpen = false
    @ObservationIgnored weak var zoomWritingController: ZoomWritingController?
    var laserActive = false
    var searchFocus: SearchFocusRequest?
    var editingTextID: UUID?
    @ObservationIgnored var textEditBefore: EditorContentState?
    private var selectedObjectStorage: Set<UUID> = []
    var selectedIDs: Set<UUID> {
        get { selectedObjectStorage }
        set {
            if let page, page.layers != nil {
                selectedObjectStorage = newValue.intersection(PageLayers.editableObjectIDs(in: page, layerID: activeLayerID ?? page.id))
            } else { selectedObjectStorage = newValue }
        }
    }
    var selectionPageDragMode = false {
        didSet {
            guard oldValue != selectionPageDragMode else { return }
            if !selectionPageDragMode { activeSelectionPageDrag = nil }
            configureTool()
        }
    }
    var selectionDragCopy = false
    var selectionDropPending = false
    @ObservationIgnored let pageDropTargets = NSMapTable<NSUUID, UIView>.strongToWeakObjects()
    @ObservationIgnored let selectionDragOwner = UUID()
    @ObservationIgnored var activeSelectionPageDrag: SelectionPageDragRecord?
    var selectionIncludesInk = false
    var selectedStrokeIndices: Set<Int>?
    var selectedInkBounds: CGRect {
        guard let selectedStrokeIndices else { return canvas.drawing.bounds }
        let strokes = canvas.drawing.strokes
        let rect = selectedStrokeIndices.reduce(CGRect.null) { bounds, index in
            strokes.indices.contains(index) ? bounds.union(strokes[index].renderBounds) : bounds
        }
        return rect.isNull ? .zero : rect
    }
    var selectedObjectID: UUID? {
        get { selectedIDs.first }
        set {
            selectedIDs = newValue.map { [$0] } ?? []
            selectionIncludesInk = false; selectedStrokeIndices = nil
            // A thumbnail drag belongs to the old selection. Cut, history or
            // loading another page must release the handles immediately.
            if selectionPageDragMode { selectionPageDragMode = false }
        }
    }
    var multiSelection = false
    var selectRectangle = false
    var selectFreehand = false
    var history = EditHistory<EditorEdit>()
    @ObservationIgnored private var lastHistoryCost: (page: PageSnapshot, bytes: Int)?

    /// PDF word marks can dominate the serialized page. Consecutive Pencil
    /// strokes usually share all metadata, including the same copy-on-write arrays.
    func cachedHistoryBytes(for value: PageSnapshot) -> Int? {
        guard let lastHistoryCost, lastHistoryCost.page == value else { return nil }
        return lastHistoryCost.bytes
    }
    nonisolated static func encodedHistoryBytes(_ value: PageSnapshot) -> Int {
        (try? JSONEncoder().encode(value).count) ?? 0
    }
    func cacheHistoryBytes(_ bytes: Int, for snapshot: PageSnapshot) {
        lastHistoryCost = (snapshot, bytes)
    }
    func historyMetadataBytes(_ value: PageSnapshot) -> Int {
        if let cached = cachedHistoryBytes(for: value) { return cached }
        // A save can advance the revision and drawing references while a clip
        // is encoding. Reuse its undo budget only for identical editable
        // content, without re-encoding a large annotated page on the UI thread.
        if let previous = lastHistoryCost, previous.page.id == value.id,
           previous.page.revision != value.revision,
           EditorContentState(page: previous.page, drawing: nil) == EditorContentState(page: value, drawing: nil) {
            return previous.bytes
        }
        let bytes = Self.encodedHistoryBytes(value)
        cacheHistoryBytes(bytes, for: value)
        return bytes
    }
    var applyingHistory = false
    @ObservationIgnored var editBeforeGesture: EditorContentState?
    @ObservationIgnored private var usingInkTool = false
    @ObservationIgnored private var finishingInkGesture = false
    @ObservationIgnored private var gestureCommitTask: Task<Void, Never>?
    @ObservationIgnored private let leaseOwner = UUID()
    private(set) var hasLease = false
    var error: String?
    var dirty = false
    @ObservationIgnored var backupMetadata: Notebook?
    @ObservationIgnored private var maintenanceTask: Task<Void, Never>?
    @ObservationIgnored private var maintenanceGeneration = UUID()
    @ObservationIgnored var maintenanceDelay: Duration = .seconds(8)
    var openingTimings: [String: Double] = [:]
    var backupWarning: String?
    func cancelMaintenance() {
        maintenanceGeneration = UUID(); maintenanceTask?.cancel(); maintenanceTask = nil
    }
    func scheduleMaintenance() {
        cancelMaintenance()
        let generation = maintenanceGeneration, delay = maintenanceDelay
        maintenanceTask = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.maintenanceGeneration == generation else { return }
            defer { if self.maintenanceGeneration == generation { self.maintenanceTask = nil } }
            guard self.hasLease, !self.interactionBusy, !self.dirty, !self.saving, !self.loading, !self.navigating,
                  self.audio?.recording != true else { return }
            _ = try? await self.workspace.indexedChunks()
            guard !Task.isCancelled else { return }
            if UserDefaults.standard.object(forKey: "backup.automatic") as? Bool != false, let metadata = self.backupMetadata {
                do {
                    let created = try await self.workspace.createAutomaticBackup(metadata: metadata)
                    let latest: URL?
                    if let created { latest = created } else { latest = try await self.workspace.automaticBackups().first?.url }
                    if let latest { _ = try await ExternalBackupWriter.shared.copy(latest, documentID: self.workspace.documentID) }
                    self.backupWarning = nil
                }
                catch is CancellationError { return }
                catch { self.backupWarning = "Backup automatico da riprovare: \(error.localizedDescription)" }
            }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard self.hasLease, !self.hasActiveStroke, !self.dirty, self.audio?.recording != true,
                  UserDefaults.standard.object(forKey: "search.automaticOCR") as? Bool != false,
                  let page = self.page, page.revision > 0,
                  await self.workspace.needsAutomaticOCR(pageID: page.id, revision: page.revision) else { return }
            do {
                let drawing = self.canvas.drawing
                let prepared = await PDFRasterCache.shared.prepareDetail(page: page, package: self.workspace.package,
                    bounds: CGRect(x: 0, y: 0, width: page.width, height: page.height), scale: min(2, 1600 / max(page.width, page.height)))
                guard prepared, !Task.isCancelled, self.hasLease, !self.hasActiveStroke, !self.dirty,
                      self.page?.id == page.id, self.page?.revision == page.revision else { return }
                let image = try await DocumentServices.compositeImage(page: page, drawing: drawing, drawingLayerID: self.activeLayerID, workspace: self.workspace, maxDimension: 1600, layers: .all, pdfMode: .interactive)
                guard !Task.isCancelled, !self.hasActiveStroke, let bitmap = image.cgImage else { return }
                let text = try await VisionOCRService().recognize(bitmap: OCRBitmap(image: bitmap)).map(\.text).joined(separator: "\n")
                _ = try await self.workspace.storeAutomaticOCR(pageID: page.id, revision: page.revision, text: text)
                _ = try await self.workspace.indexedChunks()
            } catch { /* OCR is derived and optional; notebook contents remain authoritative. */ }
        }
    }
    var saving = false
    var loading = false
    var navigating = false
    var status = "Apertura…"
    var audio: AudioController?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var savingTask: Task<Bool, Never>?
    @ObservationIgnored private var strokeTime: (UUID, Double)?
    @ObservationIgnored private var signaturesBeforeStroke = Set<String>()
    @ObservationIgnored private var recoveredFromPrevious = false
    // Nil is the legacy base owner. Layer switching is not exposed in the UI
    // until the inactive-layer compositor and scoped tools are installed.
    var activeLayerID: UUID?
    var drawingLayerID: UUID? { page.map { activeLayerID ?? $0.id } }
    var activeLayerName: String? {
        guard let page, (page.layers?.count ?? 1) > 1 else { return nil }
        return PageLayers.ordered(in: page).first(where: { $0.id == (activeLayerID ?? page.id) })?.name
    }
    var canEditActiveLayer: Bool {
        guard let page else { return false }
        return page.layers == nil || PageLayers.editable(activeLayerID ?? page.id, page: page)
    }
    @ObservationIgnored private let pageWriter: @MainActor (PageSnapshot, Data, Bool) async throws -> PageSnapshot

    init(workspace: DocumentWorkspace, pageWriter: (@MainActor (PageSnapshot, Data, Bool) async throws -> PageSnapshot)? = nil) {
        self.workspace = workspace
        self.pageWriter = pageWriter ?? { page, data, recovered in
            try await workspace.save(page, drawing: data, recoveredFromPrevious: recovered)
        }
        pageNavigation = UserDefaults.standard.string(forKey: "editor.navigation.\(workspace.documentID)")
            .flatMap(PageNavigationMode.init(rawValue:)) ?? .single
    }

    func open() async {
        guard pages.isEmpty, page == nil else { return }
        guard EditorLeases.shared.acquire(document: workspace.documentID, owner: leaseOwner, editor: self) else {
            error = "Questo quaderno è già aperto in un’altra finestra. Chiudilo lì prima di modificarlo qui."
            status = "Aperto in un’altra finestra"; return
        }
        hasLease = true
        let started = ProcessInfo.processInfo.systemUptime
        var stage = started
        openingTimings = [:]
        do {
            let catalog = try await workspace.catalog()
            openingTimings["Catalogo"] = (ProcessInfo.processInfo.systemUptime - stage) * 1000
            stage = ProcessInfo.processInfo.systemUptime
            sections = catalog.sections ?? []
            workspaces = catalog.editorWorkspaces ?? .starter(
                scratchErase: UserDefaults.standard.object(forKey: "editor.scratchErase") as? Bool ?? true,
                pullNext: UserDefaults.standard.object(forKey: "editor.pullNextPage") as? Bool ?? true)
            restoreToolPalette()
            pages = try await workspace.pages()
            if pages.isEmpty { pages = [try await workspace.addDefaultPage()] }
            let savedID = UserDefaults.standard.string(forKey: "editor.page.\(workspace.documentID)").flatMap(UUID.init(uuidString:))
            // Metadata was already read above. Do not scan the whole document
            // again to choose a page or when installing its drawing.
            let lastEdited = pages.filter { $0.lastEditedAt != nil }.max { ($0.lastEditedAt ?? 0) < ($1.lastEditedAt ?? 0) }
            openingTimings["Metadati pagine"] = (ProcessInfo.processInfo.systemUptime - stage) * 1000
            stage = ProcessInfo.processInfo.systemUptime
            if let first = lastEdited ?? pages.first(where: { $0.id == savedID }) ?? pages.first { try await load(first) }
            openingTimings["Pagina e inchiostro"] = (ProcessInfo.processInfo.systemUptime - stage) * 1000
            openingTimings["Foglio pronto"] = (ProcessInfo.processInfo.systemUptime - started) * 1000
            let recorder = AudioController(workspace: workspace)
            stage = ProcessInfo.processInfo.systemUptime
            await recorder.load(catalog: catalog)
            guard hasLease, !Task.isCancelled else { await recorder.close(); return }
            audio = recorder
            openingTimings["Recupero audio"] = (ProcessInfo.processInfo.systemUptime - stage) * 1000
            scheduleMaintenance()
        } catch { self.error = error.localizedDescription; status = "Apertura non riuscita" }
    }

    func configureTool() {
        if markerRecovery != nil, !wordHighlightEnabled { markerRecovery = nil }
        if studyReview && tool != .audioLink { studyReview = false }
        if tool != .text { endTextEdit() }
        if tool != .objects { selectionIncludesInk = false; selectedStrokeIndices = nil }
        PaperInk.configure(canvas)
        switch tool {
        case .pen: canvas.tool = PKInkingTool(writingOptions.pen.native, color: PaperInk.color(ink), width: thickness)
        case .marker: canvas.tool = PKInkingTool(.marker, color: PaperInk.color(ink), width: markerWidth)
        case .eraser: canvas.tool = PKEraserTool(writingOptions.eraser == .partial ? .bitmap : .vector, width: writingOptions.eraserWidth)
        case .lasso: canvas.tool = PKLassoTool()
        case .objects, .audioLink, .text, .shape, .lens: break
        }
        canvas.drawingGestureRecognizer.isEnabled = tool != .objects && tool != .audioLink && tool != .text && tool != .shape
        if tool == .lens { canvas.drawingGestureRecognizer.isEnabled = false }
        if laserActive { canvas.drawingGestureRecognizer.isEnabled = false }
        if tool == .eraser { canvas.drawingGestureRecognizer.isEnabled = false }
        if selectionPageDragMode { canvas.drawingGestureRecognizer.isEnabled = false }
        canvas.isRulerActive = false
        if (rulerActive || protractorDrawing) && (tool == .pen || tool == .marker) { canvas.drawingGestureRecognizer.isEnabled = false }
        if markerCustomInput { canvas.drawingGestureRecognizer.isEnabled = false }
        canvas.drawingPolicy = fingerDrawing ? .anyInput : .pencilOnly
        PaperInk.configureNavigation(canvas, fingerDrawing: fingerDrawing)
        if tool == .shape { canvas.panGestureRecognizer.minimumNumberOfTouches = 2 }
        if tool == .marker { prepareMarkerWords() }
        if zoomWritingOpen {
            canvas.drawingGestureRecognizer.isEnabled = false
            canvas.panGestureRecognizer.isEnabled = false; canvas.pinchGestureRecognizer?.isEnabled = false
        }
        if !canEditActiveLayer || inkReplayActive || handwriting != nil { canvas.drawingGestureRecognizer.isEnabled = false }
        if studyReview { canvas.drawingGestureRecognizer.isEnabled = false }
        zoomWritingController?.configureTool()
        refreshDrawingGuides()
    }

    func drawingChanged(preservingRecognizedWords: Bool = false, penStart: Int? = nil, markupOnly: Bool = false) {
        guard !loading else { return }
        guard !movingObjects else { return }
        if markerRecovery != nil { markerRecovery = nil }
        if !markupOnly { inkDisplayGeneration = UUID() }
        zoomWritingController?.mainDrawingChanged()
        if !markupOnly {
            (canvas.superview as? CanvasHost)?.updateNativeInkVisibility()
            if let host = canvas.superview as? CanvasHost {
                host.markerReadability.update(host, penStart: penStart)
            }
        }
        if tool == .eraser && drawingShape { return }
        if let page {
            let markerGesture = !applyingHistory && ((tool == .marker && (usingInkTool || finishingInkGesture)) ||
                (tool == .eraser && writingOptions.effectiveEraserTarget == .marker && (usingInkTool || drawingShape)))
            let preserve = preservingRecognizedWords || markerGesture
            PageWordIndex.shared.invalidate(page, preservingRecognizedWords: preserve)
        }
        if !markupOnly, tool == .marker, !hasActiveStroke { configureTool() }
        if editBeforeGesture != nil && !usingInkTool && !finishingInkGesture { scheduleInkCommit() }
        dirty = true; status = "Modifiche da salvare"
        debounce?.cancel()
        debounce = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            guard let self else { return }
            // Give a moving vertical viewport a short idle window. Explicit
            // saves and page handoffs still drain dirty ink immediately.
            for _ in 0..<8 where self.pageNavigation == .vertical && (self.canvas.isDragging || self.canvas.isDecelerating) {
                do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
            }
            _ = await self.flush()
        }
    }

    func close() async -> Bool {
        markerRecovery = nil
        cancelHandwriting()
        closeZoomWriting()
        guard !hasActiveStroke else { return false }
        cancelMaintenance()
        guard await flush() else { return false }
        guard !hasActiveStroke else { return false }
        cancelMaintenance()
        await audio?.close()
        lastHistoryCost = nil
        EditorLeases.shared.release(document: workspace.documentID, owner: leaseOwner); hasLease = false
        return true
    }

    private func signatures() -> [String] {
        EditorInkSignatures.make(canvas.drawing)
    }

    /// Word and rectangle highlights edit page objects. Keep the existing
    /// PencilKit tiles and the empty-page cover in place for their entire gesture.
    func beginMarkupGesture() {
        prepareStroke()
        drawingShape = true
    }

    private func prepareStroke() {
        if markerRecovery != nil { markerRecovery = nil }
        cancelMaintenance()
        searchFocus = nil
        recognitionNoticeTask?.cancel(); recognitionNotice = nil
        finishInkGesture()
        rememberPalette()
    }

    func strokeBegan() {
        guard hasLease, !loading, !navigating, canEditActiveLayer else { return }
        prepareStroke()
        usingInkTool = true
        // PencilKit publishes the finished PKStroke later. Uncover its live ink now.
        (canvas.superview as? CanvasHost)?.updateNativeInkVisibility()
        (canvas.superview as? CanvasHost)?.layeredScene.pauseDetailForInk()
        editBeforeGesture = captureEdit(ink: true)
        inkGestureBaseline = canvas.drawing; inkGestureGeneration = UUID()
        strokeTime = audio?.recordingAnchor
        signaturesBeforeStroke = strokeTime != nil && page?.layers == nil ? Set(signatures()) : []
    }

    func strokeEnded() {
        usingInkTool = false
        scheduleInkCommit()
    }

    private func scheduleInkCommit() {
        gestureCommitTask?.cancel()
        gestureCommitTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            self?.finishInkGesture()
        }
    }

    /// didEndUsingTool can precede the final drawing notification. An undo
    /// command must settle that stroke before choosing its history entry.
    func settleInkBeforeHistory() async -> Bool {
        for _ in 0..<20 {
            finishInkGesture()
            guard editBeforeGesture != nil else { return true }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }
        }
        finishInkGesture()
        // Never undo the preceding action when PencilKit has not delivered the
        // current stroke yet. Keep it pending rather than reviving late ink.
        return editBeforeGesture == nil && !Task.isCancelled
    }

    /// PencilKit can deliver the final drawing after didEndUsingTool.
    /// Retain the before-state until there is an actual committed change.
    func finishInkGesture() {
        guard !usingInkTool, !finishingInkGesture, let before = editBeforeGesture else { return }
        // The native snapshot is immutable throughout this synchronous commit.
        // Reuse it for history unless shape recognition or erasure replaces ink.
        let delivered = canvas.drawing.dataRepresentation()
        guard before.drawing != delivered else { return }
        gestureCommitTask?.cancel(); gestureCommitTask = nil
        finishingInkGesture = true; defer { finishingInkGesture = false }
        if let (session, time) = strokeTime, var page {
            if page.layers != nil {
                let owner = drawingLayerID ?? page.id
                let current = signatures(), old = EditorInkSignatures.make(inkGestureBaseline ?? PKDrawing())
                let previousCounts = old.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
                let keys = LayerStrokeTimeline.keys(signatures: current, pageID: page.id, layerID: owner)
                for key in keys where (key.occurrence ?? 0) >= previousCounts[key.signature, default: 0] {
                    guard !page.anchors.contains(where: { ($0.layerID ?? page.id) == owner && $0.signature == key.signature && $0.strokeOccurrence == key.occurrence }) else { continue }
                    var anchor = StrokeAnchor(signature: key.signature, audioSessionID: session, seconds: time)
                    anchor.layerID = owner == page.id ? nil : owner; anchor.strokeOccurrence = key.occurrence
                    page.anchors.append(anchor)
                }
            } else {
                let existing = Set(page.anchors.map(\.signature))
                for signature in signatures() {
                    if !existing.contains(signature), !signaturesBeforeStroke.contains(signature) {
                        page.anchors.append(StrokeAnchor(signature: signature, audioSessionID: session, seconds: time))
                    }
                }
            }
            self.page = page
        }
        let raw = page.map { EditorContentState(page: $0, drawing: delivered, layerID: activeLayerID) }
        let automatic = pendingAutomaticRecognition
        let recognizedTitle = pendingHeldShape?.kind.title
        let shaped = applyHeldShapeIfNeeded()
        let scratched = shaped || rulerActive || protractorDrawing ? false : eraseScratchIfNeeded()
        drawingAssistant?.finishPreview()
        strokeTime = nil
        let penStart = tool == .pen && !shaped && !scratched ? inkGestureBaseline?.strokes.count : nil
        editBeforeGesture = nil
        inkGestureBaseline = nil
        if shaped, let raw, before != raw {
            let metadata = historyMetadataBytes(before.page)
            history.record(.content(before, raw), label: "Inchiostro", cost: (before.drawing?.count ?? 0) + (raw.drawing?.count ?? 0) + metadata * 2)
            recordEdit(raw, label: "Forma precisa")
        } else {
            recordEdit(before, label: scratched ? "Scarabocchio: cancella" : "Inchiostro",
                       committedInk: shaped || scratched ? nil : delivered)
        }
        if automatic, shaped, let recognizedTitle { showRecognitionNotice(recognizedTitle) }
        drawingChanged(penStart: penStart)
        if tool == .eraser && writingOptions.returnToPen { chooseTool(.pen) }
        if tool == .marker { configureTool() }
    }

    @discardableResult
    func flush() async -> Bool {
        cancelMaintenance()
        var wrotePage = false
        // Ink is committed before optional toolbar settings. A damaged catalog
        // must never stop an otherwise valid page from reaching disk.
        while true {
            finishInkGesture()
            commitTextEdit()
            debounce?.cancel(); debounce = nil
            while saving, let task = savingTask {
                if !(await task.value) { return false }
                await Task.yield()
            }
            guard dirty, var snapshot = page else {
                guard await saveWorkspaceSettings() else { return false }
                if dirty { continue }
                if wrotePage { scheduleMaintenance() }
                return true
            }
            guard hasLease else { return false }
            snapshot.revision += 1
            let data = canvas.drawing.dataRepresentation()
            let recovering = recoveredFromPrevious
            let owner = snapshot.layers == nil ? nil : (activeLayerID ?? snapshot.id)
            dirty = false; saving = true; status = "Salvataggio…"
            let task = Task { [weak self, pageWriter, workspace] () -> Bool in
                do {
                    let saved: PageSnapshot
                    if let owner {
                        saved = try await workspace.save(snapshot, drawing: data, recoveredFromPrevious: recovering, layerID: owner)
                    } else { saved = try await pageWriter(snapshot, data, recovering) }
                    guard let self else { return true }
                    if self.page?.id == saved.id {
                        self.recoveredFromPrevious = false
                        if let previous = self.page {
                            var advanced = previous; advanced.revision = saved.revision
                            PageWordIndex.shared.didSave(previous, as: advanced)
                        }
                        if let live = self.page { self.page = PageLayers.rebasingDrawingReferences(live, from: saved) }
                        if let current = self.page { self.updateStoredPages([current]) }
                    }
                    self.status = self.dirty ? "Modifiche da salvare" : "Salvato sul dispositivo"
                    return true
                } catch {
                    self?.dirty = true; self?.error = error.localizedDescription
                    self?.status = "Salvataggio non riuscito — riprova"
                    return false
                }
            }
            savingTask = task
            let result = await task.value
            savingTask = nil; saving = false
            guard result else { return false }
            wrotePage = true
            // An edit can arrive while the actor writes this snapshot. Drain those
            // changes before a caller is allowed to navigate or close the editor.
        }
    }

    func select(_ target: PageSnapshot) async {
        cancelHandwriting()
        guard hasLease, !loading, !navigating, !hasActiveStroke else { return }
        navigating = true; defer { navigating = false }
        guard await flush() else { return }
        guard !hasActiveStroke else { return }
        guard target.id != page?.id else { return }
        do {
            if pageNavigation == .horizontal, let pagePresenter {
                try await pagePresenter.presentPage(target) { try await self.load(target) }
            } else { try await load(target) }
        } catch { self.error = error.localizedDescription }
    }

    func load(_ target: PageSnapshot) async throws {
        cancelHandwriting()
        loading = true
        defer { loading = false }
        // Only the destination needs a fresh header. The workspace verifies
        // manifest membership; unrelated pages/media are not part of this read.
        let current = try await workspace.pageSnapshot(target.id)
        if pageOrder[target.id] != nil { updateStoredPages([current]) }
        else {
            // Add/duplicate/mind-map can publish a new page before the model's
            // list is updated. Trust verified manifest membership, not the old UI.
            let order = try await workspace.manifest().pageIDs
            var known = Dictionary(uniqueKeysWithValues: pages.map { ($0.id, $0) })
            known[current.id] = current
            if order.allSatisfy({ known[$0] != nil }) { pages = order.compactMap { known[$0] } }
            else { pages = try await workspace.pages() }
        }
        let value = try await LayerDrawingReader.read(page: current, layerID: current.id, workspace: workspace)
        if value.recoveredFromPrevious { self.error = "Recuperata la revisione precedente. Salva per conservarla." }
        await PDFRasterCache.shared.preparePreview(page: current, package: workspace.package)
        try Task.checkCancellation()
        installPage(current, drawing: value.drawing, recovered: value.recoveredFromPrevious)
    }

    /// Transactional owner hand-off: never feed a different owner's ink into
    /// the live canvas before the previous owner has reached disk. A failed
    /// read/save leaves the current native timeline and owner unchanged.
    func selectLayer(_ id: UUID) async {
        cancelHandwriting()
        guard hasLease, !loading, !navigating, !hasActiveStroke,
              let original = page, id != drawingLayerID,
              PageLayers.editable(id, page: original) else { return }
        navigating = true; defer { navigating = false }
        closeZoomWriting()
        (pagePresenter as? CanvasHost)?.textInput?.view.resignFirstResponder()
        endTextEdit()
        (pagePresenter as? CanvasHost)?.textInput?.refresh()
        guard await flush(), let current = page, current.id == original.id,
              PageLayers.editable(id, page: current) else { return }
        do {
            let value = try await LayerDrawingReader.read(page: current, layerID: id, workspace: workspace)
            try Task.checkCancellation()
            installLayerInk(value.drawing, owner: id, recovered: value.recoveredFromPrevious)
            dirty = value.recoveredFromPrevious
            selectedObjectID = nil; diagramLabelEditor = nil
            lensArea = nil; lensTextSelection = nil; lensPick = nil; lensHighlight = nil
            status = value.recoveredFromPrevious ? "Revisione precedente recuperata — salva" : "Salvato sul dispositivo"
            configureTool()
            await prepareLayerPresentation()
        } catch { self.error = error.localizedDescription }
    }

    func installLayerInk(_ drawing: PKDrawing, owner: UUID, recovered: Bool = false) {
        replaceInkSession(with: drawing)
        activeLayerID = owner == page?.id ? nil : owner
        recoveredFromPrevious = recovered
    }

    /// Only a clean editor may switch synchronously at Pencil touch-down.
    /// Cached headers must still match the current document snapshot exactly.
    func activatePreparedPage(_ target: PageSnapshot, drawing: PKDrawing) -> Bool {
        guard hasLease, !loading, !navigating, !interactionBusy, !dirty, !saving,
              storedPage(target.id) == target else { return false }
        loading = true; defer { loading = false }
        installPage(target, drawing: drawing, recovered: false)
        return true
    }

    /// Drop pending editor work and install a fresh drawing container. The caller
    /// has already finished the native stroke and locked input for history/load.
    func replaceInkSession(with drawing: PKDrawing) {
        markerRecovery = nil
        let delegate = canvas.delegate
        canvas.delegate = nil
        drawingAssistant?.cancel()
        pendingHeldShape = nil
        pendingShapeRecognition = nil; pendingAutomaticRecognition = false
        recognitionNoticeTask?.cancel(); recognitionNotice = nil
        gestureCommitTask?.cancel(); gestureCommitTask = nil
        editBeforeGesture = nil; usingInkTool = false; strokeTime = nil
        inkGestureBaseline = nil
        signaturesBeforeStroke = []
        // Keep the original stroke objects (ink, masks and transforms), but use
        // a fresh drawing container rather than the old native editing timeline.
        installNativeInk(drawing, clearingPresentation: true)
        canvas.delegate = delegate
    }

    /// End the native editing timeline as well as replacing its value. Otherwise
    /// PencilKit may append its previous raw stroke on the next tool gesture.
    func installNativeInk(_ drawing: PKDrawing, clearingPresentation: Bool = false) {
        let delegate = canvas.delegate, enabled = canvas.drawingGestureRecognizer.isEnabled
        canvas.delegate = nil
        canvas.drawingGestureRecognizer.isEnabled = false
        UIView.performWithoutAnimation {
            // Reset the current native editing transaction when replacing ink.
            if clearingPresentation { canvas.drawing = PKDrawing() }
            canvas.drawing = PKDrawing(strokes: drawing.strokes)
            if clearingPresentation { canvas.setNeedsLayout(); canvas.layoutIfNeeded() }
            canvas.setNeedsDisplay()
        }
        canvas.undoManager?.removeAllActions()
        canvas.drawingGestureRecognizer.isEnabled = enabled
        canvas.delegate = delegate; inkDisplayGeneration = UUID()
        zoomWritingController?.mainDrawingChanged()
    }

    private func installPage(_ current: PageSnapshot, drawing: PKDrawing, recovered: Bool) {
        closeZoomWriting()
        activeLayerID = nil
        lensArea = nil; lensTextSelection = nil; lensPick = nil; lensHighlight = nil
        endTextEdit()
        if page?.id != current.id, let host = pagePresenter as? CanvasHost, host.canvas === canvas {
            drawingAssistant?.cancel()
            canvas = host.replacePageCanvas()
        }
        replaceInkSession(with: drawing)
        lastHistoryCost = nil
        page = current; selectedObjectID = nil; diagramLabelEditor = nil; dirty = recovered; recoveredFromPrevious = recovered
        status = recovered ? "Revisione precedente recuperata — salva" : "Salvato sul dispositivo"
        configureTool()
        (pagePresenter as? CanvasHost)?.synchronizePage()
        UserDefaults.standard.set(current.id.uuidString, forKey: "editor.page.\(workspace.documentID)")
        if tool == .lens { prepareLensWords() }
        if current.pdfFile != nil {
            // Let rapid navigation settle. Extract only this page's immutable
            // text layer off the UI thread, never speculative scan OCR.
            Task(priority: .utility) { [weak self, id = current.id] in
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                guard let self, self.hasLease, let page = self.page, page.id == id else { return }
                PageWordIndex.shared.preparePDFMarker(page, model: self)
            }
        }
    }

    func addPage() async {
        guard hasLease, !navigating, !hasActiveStroke else { return }
        navigating = true; defer { navigating = false }
        guard await flush(), !hasActiveStroke else { return }
        let before = pages.map(\.id), selected = page?.id
        do {
            let catalog = try await workspace.catalog()
            var next = catalog.defaultPageTemplate?.makePage() ?? PageSnapshot()
            if catalog.defaultPageTemplate == nil, let page {
                next.width = page.width; next.height = page.height; next.paper = page.paper; next.appearance = page.appearance
            }
            let new = try await workspace.addPage(next); try await load(new)
            recordOrder(before, selectedBefore: selected, label: "Aggiungi pagina")
        }
        catch { self.error = error.localizedDescription }
    }

    func duplicatePage() async {
        guard hasLease, !navigating, !hasActiveStroke else { return }
        navigating = true; defer { navigating = false }
        guard let page, await flush(), !hasActiveStroke else { return }
        let before = pages.map(\.id)
        do { let new = try await workspace.duplicatePage(page.id); try await load(new); recordOrder(before, selectedBefore: page.id, label: "Duplica pagina") }
        catch { self.error = error.localizedDescription }
    }
    func insertBlankPageAfterCurrent() async {
        guard hasLease, !navigating, !hasActiveStroke, let current = page, await flush() else { return }
        navigating = true; defer { navigating = false }
        do {
            let before = try await workspace.pages().map(\.id)
            var blank = PageSnapshot(); blank.width = current.width; blank.height = current.height; blank.paper = current.paper; blank.appearance = current.appearance
            let created = try await workspace.addPage(blank)
            var order = before; order.insert(created.id, at: min(order.count, (order.firstIndex(of: current.id) ?? order.count - 1) + 1))
            try await workspace.reorderPages(order); try await load(created)
            recordOrder(before, selectedBefore: current.id, label: "Inserisci pagina bianca")
        } catch { self.error = error.localizedDescription }
    }

    func deletePage(_ pageID: UUID? = nil) async {
        guard let target = pageID ?? page?.id else { return }
        await deletePages([target])
    }

    /// Call after flushing and refreshing the manifest. Reinstalling an unchanged
    /// page would reset the live layer to Base and discard the user's selection.
    func selectAfterOrderChange(_ id: UUID?) async throws {
        guard let target = id.flatMap({ storedPage($0) }) ?? pages.first else { return }
        // A late text or ink callback may have made this session newer than disk.
        if target.id == page?.id, dirty || saving || target == page { return }
        try await load(target)
    }

    func deletePages(_ ids: Set<UUID>) async {
        guard hasLease, !loading, !navigating, !hasActiveStroke else { return }
        navigating = true; defer { navigating = false }
        guard await flush(), !hasActiveStroke, let currentID = page?.id else { return }
        let before = pages.map(\.id)
        guard !ids.isEmpty, ids.isSubset(of: Set(before)) else { return }
        // Prefer the current page, then its next surviving neighbour, then the
        // previous one. Earlier disjoint deletions must not move this cursor.
        let selected = before.drop(while: { $0 != currentID }).first(where: { !ids.contains($0) })
            ?? before.last(where: { !ids.contains($0) })
        do {
            try await workspace.deletePages(ids)
            pages = try await workspace.pages()
            if pages.isEmpty { pages = [try await workspace.addDefaultPage()] }
            try await selectAfterOrderChange(selected)
            recordOrder(before, selectedBefore: currentID, label: ids.count == 1 ? "Elimina pagina" : "Elimina pagine")
            error = nil
        } catch { self.error = error.localizedDescription }
    }
    func restorePages(_ ids: [UUID]) async {
        guard hasLease, !loading, !navigating, !interactionBusy else { return }
        navigating = true; defer { navigating = false }
        guard await flush(), !interactionBusy else { return }
        let before = pages.map(\.id), selected = page?.id
        do {
            try await workspace.restoreRemovedPages(ids)
            pages = try await workspace.pages()
            try await selectAfterOrderChange(selected)
            recordOrder(before, selectedBefore: selected, label: "Ripristina pagine")
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func setPaper(_ paper: PaperStyle) { mutatePage("Sfondo") { $0.paper = paper } }
    func setPageDetails(_ target: PageSnapshot, title: String?, bookmarked: Bool) async {
        guard hasLease, !navigating, !loading, !hasActiveStroke else { return }
        navigating = true; defer { navigating = false }
        guard await flush(), !hasActiveStroke else { return }
        let before = target.id == page?.id ? captureEdit() : EditorContentState(page: target, drawing: nil)
        do {
            let saved = try await workspace.setPageDetails(target.id, title: title, bookmarked: bookmarked)
            if page?.id == saved.id { page = saved }
            pages = try await workspace.pages()
            let after = EditorContentState(page: saved, drawing: nil, layerID: before?.layerID)
            if let before, before != after { history.record(.content(before, after), label: "Titolo e segnalibro") }
        } catch { self.error = error.localizedDescription }
    }
    func editText(_ texts: [TextElement]) { mutatePage("Modifica testo") { $0.texts = texts } }
    func editImages(_ images: [ImageElement]) { mutatePage("Modifica immagini") { $0.images = images } }
    func editElements(texts: [TextElement], images: [ImageElement], shapes: [ShapeElement]) {
        mutatePage("Modifica oggetti") { $0.texts = texts; $0.images = images; $0.shapes = shapes }
    }

    func deleteSelectedObject() {
        guard canEditActiveLayer, hasLease, !loading, !navigating, !hasActiveStroke else { return }
        finishInkGesture(); endTextEdit()
        let before = captureEdit(ink: selectionIncludesInk)
        let ids = selectedIDs
        page?.texts.removeAll { ids.contains($0.id) }; page?.images.removeAll { ids.contains($0.id) }
        page?.shapes?.removeAll { ids.contains($0.id) }
        page?.connectors?.removeAll { ids.contains($0.id) }
        page?.tapes?.removeAll { ids.contains($0.id) }; page?.pruneObjectReferences()
        if selectionIncludesInk {
            let original = canvas.drawing
            let retained = original.strokes.indices.filter { selectedStrokeIndices?.contains($0) == false }
            canvas.drawing = PKDrawing(strokes: retained.map { original.strokes[$0] })
            if let source = before?.page { rebaseLayerInkMembership(from: source, old: original, new: canvas.drawing, retainedIndices: retained) }
        }
        recordEdit(before, label: "Elimina selezione")
        selectedObjectID = nil; drawingChanged()
    }

    func cancelGuidedInk(_ drawing: PKDrawing) {
        usingInkTool = false; editBeforeGesture = nil; strokeTime = nil; drawingShape = false
        inkGestureBaseline = nil
        gestureCommitTask?.cancel(); gestureCommitTask = nil
        installNativeInk(drawing)
    }

    func playAudio(at point: CGPoint, tolerance: CGFloat) async {
        guard let page, let audio else { return }
        if page.layers != nil {
            do {
                guard let anchor = try await LayerAudioHit.anchor(at: point, tolerance: tolerance, page: page,
                    live: canvas.drawing, owner: drawingLayerID ?? page.id, workspace: workspace, zoom: canvas.zoomScale) else {
                    error = "Questo tratto non ha un collegamento audio."; return
                }
                guard self.page?.id == page.id,
                      let session = audio.sessions.first(where: { $0.id == anchor.audioSessionID })
                        ?? (audio.active?.id == anchor.audioSessionID ? audio.active : nil) else { return }
                if audio.recording { await audio.pause(reason: "Ascolto di un tratto") }
                await audio.play(session, from: .reference(anchor.seconds))
            } catch { self.error = error.localizedDescription }
            return
        }
        let keys = signatures()
        // Use the interpolated curve, rather than the whole bounding
        // rectangle of a long stroke, to avoid jumping to unrelated handwriting.
        var nearest: (StrokeAnchor, CGFloat)?
        for shape in page.shapes ?? [] {
            if let anchor = shape.audioAnchor,
               ShapeGeometry.hit(.init(x: point.x, y: point.y), shape: shape, zoom: canvas.zoomScale) {
                nearest = (anchor, 0); break
            }
        }
        if nearest == nil, page.connectors?.isEmpty == false {
            let objects = DiagramObjects.make(page)
            for edge in page.connectors ?? [] {
                if let anchor = edge.audioAnchor, ConnectorGeometry.hit(.init(x: point.x, y: point.y), connector: edge, objects: objects, zoom: canvas.zoomScale) {
                    nearest = (anchor, 0); break
                }
            }
        }
        for (index, stroke) in canvas.drawing.strokes.enumerated() {
            guard let anchor = page.anchors.first(where: { $0.signature == keys[index] }),
                  stroke.renderBounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { continue }
            let points = stroke.path.interpolatedPoints(by: .distance(6)).map { $0.location.applying(stroke.transform) }
            var distance = CGFloat.greatestFiniteMagnitude
            for pair in zip(points, points.dropFirst()) {
                let dx = pair.1.x - pair.0.x, dy = pair.1.y - pair.0.y
                let length = dx * dx + dy * dy
                let t = length > 0 ? max(0, min(1, ((point.x - pair.0.x) * dx + (point.y - pair.0.y) * dy) / length)) : 0
                distance = min(distance, hypot(point.x - pair.0.x - t * dx, point.y - pair.0.y - t * dy))
            }
            if let first = points.first { distance = min(distance, hypot(point.x - first.x, point.y - first.y)) }
            if distance <= tolerance, nearest == nil || distance < nearest!.1 { nearest = (anchor, distance) }
        }
        guard let anchor = nearest?.0,
              let session = audio.sessions.first(where: { $0.id == anchor.audioSessionID })
                ?? (audio.active?.id == anchor.audioSessionID ? audio.active : nil) else {
            error = "Questo tratto non ha un collegamento audio. Scrivi durante una registrazione per crearne uno."; return
        }
        if audio.recording { await audio.pause(reason: "Ascolto di un tratto") }
        await audio.play(session, from: .reference(anchor.seconds))
    }
}
