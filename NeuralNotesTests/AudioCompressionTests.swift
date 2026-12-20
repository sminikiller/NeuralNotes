import XCTest
import AVFoundation
import NeuralNotesCore
@testable import NeuralNotes

final class AudioCompressionTests: XCTestCase {
    @MainActor private final class TestRecorder: AudioRecordingDevice {
        let url: URL
        let starts: Bool
        var currentTime: TimeInterval = 0
        var isRecording = false
        var recordCalls = 0
        var onPrepare: (() -> Void)?

        init(url: URL, starts: Bool) { self.url = url; self.starts = starts }
        func prepareToRecord() -> Bool { onPrepare?(); return true }
        func record() -> Bool { recordCalls += 1; isRecording = starts; return starts }
        func stop() { isRecording = false; currentTime = 0 }
    }

    @MainActor private func recordingWorkspace(_ root: URL) throws -> DocumentWorkspace {
        let store = try NativeDocumentStore(root: root), manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        return DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID)
    }

    @MainActor func testFailedMicStartAndResumeRollBackReservationsWithoutLosingPriorAudio() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = try recordingWorkspace(root)
        let audio = AudioController(workspace: workspace)
        var devices: [TestRecorder] = []
        audio.recorderFactory = { url in
            // Alternate rejected and successful starts. The fixture CAF has
            // real frames so the interruption path can recover its exact time.
            let device = TestRecorder(url: url, starts: !devices.count.isMultiple(of: 2))
            if device.starts { try self.writePCM(url) } else { try Data().write(to: url) }
            devices.append(device)
            return device
        }
        await audio.start()
        let rejected = try XCTUnwrap(devices.first)
        XCTAssertEqual(rejected.recordCalls, 1)
        XCTAssertNotNil(audio.error); XCTAssertNil(audio.active); XCTAssertFalse(audio.transitioning)
        XCTAssertFalse(audio.recording); XCTAssertFalse(audio.paused)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rejected.url.path))
        let empty = try await workspace.catalog()
        XCTAssertTrue(empty.sessions.isEmpty)
        let recoveryAfterStart = try await workspace.catalogRecoveryStatus()
        XCTAssertTrue(recoveryAfterStart.canRestore)

        await audio.start()
        XCTAssertTrue(audio.recording); XCTAssertNil(audio.error)
        let first = try XCTUnwrap(devices.last)
        first.currentTime = 3.25
        await audio.pause()
        let before = try XCTUnwrap(audio.active)
        let bytes = try Data(contentsOf: first.url)
        await audio.start()
        XCTAssertNotNil(audio.error); XCTAssertTrue(audio.paused); XCTAssertFalse(audio.recording)
        let restored = try XCTUnwrap(audio.active)
        XCTAssertEqual(restored.id, before.id)
        XCTAssertEqual(restored.segments, before.segments)
        XCTAssertEqual(restored.revision, (before.revision ?? 0) + 2)
        XCTAssertEqual(restored.state, "paused")
        XCTAssertEqual(try Data(contentsOf: first.url), bytes)
        let saved = try await workspace.catalog()
        XCTAssertEqual(saved.sessions.count, 1)
        XCTAssertEqual(saved.sessions.first?.revision, restored.revision)
        XCTAssertEqual(saved.sessions.first?.segments, before.segments)
        let recoveryAfterResume = try await workspace.catalogRecoveryStatus()
        XCTAssertTrue(recoveryAfterResume.canRestore)

        await audio.start()
        let current = try XCTUnwrap(devices.last)
        XCTAssertTrue(current.isRecording); XCTAssertNil(audio.error)
        await audio.recordingStopped(ObjectIdentifier(first), reason: "Errore precedente", message: "Callback precedente")
        XCTAssertTrue(current.isRecording); XCTAssertTrue(audio.recording); XCTAssertNil(audio.error)
        current.currentTime = 1
        await audio.checkpointRecording()
        XCTAssertEqual(try XCTUnwrap(audio.recordingAnchor?.1), 4.25, accuracy: 0.001)
        current.stop()
        await audio.refreshRecordingAfterForeground()
        XCTAssertTrue(audio.paused); XCTAssertFalse(audio.recording)
        XCTAssertEqual(audio.active?.segments.map(\.start), [0, 3.25])
        XCTAssertEqual(audio.elapsed, 6.5, accuracy: 0.001)
        await audio.finish()
        await audio.compressionTask?.value
        let finished = try await workspace.catalog()
        XCTAssertEqual(finished.sessions.count, 1)
        XCTAssertEqual(finished.sessions.first?.state, "finished")
        XCTAssertEqual(finished.sessions.first?.duration, 6.5)
        XCTAssertNil(audio.active); XCTAssertFalse(audio.paused)
        await audio.close()
    }

    @MainActor func testPausedBookmarkPlaysTailThenExactBoundaryAfterResumeAndSave() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = try recordingWorkspace(root)
        let audio = AudioController(workspace: workspace)
        audio.recorderFactory = { url in
            try self.writePCM(url, frames: 441_000)
            return TestRecorder(url: url, starts: true)
        }
        await audio.start()
        await audio.pause()
        await audio.addBookmark(title: "Pausa")
        let paused = try XCTUnwrap(audio.active)
        let first = try XCTUnwrap(paused.bookmarks?.first)
        XCTAssertEqual(first.seconds, 10)
        await audio.play(paused, from: .bookmark(first.id))
        XCTAssertNil(audio.error)
        XCTAssertEqual(audio.playingSessionID, paused.id)
        XCTAssertEqual(audio.playback, 5, accuracy: 0.001)
        await audio.play(paused, at: paused.duration)
        XCTAssertNil(audio.playingSessionID)
        XCTAssertEqual(audio.playback, 10)

        await audio.start()
        await audio.pause()
        await audio.addBookmark(title: "Conclusione")
        await audio.finish()
        await audio.compressionTask?.value
        let saved = try await workspace.catalog()
        let lesson = try XCTUnwrap(saved.sessions.first)
        let last = try XCTUnwrap(lesson.bookmarks?.last)
        XCTAssertEqual(lesson.state, "finished")
        XCTAssertEqual(lesson.bookmarks?.map(\.seconds), [10, 20])
        // Use the pre-resume snapshot on purpose. The first mark now starts
        // part two, and the second mark did not exist in that snapshot.
        await audio.play(paused, from: .bookmark(first.id))
        XCTAssertNil(audio.error)
        XCTAssertEqual(audio.playingSessionID, lesson.id)
        XCTAssertEqual(audio.playback, 10, accuracy: 0.001)
        audio.playback = 9.5 // simulate a UI tick still showing the previous segment
        await audio.skipToKeyPoint(1)
        XCTAssertEqual(audio.playback, 15, accuracy: 0.001)
        audio.stopPlayback()
        await audio.play(paused, from: .bookmark(last.id))
        XCTAssertEqual(audio.playingSessionID, lesson.id)
        XCTAssertEqual(audio.playback, 15, accuracy: 0.001)
        await audio.skipPlayback(by: 15)
        XCTAssertNil(audio.playingSessionID)
        XCTAssertEqual(audio.playback, 20)
        await audio.play(paused, from: .reference(last.seconds))
        XCTAssertEqual(audio.playingSessionID, lesson.id)
        XCTAssertEqual(audio.playback, 15, accuracy: 0.001)
        audio.stopPlayback()
        await audio.removeBookmark(last, sessionID: lesson.id)
        await audio.play(lesson, from: .bookmark(last.id))
        XCTAssertNotNil(audio.error)
        XCTAssertNil(audio.playingSessionID)
        await audio.close()
    }

    @MainActor func testOtherWindowCannotStealDeviceAndBookmarksOnlyUseTheirOwnTimeline() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = try recordingWorkspace(root.appendingPathComponent("left"))
        let other = try recordingWorkspace(root.appendingPathComponent("right"))
        let audio = AudioController(workspace: workspace), second = AudioController(workspace: other)
        var finished = AudioSession(title: "Conclusa")
        let path = "audio/other.caf"
        try writePCM(try await workspace.url(path))
        var part = AudioTimelineSegment(file: path, start: 0, hostStart: 0)
        part.duration = 3.25; finished.segments = [part]; finished.state = "finished"
        try await workspace.saveSession(finished)
        await audio.load()
        let before = try XCTUnwrap(audio.sessions.first)
        audio.recorderFactory = { url in
            let device = TestRecorder(url: url, starts: true)
            device.currentTime = 90
            return device
        }
        var starts = 0
        second.recorderFactory = { url in
            starts += 1
            return TestRecorder(url: url, starts: true)
        }
        await audio.start()
        let id = try XCTUnwrap(audio.active?.id)
        await second.start()
        XCTAssertTrue(audio.recording)
        XCTAssertEqual(starts, 0)
        XCTAssertFalse(second.recording)
        XCTAssertTrue(second.error?.contains("altra finestra") == true)
        XCTAssertFalse(audio.canEditBookmarks(finished.id))
        await audio.addBookmark(sessionID: finished.id)
        await audio.addBookmark(title: "In diretta")
        let catalog = try await workspace.catalog()
        XCTAssertEqual(catalog.sessions.first { $0.id == before.id }, before)
        XCTAssertEqual(catalog.sessions.first { $0.id == id }?.bookmarks?.first?.seconds, 90)
        await audio.pause()
        await second.start()
        XCTAssertTrue(second.recording)
        XCTAssertEqual(starts, 1)
        audio.playingSessionID = id
        audio.playback = 7
        await audio.addBookmark(sessionID: id, title: "Riascolto")
        XCTAssertEqual(audio.active?.bookmarks?.map(\.seconds), [90, 7])
        let bookmark = try XCTUnwrap(audio.active?.bookmarks?.last)
        await audio.renameBookmark(bookmark.id, sessionID: id, title: "Esempio")
        XCTAssertEqual(audio.active?.bookmarks?.last?.title, "Esempio")
        await audio.close()
        XCTAssertTrue(second.recording)
        await second.close()
        let saved = try await workspace.catalog()
        XCTAssertEqual(saved.sessions.first { $0.id == id }?.bookmarks?.last?.seconds, 7)
        XCTAssertEqual(saved.sessions.first { $0.id == before.id }, before)
    }

    @MainActor func testRecoveryDiscardsOnlyEmptyInitialAttemptAndKeepsUnreadableMedia() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = try recordingWorkspace(root)
        var entry = AudioSession(title: "Interrotta")
        entry.state = "recording"; entry.revision = 1
        let file = "audio/attempt.caf"
        let url = try await workspace.url(file)
        try Data().write(to: url)
        entry.segments = [AudioTimelineSegment(file: file, start: 0, hostStart: 0)]
        try await workspace.saveSession(entry)
        do {
            _ = try await workspace.rollBackEmptyRecording(entry.id, file: file, expectedRevision: 2)
            XCTFail("La revisione non coincide")
        } catch WorkspaceFailure.staleRevision { }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let audio = AudioController(workspace: workspace)
        await audio.load()
        XCTAssertNil(audio.active); XCTAssertTrue(audio.sessions.isEmpty)
        let bytes = Data("CAF interrotto".utf8)
        audio.recorderFactory = { url in
            try bytes.write(to: url)
            return TestRecorder(url: url, starts: false)
        }
        await audio.start()
        XCTAssertTrue(audio.paused)
        let saved = try await workspace.catalog()
        let segment = try XCTUnwrap(saved.sessions.first?.segments.first)
        let preserved = try await workspace.url(segment.file)
        XCTAssertEqual(try Data(contentsOf: preserved), bytes)
        XCTAssertEqual(segment.endReason, "Avvio interrotto")
        await audio.close()
    }

    @MainActor func testInterruptionWhilePreparingNeverStartsTheMicrophone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = try recordingWorkspace(root)
        let audio = AudioController(workspace: workspace)
        var pending: TestRecorder?
        audio.recorderFactory = { url in
            let device = TestRecorder(url: url, starts: true)
            try Data().write(to: url)
            device.onPrepare = {
                NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
            }
            pending = device
            return device
        }
        await audio.start()
        XCTAssertEqual(pending?.recordCalls, 0)
        XCTAssertNil(audio.active); XCTAssertFalse(audio.recording); XCTAssertNotNil(audio.error)
        let catalog = try await workspace.catalog()
        XCTAssertTrue(catalog.sessions.isEmpty)
        await audio.close()
    }

    @MainActor func testInterruptedRecordingReloadUsesFinalFramesAndSkipsEmptyReservation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = try recordingWorkspace(root)
        let valid = "audio/valid.caf", empty = "audio/empty.caf"
        let source = try await workspace.url(valid), placeholder = try await workspace.url(empty)
        try writePCM(source); try Data().write(to: placeholder)
        var entry = AudioSession(title: "Interrotta")
        entry.state = "recording"; entry.revision = 8
        var first = AudioTimelineSegment(file: valid, start: 0, hostStart: 0)
        first.duration = 1
        entry.segments = [first, AudioTimelineSegment(file: empty, start: 1, hostStart: 0)]
        try await workspace.saveSession(entry)
        let audio = AudioController(workspace: workspace)
        await audio.load()
        XCTAssertFalse(audio.recording); XCTAssertTrue(audio.paused)
        XCTAssertEqual(audio.elapsed, 3.25, accuracy: 0.001)
        let catalog = try await workspace.catalog()
        XCTAssertEqual(catalog.sessions.first?.segments.map(\.file), [valid])
        XCTAssertEqual(catalog.sessions.first?.revision, 9)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        await audio.close()
    }

    func testSyntheticPCMConvertsToAACAndReadsFirstEndAndPartialBuffers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.caf"), output = root.appendingPathComponent("result.m4a")
        try writePCM(source)
        let check = try AudioCompression.encode(source: source, destination: output)
        XCTAssertTrue(check.isValid); XCTAssertEqual(check.duration, 3.25, accuracy: 0.0001)
        XCTAssertLessThan(abs(Double(check.decodedFrames) / check.decodedRate - check.duration), 0.05)
        XCTAssertLessThan(check.encodedBytes, Int64(try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0))
        XCTAssertFalse(AudioCompression.isPCM(output))
        var sizes: [UInt32] = []
        let frames = try AudioWindowReader.read(url: output, window: SpeechWindow(start: 0, duration: 0.1), chunk: 1024) { sizes.append($0.frameLength) }
        XCTAssertEqual(frames, 4410); XCTAssertTrue(sizes.allSatisfy { $0 <= 1024 }); XCTAssertLessThan(try XCTUnwrap(sizes.last), 1024)
        sizes = []
        let last = try AudioWindowReader.read(url: output, window: SpeechWindow(start: 3, duration: 1), chunk: 4096) { sizes.append($0.frameLength) }
        XCTAssertEqual(last, check.decodedFrames - 132300)
        XCTAssertTrue(sizes.allSatisfy { $0 <= 4096 }); XCTAssertGreaterThan(last, 0)
        XCTAssertLessThan(try XCTUnwrap(sizes.last), 4096)
        for start in [0.1, 2.9] {
            let pcm = try onset(source, window: SpeechWindow(start: start, duration: 0.35))
            let aac = try onset(output, window: SpeechWindow(start: start, duration: 0.35))
            XCTAssertEqual(pcm, aac, accuracy: 0.05, "AAC attack must remain aligned with page/audio anchors")
        }
        XCTAssertThrowsError(try AudioCompression.encode(source: source, destination: output))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    @MainActor func testCompressedSessionResumesMockTranscriptionWithOriginalWindowTimes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try NativeDocumentStore(root: root), manifest = DocumentManifest(documentID: UUID(), notebookID: UUID())
        try store.create(manifest)
        let workspace = DocumentWorkspace(package: store.packageURL(for: manifest.documentID), documentID: manifest.documentID, notebookID: manifest.notebookID)
        let path = "audio/synthetic.caf", source = try await workspace.url(path); try writePCM(source)
        var session = AudioSession(title: "Lezione AAC"); session.state = "finished"
        var part = AudioTimelineSegment(file: path, start: 0, hostStart: 10); part.duration = 3.25; session.segments = [part]
        session.transcriptionChunks = [TranscriptionChunk(file: path, window: SpeechWindow(start: 0, duration: 1), language: "it-IT", segments: [TranscriptSegment(start: 0.2, duration: 0.2, text: "Primo blocco")])]
        try await workspace.saveSession(session)
        var page = PageSnapshot(); page.anchors = [StrokeAnchor(signature: "ink", audioSessionID: session.id, seconds: 3)]
        _ = try await workspace.addPage(page)
        let audio = AudioController(workspace: workspace); await audio.load()
        audio.startCompression(session.id)
        audio.startTranscription(session); XCTAssertNil(audio.transcribingSessionID)
        await audio.compressionTask?.value; XCTAssertNil(audio.error)
        let compressed = try XCTUnwrap(audio.sessions.first)
        XCTAssertEqual(compressed.segments.first?.codec, "aac"); XCTAssertEqual(compressed.segments.first?.duration, 3.25)
        XCTAssertEqual(compressed.transcriptionChunks?.first?.window, session.transcriptionChunks?.first?.window)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        audio.transcriptionWindowLength = 1
        var windows: [SpeechWindow] = []
        audio.windowRecognition = { url, window, _ in
            XCTAssertEqual(url.pathExtension, "m4a"); windows.append(window)
            let frames = try AudioWindowReader.read(url: url, window: window, chunk: 2048) { XCTAssertLessThanOrEqual($0.frameLength, 2048) }
            XCTAssertGreaterThan(frames, 0)
            return [TranscriptSegment(start: 0, duration: min(0.1, window.duration), text: "Blocco AAC")]
        }
        audio.startTranscription(compressed); await audio.transcriptionTask?.value
        XCTAssertNil(audio.error); XCTAssertEqual(windows.map(\.start), [1, 2, 3]); XCTAssertEqual(windows.last?.duration, 0.25)
        let saved = try await workspace.catalog().sessions.first
        XCTAssertEqual(saved?.transcriptionChunks?.count, 4); XCTAssertEqual(saved?.transcriptionComplete, true)
        let pages = try await workspace.pages(); XCTAssertEqual(pages.first?.anchors.first?.seconds, 3)
        await audio.close()
    }

    private func writePCM(_ url: URL, frames: Int = 143_325) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100.0,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192))
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        var offset = 0
        let total = frames
        while offset < total {
            let count = min(8192, total - offset); buffer.frameLength = AVAudioFrameCount(count)
            for i in 0..<count {
                let t = Double(offset + i) / 44100
                let pulse = (0.25..<0.29).contains(t) || (3.0..<3.04).contains(t)
                samples[i] = pulse ? Float(sin(t * 2 * .pi * 880) * 0.8) : 0
            }
            try file.write(from: buffer); offset += count
        }
    }
    private func onset(_ url: URL, window: SpeechWindow) throws -> Double {
        var count: Int64 = 0, first: Double?
        try AudioWindowReader.read(url: url, window: window, chunk: 2048) { buffer in
            guard let values = buffer.floatChannelData?[0] else { return }
            for i in 0..<Int(buffer.frameLength) where first == nil {
                if abs(values[i]) > 0.12 { first = Double(count + Int64(i)) / buffer.format.sampleRate }
            }
            count += Int64(buffer.frameLength)
        }
        return try XCTUnwrap(first)
    }
}
