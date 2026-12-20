import SwiftUI
import UniformTypeIdentifiers
import NeuralNotesCore

private enum AudioPresentation: Identifiable {
    case read(UUID), edit(AudioSession), export(AudioExportBundle), textExport(URL)
    var id: String {
        switch self { case .read(let id): return "read-\(id)"
        case .edit(let session): return "edit-\(session.id)"
        case .export(let bundle): return bundle.directory.lastPathComponent
        case .textExport(let url): return url.lastPathComponent }
    }
}

private struct LessonSearchKey: Equatable {
    struct Version: Equatable {
        let id: UUID
        let revision: Int?
        let recordingBookmarks: [AudioBookmark]?
    }
    let text: String
    let scope: AudioLibraryScope
    let versions: [Version]
}

private struct LessonSearchResult: Sendable {
    let match: (text: String, seconds: Double)?
}

@MainActor
struct AudioPanel: View {
    @Bindable var audio: AudioController
    let model: EditorViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var presentation: AudioPresentation?
    @State private var renamingBookmark: AudioBookmark?
    @State private var bookmarkSessionID: UUID?
    @State private var bookmarkName = ""
    @State private var importingAudio = false
    @State private var scope = AudioLibraryScope.recent
    @State private var query = ""
    @State private var completedSearch: LessonSearchKey?
    @State private var results: [UUID: LessonSearchResult] = [:]
    @State private var exporting = false
    @State private var exportJob: Task<Void, Never>?
    @State private var exported: AudioExportBundle?
    @State private var exportedText: URL?
    @State private var pendingMutation: PendingAudioMutation?

