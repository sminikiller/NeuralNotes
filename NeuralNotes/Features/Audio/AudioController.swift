import AVFoundation
import Observation
import NeuralNotesCore

/// A test device can exercise the same catalog writes without opening a microphone.
@MainActor
protocol AudioRecordingDevice: AnyObject {
    var url: URL { get }
    var currentTime: TimeInterval { get }
    var isRecording: Bool { get }
    func prepareToRecord() -> Bool
    func record() -> Bool
    func stop()
}

extension AVAudioRecorder: AudioRecordingDevice {}

@MainActor @Observable
final class AudioController: NSObject, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    let workspace: DocumentWorkspace
    var sessions: [AudioSession] = []
    var active: AudioSession?
    var recording = false
    var paused = false
    var elapsed: Double = 0
    var replayInk = false
    var replayMode = AudioReplayMode.follow {
        didSet { UserDefaults.standard.set(replayMode.rawValue, forKey: "audio.replayMode.\(workspace.documentID)") }
    }
    private(set) var playbackRate: Double = 1
    var playback: Double = 0
    var playingSessionID: UUID?
    var error: String?
    var transcribingSessionID: UUID?
    var transcriptionProgress = 0.0
    var transcriptionStatus = ""
    /// Session whose last transcription message stays visible after the job ends.
    var transcriptionStatusSessionID: UUID?
    @ObservationIgnored var transcriptionTask: Task<Void, Never>?
    var compressingSessionID: UUID?
    var compressionStatus = ""
    @ObservationIgnored var compressionTask: Task<Void, Never>?
    /// Lecture notes ("sbobina") written by the AI one chapter at a time.
    var notesSessionID: UUID?
    var notesProgress = 0.0
    var notesStatus = ""
    var notesStatusSessionID: UUID?
    @ObservationIgnored var notesTask: Task<Void, Never>?
    /// Tests inject the model call; the app uses the AI engine chosen by the student.
    @ObservationIgnored var notesGeneration: (@MainActor (AIRequest) async throws -> AIArtifact)?
    @ObservationIgnored var windowRecognition: (@MainActor (URL, SpeechWindow, String) async throws -> [TranscriptSegment])?
    /// Seconds per recognition block; tests use short blocks to simulate long recordings.
    @ObservationIgnored var transcriptionWindowLength: Double = 45
    var canTranscribe: Bool { !closed && !recording && !transitioning && compressionTask == nil && compressingSessionID == nil && notesTask == nil }
    var backgroundAudioConfigured: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])?.contains("audio") == true
    }
    private(set) var transitioning = false
    @ObservationIgnored var recorderFactory: (@MainActor (URL) throws -> any AudioRecordingDevice)?
    // AVAudioSession is shared by all iPad windows. A player must never
    // change the category while another notebook is starting or recording.
    private static weak var audioOwner: AudioController?
    @ObservationIgnored private var deviceActive = false
    @ObservationIgnored private var recorder: (any AudioRecordingDevice)?
    @ObservationIgnored private var startingRecording = false
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var interruption: NSObjectProtocol?
    @ObservationIgnored private var routeChange: NSObjectProtocol?
    @ObservationIgnored private var playingIndex = 0
    @ObservationIgnored private var playbackGeneration = UUID()
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var suspended = false

    var recordingAnchor: (UUID, Double)? {
        guard recording, let active, let segment = active.segments.last else { return nil }
        return (active.id, segment.start + max(segment.duration, recorder?.currentTime ?? 0))
    }

    init(workspace: DocumentWorkspace) {
        self.workspace = workspace
        super.init()
        replayMode = UserDefaults.standard.string(forKey: "audio.replayMode.\(workspace.documentID)").flatMap(AudioReplayMode.init(rawValue:)) ?? .follow
        interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main) { [weak self] notification in
                guard let kind = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      kind == AVAudioSession.InterruptionType.began.rawValue else { return }
                MainActor.assumeIsolated {
                    self?.interruptRecording(reason: "Interruzione di sistema")
                }
            }
        routeChange = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main) { [weak self] notification in
                guard let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
                MainActor.assumeIsolated {
                    self?.interruptRecording(reason: "Dispositivo audio scollegato")
                }
            }
    }

    private func acquireAudio() -> Bool {
        if let other = Self.audioOwner, other !== self {
            if other.playingSessionID != nil { other.stopPlayback() }
            else {
                error = "Una lezione è in registrazione in un’altra finestra. Mettila in pausa per usare l’audio qui."
                return false
            }
        }
        Self.audioOwner = self
        return true
    }

    private func releaseAudio() {
        guard Self.audioOwner === self else { return }
        Self.audioOwner = nil
        guard deviceActive else { return }
        deviceActive = false
        do { try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        catch { self.error = error.localizedDescription }
    }

    private func interruptRecording(reason: String) {
        if playingSessionID != nil { stopPlayback() }
        if startingRecording {
            startingRecording = false
            error = "\(reason). Riprova ad avviare la registrazione."
        }
        guard let recorder, recording else { return }
        let id = ObjectIdentifier(recorder)
        Task { @MainActor [weak self] in
            await self?.recordingStopped(id, reason: reason, message: "\(reason). Premi Riprendi quando vuoi continuare.")
        }
    }

    // Use finalized file frames when the device has already reset currentTime.
    // A nonempty unreadable file is not proof of an empty recording.
    private nonisolated static func recordedDuration(at url: URL) -> Double? {
        if (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 0 { return 0 }
        guard let file = try? AVAudioFile(forReading: url), file.length >= 0 else { return nil }
        let rate = file.processingFormat.sampleRate
        guard rate.isFinite, rate > 0 else { return nil }
        return Double(file.length) / rate
    }

    func load(catalog initial: DocumentCatalog? = nil) async {
        guard !recording else { return }
        do {
            if let initial { sessions = initial.sessions }
            else { sessions = try await workspace.catalog().sessions }
            // Another window may still be writing this very file.
            if let owner = Self.audioOwner, owner !== self, owner.workspace.documentID == workspace.documentID,
               owner.recording || owner.startingRecording { return }
            for index in sessions.indices.reversed() where sessions[index].state != "finished" {
                // A normally paused session already has committed durations.
                // Probe media only after an interrupted recording or unknown duration.
                guard sessions[index].state == "recording" || sessions[index].segments.contains(where: { $0.duration <= 0 }) else { continue }
                var repaired = sessions[index]
                var start: Double = 0
                var segments: [AudioTimelineSegment] = []
                for original in repaired.segments {
                    var segment = original
                    let url = try await workspace.url(segment.file)
                    if !FileManager.default.fileExists(atPath: url.path), segment.duration == 0 { continue }
                    let duration = await Task.detached(priority: .utility) { Self.recordedDuration(at: url) }.value
                    if duration == 0, segment.duration == 0 { continue }
                    if let duration, duration.isFinite { segment.duration = max(segment.duration, duration) }
                    segment.start = start; start += segment.duration; segments.append(segment)
                }
                if segments.isEmpty, repaired.state == "recording", repaired.revision == 1,
                   repaired.segments.count == 1, let first = repaired.segments.first, first.start == 0,
                   first.file.hasPrefix("audio/"), first.file.hasSuffix(".caf"),
                   repaired.bookmarks?.isEmpty != false, repaired.transcriptionChunks?.isEmpty != false,
                   repaired.transcriptCorrections?.isEmpty != false, repaired.transcript.isEmpty,
                   repaired.lectureNotes == nil, repaired.trashedAt == nil, repaired.isArchived != true {
                    _ = try await workspace.rollBackEmptyRecording(repaired.id, file: first.file, expectedRevision: 1)
                    sessions.remove(at: index)
                    continue
                }
                repaired.segments = segments; repaired.state = "paused"
                if repaired != sessions[index] {
                    repaired.revision = (repaired.revision ?? 0) + 1
                    try await workspace.saveSession(repaired); sessions[index] = repaired
                }
            }
            // Incomplete sessions remain visible and playable. Never resume the mic implicitly.
            if let pending = sessions.last(where: { $0.state != "finished" }) {
                active = pending; paused = true; elapsed = pending.duration
            }
            if let pending = try await workspace.pendingAudioCompression() { startCompression(pending.sessionID) }
        } catch { self.error = error.localizedDescription }
    }

    func start() async {
        guard !recording, !transitioning, !closed, !suspended, transcribingSessionID == nil, compressionTask == nil, compressingSessionID == nil else { return }
        transitioning = true; startingRecording = true; error = nil
        defer {
            transitioning = false; startingRecording = false
            if !recording && playingSessionID == nil { releaseAudio() }
        }
        if recorderFactory == nil {
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard allowed else { error = "Abilita il microfono nelle impostazioni per registrare."; return }
        }
        guard !closed, !suspended, startingRecording, !Task.isCancelled else { return }
        do {
            stopPlayback()
            var entry = active ?? AudioSession(title: "Registrazione \(sessions.count + 1)")
            let file = "audio/\(entry.id)-\(UUID()).caf"
            let url = try await workspace.url(file)
            guard !closed, !suspended, startingRecording, !Task.isCancelled else { return }
            guard !FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
            guard acquireAudio() else { return }
            let audio: any AudioRecordingDevice
            if let recorderFactory {
                audio = try recorderFactory(url)
            } else {
                let session = AVAudioSession.sharedInstance()
                #if compiler(>=6.2)
                let bluetooth: AVAudioSession.CategoryOptions = .allowBluetoothHFP
                #else
                let bluetooth: AVAudioSession.CategoryOptions = .allowBluetooth
                #endif
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, bluetooth])
                try session.setActive(true)
                deviceActive = true
                let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 44100.0, AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false]
                let device = try AVAudioRecorder(url: url, settings: settings)
                device.delegate = self
                audio = device
            }
            guard audio.prepareToRecord() else { audio.stop(); throw CocoaError(.fileWriteUnknown) }
            entry.segments.append(AudioTimelineSegment(file: file, start: entry.duration,
                // Playback/anchors use session-relative start and duration.
                // Keep the legacy field decodable without collecting device uptime.
                hostStart: 0))
            entry.state = "recording"
            entry.revision = (entry.revision ?? 0) + 1
            // Persist the file reference before starting the microphone.
            do { try await workspace.saveSession(entry) }
            catch { audio.stop(); throw error }
            let ready = !closed && !suspended && startingRecording && !Task.isCancelled
            guard ready && audio.record() else {
                audio.stop()
                try await undoUnstartedSegment(entry, url: url)
                if ready { error = "Registrazione non avviata. Controlla il microfono e lo spazio disponibile, poi riprova." }
                return
            }
            recorder = audio; active = entry; recording = true; paused = false; elapsed = entry.duration
            beginTicker()
        } catch { self.error = error.localizedDescription }
    }

    private func undoUnstartedSegment(_ reserved: AudioSession, url: URL) async throws {
        guard let last = reserved.segments.indices.last else { throw WorkspaceFailure.staleRevision }
        let duration = Self.recordedDuration(at: url)
        if duration == 0 || !FileManager.default.fileExists(atPath: url.path) {
            active = try await workspace.rollBackEmptyRecording(reserved.id, file: reserved.segments[last].file,
                expectedRevision: reserved.revision ?? 0)
        } else {
            // An unreadable, nonempty file can still contain the student's voice.
            var interrupted = reserved
            interrupted.segments[last].duration = duration ?? 0
            interrupted.segments[last].endReason = "Avvio interrotto"
            interrupted.state = "paused"
            interrupted.revision = (reserved.revision ?? 0) + 1
            try await workspace.saveSession(interrupted)
            active = interrupted
        }
        paused = active != nil; elapsed = active?.duration ?? 0
        sessions = try await workspace.catalog().sessions
    }

    func pause(reason: String = "Pausa") async {
        guard recording, var entry = active, !entry.segments.isEmpty else { return }
        let url = recorder?.url
        var duration = max(recorder?.currentTime ?? 0, entry.segments[entry.segments.count - 1].duration)
        recorder?.stop(); recorder = nil
        releaseAudio()
        if let url, let measured = Self.recordedDuration(at: url) { duration = max(duration, measured) }
        entry.segments[entry.segments.count - 1].duration = duration
        entry.segments[entry.segments.count - 1].endReason = reason
        entry.state = "paused"
        entry.revision = (entry.revision ?? 0) + 1
        active = entry; recording = false; paused = true; elapsed = entry.duration
        _ = await persist(entry)
    }

    /// Snapshot metadata without stopping the recorder or deactivating its session.
    /// The background audio mode keeps AVFoundation active while the screen locks.
    func checkpointRecording() async {
        guard recording, var entry = active, !entry.segments.isEmpty else { return }
        let last = entry.segments.count - 1
        entry.segments[last].duration = max(entry.segments[last].duration, recorder?.currentTime ?? 0)
        entry.revision = (entry.revision ?? 0) + 1
        active = entry; elapsed = entry.duration
        _ = await persist(entry)
    }

    func refreshRecordingAfterForeground() async {
        guard recording else { return }
        if recorder?.isRecording == true { await checkpointRecording() }
        else {
            await pause(reason: "Registrazione interrotta dal sistema")
            error = "Il sistema ha interrotto la registrazione. L’audio già scritto è conservato; premi Riprendi per continuare."
        }
    }

    func finish() async {
        guard !transitioning else { return }
        transitioning = true
        var compressedID: UUID?
        defer { transitioning = false; if let compressedID { startCompression(compressedID) } }
        if recording { await pause(reason: "Fine registrazione") }
        guard var entry = active else { return }
        if playingSessionID == entry.id { stopPlayback() }
        entry.state = "finished"
        entry.revision = (entry.revision ?? 0) + 1
        guard await persist(entry) else { return }
        active = nil; paused = false
        compressedID = entry.id
    }

    private func persist(_ entry: AudioSession) async -> Bool {
        do {
            try await workspace.saveSession(entry)
            sessions = try await workspace.catalog().sessions
            return true
        } catch { self.error = "Audio conservato sul dispositivo, ma indice non salvato: \(error.localizedDescription)"; return false }
    }

    enum PlaybackTarget {
        case position(Double)
        case reference(Double)
        case bookmark(UUID)

        func start(in session: AudioSession) -> Double? {
            let time: Double
            switch self {
            case .position(let seconds):
                return seconds.isFinite ? seconds : nil
            case .reference(let seconds):
                time = seconds
            case .bookmark(let id):
                guard let bookmark = session.bookmarks?.first(where: { $0.id == id && $0.isValid }) else { return nil }
                time = bookmark.seconds
            }
            return AudioReplay.referenceStart(at: time, duration: session.duration)
        }
    }

    func play(_ requested: AudioSession, at seconds: Double = 0) async {
        await play(requested, from: .position(seconds))
    }

    func play(_ requested: AudioSession, from target: PlaybackTarget) async {
        guard !closed, !suspended, !transitioning else { return }
        guard compressionTask == nil, compressingSessionID == nil else { error = "Attendi o metti in pausa la compressione prima dell’ascolto."; return }
        guard !recording else { error = "Metti in pausa la registrazione prima di riprodurre."; return }
        // An ink tap can pass the snapshot from before pause, missing the last
        // part. Always resolve the committed media paths and current trash state.
        guard let session = active?.id == requested.id ? active : sessions.first(where: { $0.id == requested.id }),
              session.trashedAt == nil else {
            error = "La registrazione non è disponibile. Controlla il cestino audio."; return
        }
        guard let seconds = target.start(in: session) else {
            error = "Questo punto di ascolto non è disponibile nella registrazione."
            return
        }
        guard let index = session.segments.firstIndex(where: { $0.duration > 0 && seconds < $0.start + $0.duration }) else {
            if playingSessionID == session.id { stopPlayback(); playback = session.duration }
            if session.duration <= 0 { error = "Questa registrazione non contiene audio riproducibile." }
            return
        }
        let offset = max(0, seconds - session.segments[index].start)
        if playingSessionID == session.id, playingIndex == index, let player, player.isPlaying {
            error = nil
            player.currentTime = offset
            playback = session.segments[index].start + offset
            return
        }
        guard acquireAudio() else { return }
        do {
            clearPlayer()
            playingSessionID = session.id; playingIndex = index
            if !deviceActive {
                let audio = AVAudioSession.sharedInstance()
                try audio.setCategory(.playback); try audio.setActive(true)
                deviceActive = true
            }
            error = nil
            try await playSegment(session, index: index, offset: offset)
            beginTicker()
        } catch is CancellationError { }
        catch { self.error = error.localizedDescription; stopPlayback() }
    }

    private func playSegment(_ session: AudioSession, index: Int, offset: Double) async throws {
        let generation = playbackGeneration
        let url = try await workspace.url(session.segments[index].file)
        guard generation == playbackGeneration, playingSessionID == session.id, !recording, !closed else { throw CancellationError() }
        let audio = try AVAudioPlayer(contentsOf: url)
        audio.delegate = self; audio.currentTime = offset
        audio.enableRate = true; audio.rate = Float(playbackRate)
        playback = session.segments[index].start + offset
        guard audio.prepareToPlay(), audio.play() else { throw CocoaError(.fileReadCorruptFile) }
        player = audio; playingIndex = index
    }

    func setPlaybackRate(_ rate: Double) {
        guard rate.isFinite, (0.5...2).contains(rate) else { return }
        playbackRate = rate; player?.enableRate = true; player?.rate = Float(rate)
    }

    func organize(_ id: UUID, action: AudioLibraryAction) async {
        guard canTranscribe, transcribingSessionID == nil, notesSessionID != id, active?.id != id, let value = sessions.first(where: { $0.id == id }) else {
            error = "Termina la registrazione o attendi la trascrizione prima di modificare l’archivio."; return
        }
        transitioning = true; defer { transitioning = false }
        do {
            _ = try await workspace.changeAudioSession(id, expectedRevision: value.revision ?? 0, action: action)
            if case .trash = action, playingSessionID == id { stopPlayback() }
            sessions = try await workspace.catalog().sessions
        } catch { self.error = error.localizedDescription }
    }

    func canEditBookmarks(_ id: UUID) -> Bool {
        !closed && !transitioning && transcribingSessionID == nil && notesSessionID != id
            && compressionTask == nil && compressingSessionID == nil
            && (!recording || active?.id == id)
    }

    func addBookmark(sessionID: UUID? = nil, title: String = "Momento importante") async {
        guard let id = sessionID ?? playingSessionID ?? active?.id, canEditBookmarks(id) else { return }
        let entry = active?.id == id ? active : sessions.first { $0.id == id }
        guard var value = entry, value.trashedAt == nil, (value.bookmarks?.count ?? 0) < 1000 else { return }
        let seconds: Double
        if playingSessionID == id {
            seconds = currentPlaybackPosition(in: value)
        } else if active?.id == id {
            seconds = recordingAnchor?.1 ?? elapsed
            if recording, let last = value.segments.indices.last {
                value.segments[last].duration = max(value.segments[last].duration, seconds - value.segments[last].start)
            }
        } else { seconds = 0 }
        do {
            let name = try LibraryName.validated(title)
            let stamp = min(value.duration, max(0, seconds))
            value.bookmarks = (value.bookmarks ?? []) + [AudioBookmark(title: name, seconds: stamp)]
        } catch { self.error = error.localizedDescription; return }
        value.revision = (value.revision ?? 0) + 1
        if active?.id == id { active = value }
        _ = await persist(value)
    }

    func removeBookmark(_ bookmark: AudioBookmark, sessionID: UUID) async {
        guard canEditBookmarks(sessionID), var value = active?.id == sessionID ? active : sessions.first(where: { $0.id == sessionID }),
              value.trashedAt == nil, value.bookmarks?.contains(where: { $0.id == bookmark.id }) == true else { return }
        value.bookmarks?.removeAll { $0.id == bookmark.id }; value.revision = (value.revision ?? 0) + 1
        if active?.id == sessionID { active = value }
        _ = await persist(value)
    }

    func renameBookmark(_ bookmarkID: UUID, sessionID: UUID, title: String) async {
        guard canEditBookmarks(sessionID), var value = active?.id == sessionID ? active : sessions.first(where: { $0.id == sessionID }),
              value.trashedAt == nil, let i = value.bookmarks?.firstIndex(where: { $0.id == bookmarkID }) else { return }
        do {
            value.bookmarks?[i].title = try LibraryName.validated(title); value.revision = (value.revision ?? 0) + 1
            if active?.id == sessionID { active = value }; _ = await persist(value)
        } catch { self.error = error.localizedDescription }
    }

    @discardableResult
    func importAudio(_ source: URL) async -> Bool {
        guard canTranscribe, transcribingSessionID == nil else { return false }
        transitioning = true; defer { transitioning = false }
        let scoped = source.startAccessingSecurityScopedResource(); defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            let asset = AVURLAsset(url: source)
            let duration = try await asset.load(.duration).seconds
            let session = try await workspace.importAudio(from: source, duration: duration, title: source.deletingPathExtension().lastPathComponent)
            sessions = try await workspace.catalog().sessions
            transcriptionStatusSessionID = session.id; transcriptionStatus = "Audio importato. Puoi riprodurlo o trascriverlo sul dispositivo."
            return true
        } catch { self.error = error.localizedDescription; return false }
    }

    private func clearPlayer() {
        playbackGeneration = UUID()
        player?.stop(); player = nil; playingSessionID = nil
    }

    func stopPlayback() {
        guard playingSessionID != nil || player != nil else { return }
        clearPlayer()
        releaseAudio()
    }

    // The displayed clock updates every half second. At 2× it can be almost
    // a second behind, enough for Next to select the point we just passed.
    private func currentPlaybackPosition(in session: AudioSession) -> Double {
        guard let player, session.segments.indices.contains(playingIndex) else { return playback }
        return session.segments[playingIndex].start + player.currentTime
    }

    func skipPlayback(by seconds: Double) async {
        guard seconds.isFinite, let id = playingSessionID, let session = sessions.first(where: { $0.id == id }) else { return }
        let target = min(session.duration, max(0, currentPlaybackPosition(in: session) + seconds))
        if target >= session.duration { stopPlayback(); playback = session.duration }
        else { await play(session, at: target) }
    }

    func skipToKeyPoint(_ direction: Int) async {
        guard let id = playingSessionID, let session = sessions.first(where: { $0.id == id }),
              let target = AudioReplay.keyPoint(direction, from: currentPlaybackPosition(in: session), session: session) else { return }
        await play(session, at: target)
    }

    func suspendForTabChange() async {
        suspended = true
        if recording { await pause(reason: "Cambio scheda") }
        stopPlayback()
    }

    func resumeAfterTabChange() { suspended = false }

    private func beginTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            var count = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self else { return }
                if self.recording, var entry = self.active, !entry.segments.isEmpty {
                    entry.segments[entry.segments.count - 1].duration = max(
                        entry.segments[entry.segments.count - 1].duration, self.recorder?.currentTime ?? 0)
                    entry.revision = (entry.revision ?? 0) + 1
                    self.active = entry; self.elapsed = entry.duration
                    count += 1
                    if count % 4 == 0 { _ = await self.persist(entry) }
                } else if let id = self.playingSessionID,
                          let entry = self.sessions.first(where: { $0.id == id }),
                          entry.segments.indices.contains(self.playingIndex) {
                    self.playback = entry.segments[self.playingIndex].start + (self.player?.currentTime ?? 0)
                } else { return }
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedPlayer = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let currentPlayer = self.player, ObjectIdentifier(currentPlayer) == finishedPlayer, let id = self.playingSessionID,
                  let entry = self.sessions.first(where: { $0.id == id }) else { return }
            guard flag, let next = entry.segments.indices.first(where: {
                $0 > self.playingIndex && entry.segments[$0].duration > 0
            }) else {
                if flag { self.playback = entry.duration }
                self.stopPlayback()
                return
            }
            do { try await self.playSegment(entry, index: next, offset: 0) }
            catch is CancellationError { }
            catch { self.error = error.localizedDescription; self.stopPlayback() }
        }
    }

    // AVFoundation can deliver a stop/error from the previous segment after
    // the student has already tapped Resume. Never stop the new device then.
    func recordingStopped(_ id: ObjectIdentifier, reason: String, message: String) async {
        guard recording, let recorder, ObjectIdentifier(recorder) == id else { return }
        await pause(reason: reason)
        if !recording, !closed, error == nil { error = message }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        let id = ObjectIdentifier(recorder)
        let message = error?.localizedDescription ?? "Errore durante la registrazione."
        Task { @MainActor [weak self] in
            await self?.recordingStopped(id, reason: "Errore registrazione", message: message)
        }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let id = ObjectIdentifier(recorder)
        let message = flag ? "Registrazione arrestata. Premi Riprendi per continuare."
            : "La registrazione si è interrotta. Controlla lo spazio disponibile prima di riprendere."
        Task { @MainActor [weak self] in
            await self?.recordingStopped(id, reason: "Registrazione interrotta", message: message)
        }
    }

    func close() async {
        closed = true
        compressionTask?.cancel(); await compressionTask?.value; compressionTask = nil
        transcriptionTask?.cancel(); await transcriptionTask?.value; transcriptionTask = nil
        notesTask?.cancel(); await notesTask?.value; notesTask = nil
        if recording { await pause(reason: "Chiusura quaderno") }
        stopPlayback(); ticker?.cancel(); ticker = nil
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
        if let routeChange { NotificationCenter.default.removeObserver(routeChange) }
        routeChange = nil
    }
}