    private var searchKey: LessonSearchKey? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return nil }
        // The microphone checkpoints the duration every two seconds. Only
        // changes to searchable fields should rescan a collection of lectures.
        let versions = AudioLibraryQuery.sessions(audio.sessions, scope: scope).map { session in
            let live = session.state == "recording"
            return LessonSearchKey.Version(id: session.id, revision: live ? nil : session.revision,
                                           recordingBookmarks: live ? session.bookmarks : nil)
        }
        return LessonSearchKey(text: term, scope: scope, versions: versions)
    }

    private func search(_ key: LessonSearchKey?) async {
        guard let key else { results = [:]; completedSearch = nil; return }
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        let sessions = audio.sessions
        let task = Task.detached(priority: .userInitiated) {
            var matches: [UUID: LessonSearchResult] = [:]
            for session in AudioLibraryQuery.sessions(sessions, scope: key.scope) {
                if Task.isCancelled { break }
                let match = AudioLibraryQuery.firstMatch(in: session, query: key.text)
                if match != nil || session.title.localizedStandardContains(key.text) {
                    matches[session.id] = LessonSearchResult(match: match)
                }
            }
            return matches
        }
        let hits = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled, key == searchKey else { return }
        results = hits; completedSearch = key
    }

    @ViewBuilder private var recordingSection: some View {
        Section("Registrazione") {
            Text(clock(audio.elapsed)).font(.largeTitle.monospacedDigit())
            if audio.recording {
                Button("Pausa", systemImage: "pause.circle") { Task { await audio.pause() } }
            } else {
                Button(audio.paused ? "Riprendi registrazione" : "Nuova registrazione", systemImage: "mic.circle") {
                    Task { await audio.start() }
                }
            }
            if let active = audio.active, audio.recording {
                Button("Segna questo momento", systemImage: "bookmark.badge.plus") {
                    Task { await audio.addBookmark(sessionID: active.id) }
                }.accessibilityIdentifier("markRecordingMoment")
            }
            if audio.active != nil {
                Button("Termina e salva", systemImage: "stop.circle") { Task { await audio.finish() } }
            }
            Text("Puoi chiudere questo pannello e scrivere mentre registri. I tratti nuovi vengono associati al momento dell’audio.")
                .font(.caption).foregroundStyle(.secondary)
            Text(audio.backgroundAudioConfigured ? "La registrazione può continuare anche in standby e passando a un’altra app. Pausa e Termina restano manuali." : "Questa esecuzione non espone l’audio in background: verifica il supporto del progetto o del runner Swift Playground.")
                .font(.caption).foregroundStyle(audio.backgroundAudioConfigured ? Color.secondary : Color.orange)
        }
        .disabled(audio.transitioning || audio.transcribingSessionID != nil || audio.compressionTask != nil || exporting)
        if !audio.compressionStatus.isEmpty {
            Section("Compressione audio") {
                Text(audio.compressionStatus).font(.caption)
                if audio.compressionTask != nil {
                    ProgressView()
                    Button("Metti in pausa la compressione") { audio.compressionTask?.cancel() }
                }
            }
        }
        if let error = audio.error {
            Section {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                Button("Chiudi avviso") { audio.error = nil }
            }
        }
    }

    @ViewBuilder private func lessons(_ key: LessonSearchKey?) -> some View {
        Section("Lezioni salvate") {
            Button("Importa audio da File", systemImage: "waveform.badge.plus") { importingAudio = true }
                .disabled(!audio.canTranscribe || audio.transcribingSessionID != nil || exporting)
                .accessibilityIdentifier("audioImport")
            Picker("Raccolta", selection: $scope) {
                Text("Recenti").tag(AudioLibraryScope.recent)
                Text("Archivio").tag(AudioLibraryScope.archived)
                Text("Cestino").tag(AudioLibraryScope.trash)
            }.pickerStyle(.segmented).accessibilityIdentifier("audioLibraryScope")
            if exporting { ProgressView("Preparazione dell’esportazione…"); Button("Annulla esportazione") { exportJob?.cancel() } }
            if scope == .trash { Text("Il cestino conserva audio, testo e collegamenti e occupa ancora spazio. Puoi ripristinare le lezioni.").font(.caption).foregroundStyle(.secondary) }
        }
        if let key, completedSearch?.text != key.text || completedSearch?.scope != key.scope {
            ProgressView("Ricerca nelle lezioni…")
        } else {
            let visible = AudioLibraryQuery.sessions(audio.sessions, scope: scope)
                .filter { key == nil || results[$0.id] != nil }
            if visible.isEmpty, key != nil {
                Button("Nessuna lezione trovata. Cancella ricerca") { query = "" }
            }
            ForEach(visible) { session in
                sessionSection(session, match: key == nil ? nil : results[session.id]?.match)
            }
        }
    }

    @ViewBuilder private var listenSection: some View {
        Section("Ascolto") {
            Picker("Velocità", selection: Binding(get: { audio.playbackRate }, set: { audio.setPlaybackRate($0) })) {
                ForEach([0.5, 0.75, 1, 1.25, 1.5, 1.75, 2], id: \.self) { rate in Text("\(rate, specifier: "%.2g")×").tag(rate) }
            }
            Toggle("Rivela gli appunti al momento dell’audio", isOn: $audio.replayInk)
            if audio.replayInk {
                Picker("Riproduzione dei tratti", selection: $audio.replayMode) {
                    ForEach(AudioReplayMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if audio.replayMode == .keyPoints {
                    HStack {
                        Button("Punto precedente", systemImage: "backward.end") { Task { await audio.skipToKeyPoint(-1) } }
                        Button("Punto successivo", systemImage: "forward.end") { Task { await audio.skipToKeyPoint(1) } }
                    }.buttonStyle(.borderless).disabled(audio.playingSessionID == nil)
                    Text("Le frecce raggiungono i segnalibri e le riprese dopo pause di almeno 8 secondi nella trascrizione. L’audio non viene tagliato o saltato automaticamente.").font(.caption)
                }
            }
            Text("Il disegno originale è sempre conservato. Mostra tutto lascia visibili anche gli appunti successivi ed evidenzia il tratto del momento.").font(.caption)
        }
        if let page = model.page, !page.anchors.isEmpty {
            Section("Momenti collegati a questa pagina") {
                ForEach(page.anchors) { anchor in
                    Button("Appunto a \(clock(anchor.seconds))", systemImage: "waveform") {
                        if let session = audio.sessions.first(where: { $0.id == anchor.audioSessionID }) {
                            Task { await audio.play(session, from: .reference(anchor.seconds)) }
                        }
                    }
                }
            }
        }
    }

    var body: some View {
        let key = searchKey
        NavigationStack {
            List {
                if key == nil || audio.active != nil || audio.error != nil || audio.compressingSessionID != nil {
                    recordingSection
                }
                lessons(key)
                if key == nil { listenSection }
            }
            .accessibilityIdentifier("audioLibraryList")
            .navigationTitle("Audio e trascrizioni")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Lezioni, segnalibri e trascrizioni")
            .scrollDismissesKeyboard(.immediately)
            .task(id: key) { await search(key) }
            .interactiveDismissDisabled(exporting)
            .onDisappear { exportJob?.cancel() }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Chiudi") { dismiss() } } }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let id = audio.playingSessionID, let session = audio.sessions.first(where: { $0.id == id }) {
                    AudioPlaybackPosition(audio: audio, session: session)
                        .id(id)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                        .background(.regularMaterial)
                }
            }
            .sheet(item: $presentation, onDismiss: finishPresentation) { item in
                switch item {
                case .read(let id): TranscriptReader(audio: audio, sessionID: id)
                case .edit(let session): TranscriptEditor(audio: audio, session: session)
                case .export(let bundle): AudioFileShare(files: bundle.files)
                case .textExport(let url): AudioFileShare(files: [url])
                }
            }
            .fileImporter(isPresented: $importingAudio, allowedContentTypes: [.audio]) { result in
                switch result {
                case .success(let url):
                    Task {
                        if await audio.importAudio(url) { query = ""; scope = .recent }
                    }
                case .failure(let error): audio.error = error.localizedDescription
                }
            }
            .alert("Nome del segnalibro", isPresented: Binding(get: { renamingBookmark != nil }, set: { if !$0 { renamingBookmark = nil } })) {
                TextField("Nome", text: $bookmarkName)
                Button("Salva") { if let bookmark = renamingBookmark, let id = bookmarkSessionID { let name = bookmarkName; Task { await audio.renameBookmark(bookmark.id, sessionID: id, title: name) } }; renamingBookmark = nil }
                Button("Annulla", role: .cancel) { renamingBookmark = nil }
            }
        }
    }

    @ViewBuilder
    private func sessionSection(_ session: AudioSession, match: (text: String, seconds: Double)?) -> some View {
        if session.trashedAt != nil {
            Section(session.title) {
                Text(session.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                Button("Ripristina registrazione", systemImage: "arrow.uturn.backward") { Task { await audio.organize(session.id, action: .restore) } }
                    .disabled(!canOrganize(session)).accessibilityIdentifier("audioRestore-\(session.id)")
            }
        } else {
            Section(session.title) {
                Text("\(clock(session.duration)) · \(session.state == "finished" ? "Conclusa" : "In corso / recuperata")")
                    .font(.caption).foregroundStyle(.secondary)
                Text(session.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                if let match {
                    if let start = AudioReplay.referenceStart(at: match.seconds, duration: session.duration) {
                        Button {
                            Task { await audio.play(session, from: .reference(match.seconds)) }
                        } label: {
                            Label("Ascolta da \(clock(start))", systemImage: "play.circle")
                        }
                        .disabled(audio.recording || audio.transitioning || audio.compressingSessionID != nil)
                        .accessibilityIdentifier("audioMatch-\(session.id)")
                    }
                    Text(match.text).lineLimit(3).accessibilityIdentifier("audioMatchText-\(session.id)")
                }
                transcriptControls(session)
                organizationControls(session)
                bookmarkControls(session)
                playbackControls(session)
                recognitionControls(session)
            }
        }
    }
    @ViewBuilder private func transcriptControls(_ session: AudioSession) -> some View {
        if session.hasTranscriptText {
            Button("Visualizza trascrizione", systemImage: "doc.text.magnifyingglass") {
                guard presentation == nil, !exporting else { return }; presentation = .read(session.id)
            }.buttonStyle(.borderless).accessibilityIdentifier("transcriptRead-\(session.id)")
            Text(TranscriptText.firstMinuteText(session.readableTranscript))
                .lineLimit(3).foregroundStyle(.secondary)
        } else if session.transcriptionComplete == true {
            Text("Analisi completata senza testo riconosciuto. Ascolta l’audio e premi Riprova trascrizione.")
                .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("transcriptEmpty")
        }
        Button("Rinomina / correggi", systemImage: "pencil") {
            guard presentation == nil, !exporting else { return }; presentation = .edit(session)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("transcriptEdit-\(session.id)")
        .disabled(!audio.canTranscribe || audio.transcribingSessionID != nil || session.state != "finished")
        Button("Esporta testo", systemImage: "square.and.arrow.up") { exportTranscript(session) }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("transcriptExport-\(session.id)")
            .disabled(!session.hasTranscriptText || exporting)
    }
    @ViewBuilder private func bookmarkControls(_ session: AudioSession) -> some View {
        if !audio.recording {
            let playback = audio.playingSessionID == session.id
            let name = playback ? "Segnalibro qui" : (audio.active?.id == session.id ? "Segna la pausa" : "Segna l’inizio")
            Button(name, systemImage: "bookmark.badge.plus") { Task { await audio.addBookmark(sessionID: session.id) } }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("audioBookmark-\(session.id)")
                .disabled(!audio.canEditBookmarks(session.id))
        }
        let duration = session.duration
        ForEach(session.bookmarks ?? []) { bookmark in
            let start = AudioReplay.referenceStart(at: bookmark.seconds, duration: duration)
            HStack {
                Button {
                    Task { await audio.play(session, from: .bookmark(bookmark.id)) }
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(clock(bookmark.seconds)) · \(bookmark.title)")
                            if let start, start < bookmark.seconds {
                                Text("Riascolta da \(clock(start))").font(.caption)
                            }
                        }
                    } icon: { Image(systemName: "bookmark.fill") }
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("\(clock(bookmark.seconds)) · \(bookmark.title)")
                .accessibilityHint(start.map { "Ascolta da \(clock($0))" } ?? "Audio non disponibile")
                .accessibilityIdentifier("audioPlayBookmark-\(bookmark.id)")
                .disabled(start == nil || audio.recording || audio.transitioning || audio.compressionTask != nil || audio.compressingSessionID != nil)
                Spacer()
                Button("Elimina segnalibro", systemImage: "xmark", role: .destructive) { Task { await audio.removeBookmark(bookmark, sessionID: session.id) } }.labelStyle(.iconOnly).buttonStyle(.borderless).disabled(!audio.canEditBookmarks(session.id))
            }
            .contextMenu {
                Button("Rinomina segnalibro", systemImage: "pencil") { bookmarkName = bookmark.title; bookmarkSessionID = session.id; renamingBookmark = bookmark }
                    .disabled(!audio.canEditBookmarks(session.id))
            }
        }
    }
    @ViewBuilder private func playbackControls(_ session: AudioSession) -> some View {
        Button("Riproduci", systemImage: "play.circle") { Task { await audio.play(session) } }
            .disabled(audio.recording || audio.compressionTask != nil)
    }
    @ViewBuilder private func recognitionControls(_ session: AudioSession) -> some View {
        Button(transcriptionLabel(session), systemImage: "text.bubble") { audio.startTranscription(session) }
            .disabled(!audio.canTranscribe || audio.transcribingSessionID != nil || session.state != "finished" || isComplete(session))
        if audio.transcribingSessionID == session.id {
            ProgressView(value: audio.transcriptionProgress)
            Text(audio.transcriptionStatus).font(.caption)
            if audio.transcriptionTask != nil {
                Button("Pausa trascrizione", systemImage: "pause.circle") { audio.transcriptionTask?.cancel() }
            }
        } else if audio.transcriptionStatusSessionID == session.id, !audio.transcriptionStatus.isEmpty {
            Text(audio.transcriptionStatus).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("transcriptionStatus")
        }
        LectureNotesSection(audio: audio, model: model, session: session)
        DisclosureGroup("Diagnosi trascrizione") {
            Button("Prova il primo blocco", systemImage: "stethoscope") { Task { await audio.probeFirstWindow(session) } }
                .buttonStyle(.borderless)
                .disabled(!audio.canTranscribe || audio.transcribingSessionID != nil || session.state != "finished" || session.segments.isEmpty)
                .accessibilityIdentifier("transcriptProbe-\(session.id)")
            Text("Riconosce solo i primi secondi e mostra metodo, tempo e testo. Utile se la trascrizione si ferma.")
                .font(.caption).foregroundStyle(.secondary)
            TranscriptionLogView()
        }
    }
    private func canOrganize(_ session: AudioSession) -> Bool {
        audio.canTranscribe && !exporting && audio.transcribingSessionID == nil && audio.active?.id != session.id && session.state == "finished"
    }
    private func organizationControls(_ session: AudioSession) -> some View {
        HStack {
            Button("Esporta audio e trascrizione", systemImage: "square.and.arrow.up") { prepareExport(session) }
                .disabled(!canOrganize(session)).accessibilityIdentifier("audioFilesExport-\(session.id)")
            Spacer()
            Menu {
                Button(session.isArchived == true ? "Sposta nei recenti" : "Archivia", systemImage: "archivebox") {
                    Task { await audio.organize(session.id, action: .archive(session.isArchived != true)) }
                }
                Button("Cancella solo la trascrizione", systemImage: "text.badge.minus", role: .destructive) {
                    pendingMutation = PendingAudioMutation(sessionID: session.id, action: .clearTranscript, title: "Cancella trascrizione", detail: "Il testo e le correzioni saranno rimossi. L’audio originale resta salvato e potrà essere trascritto di nuovo.")
                }.disabled(!session.hasTranscriptText)
                Button("Sposta nel cestino", systemImage: "trash", role: .destructive) {
                    pendingMutation = PendingAudioMutation(sessionID: session.id, action: .trash, title: "Sposta nel cestino", detail: "La lezione verrà nascosta dai recenti e dalla ricerca. I file e i collegamenti restano conservati e ripristinabili.")
                }
            } label: { Label("Organizza registrazione", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
            .disabled(!canOrganize(session)).accessibilityIdentifier("audioOrganize-\(session.id)")
        }.buttonStyle(.borderless)
        .confirmationDialog(pendingMutation?.title ?? "Organizza registrazione", isPresented: Binding(get: { pendingMutation?.sessionID == session.id }, set: { if !$0 { pendingMutation = nil } }), titleVisibility: .visible) {
            if let pendingMutation {
                Button(pendingMutation.title, role: .destructive) { let action = pendingMutation; self.pendingMutation = nil; Task { await audio.organize(action.sessionID, action: action.action) } }
            }
            Button("Annulla", role: .cancel) { pendingMutation = nil }
        } message: { Text(pendingMutation?.detail ?? "") }
    }
    private func prepareExport(_ session: AudioSession) {
        guard canOrganize(session), presentation == nil else { return }; exporting = true
        exportJob = Task {
            defer { exporting = false }
            do {
                let bundle = try await audio.workspace.exportAudioSession(session.id)
                if Task.isCancelled { try? bundle.removeTemporaryFiles(); return }
                exported = bundle; presentation = .export(bundle)
            } catch is CancellationError { }
            catch { audio.error = "Esportazione interrotta: \(error.localizedDescription). Gli originali sono conservati." }
        }
    }
    private func exportTranscript(_ session: AudioSession) {
        guard session.hasTranscriptText, presentation == nil, !exporting else { return }; exporting = true
        exportJob = Task {
            defer { exporting = false }
            do {
                let file = try await Task.detached(priority: .userInitiated) {
                    let text = TranscriptText.export(title: session.title, segments: session.readableTranscript,
                        complete: session.hasCompletedTranscript)
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent("Trascrizione-\(UUID()).txt")
                    try text.write(to: file, atomically: true, encoding: .utf8); return file
                }.value
                guard !Task.isCancelled, presentation == nil else { try? FileManager.default.removeItem(at: file); return }
                exportedText = file; presentation = .textExport(file)
            } catch is CancellationError { }
            catch { audio.error = "Esportazione interrotta: \(error.localizedDescription). Il testo originale è conservato." }
        }
    }
    private func finishPresentation() {
        if let exported { try? exported.removeTemporaryFiles() }; exported = nil
        if let exportedText { try? FileManager.default.removeItem(at: exportedText) }; exportedText = nil
    }

    private func isComplete(_ session: AudioSession) -> Bool {
        session.hasCompletedTranscript
    }
    private func transcriptionLabel(_ session: AudioSession) -> String {
        if audio.transcribingSessionID == session.id { return "Trascrizione in corso…" }
        if isComplete(session) { return "Trascrizione salvata" }
        if session.transcriptionComplete == true && !session.hasTranscriptText { return "Riprova trascrizione" }
        return session.transcriptionChunks?.isEmpty == false ? "Riprendi trascrizione" : "Trascrivi in italiano sul dispositivo"
    }
    private func clock(_ seconds: Double) -> String {
        TranscriptText.clock(seconds)
    }
}

/// Only the time display and slider depend on each playback tick.
@MainActor
private struct AudioPlaybackPosition: View {
    let audio: AudioController
    let session: AudioSession
    @State private var dragging: Double?

    var body: some View {
        let seconds = dragging ?? audio.playback
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text(session.title).font(.subheadline.weight(.medium)).lineLimit(1)
                Spacer(minLength: 0)
                Text(TranscriptText.clock(seconds)).font(.caption.monospacedDigit())
                    .accessibilityIdentifier("audioPlaybackClock")
            }
            HStack(spacing: 6) {
                Button("Indietro di 15 secondi", systemImage: "gobackward.15") { Task { await audio.skipPlayback(by: -15) } }
                    .frame(minWidth: 44, minHeight: 44)
                positionSlider(seconds)
                Button("Avanti di 15 secondi", systemImage: "goforward.15") { Task { await audio.skipPlayback(by: 15) } }
                    .frame(minWidth: 44, minHeight: 44)
                Button("Ferma riproduzione", systemImage: "stop.circle.fill") { audio.stopPlayback() }
                    .frame(minWidth: 44, minHeight: 44).accessibilityIdentifier("audioStopPlayback")
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).font(.title2)
        }
    }

    private func positionSlider(_ seconds: Double) -> some View {
        Slider(value: Binding(get: { seconds }, set: { dragging = $0 }),
               in: 0...max(session.duration, 0.1), onEditingChanged: { editing in
            guard !editing, let target = dragging else { return }
            dragging = nil
            guard audio.playingSessionID == session.id else { return }
            Task { await audio.play(session, at: target) }
        })
        .accessibilityIdentifier("audioPlaybackPosition")
        .accessibilityLabel("Posizione di ascolto")
        .accessibilityValue(TranscriptText.clock(seconds))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: Task { await audio.skipPlayback(by: 15) }
            case .decrement: Task { await audio.skipPlayback(by: -15) }
            @unknown default: break
            }
        }
    }
}

private struct PendingAudioMutation {
    let sessionID: UUID
    let action: AudioLibraryAction
    let title: String
    let detail: String
}

@MainActor
private struct AudioFileShare: UIViewControllerRepresentable {
    let files: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: files, applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}
