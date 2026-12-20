import XCTest
@testable import NeuralNotesCore

final class AudioReplayOptionsTests: XCTestCase {
    func testPauseAtEndPlaysTheTailUntilRecordingResumesWithoutMovingTheBookmark() {
        var lesson = AudioSession(title: "Lezione")
        var first = AudioTimelineSegment(file: "audio/first.caf", start: 0, hostStart: 0)
        first.duration = 10
        let empty = AudioTimelineSegment(file: "audio/empty.caf", start: 10, hostStart: 0)
        lesson.segments = [first, empty]
        lesson.bookmarks = [.init(title: "Pausa", seconds: 10), .init(title: "Duplicato", seconds: 10)]
        XCTAssertEqual(AudioReplay.referenceStart(at: 10, duration: lesson.duration), 5)
        XCTAssertEqual(AudioReplay.keyPoints(lesson), [0, 5])
        XCTAssertEqual(AudioReplay.keyPoint(1, from: 0, session: lesson), 5)
        XCTAssertEqual(AudioLibraryQuery.firstMatch(in: lesson, query: "Pausa")?.seconds, 10)
        XCTAssertEqual(TranscriptChapters.make(session: lesson).last?.start, 10)

        var next = AudioTimelineSegment(file: "audio/next.caf", start: 10, hostStart: 0)
        next.duration = 5
        lesson.segments.append(next)
        XCTAssertEqual(AudioReplay.referenceStart(at: 10, duration: lesson.duration), 10)
        XCTAssertEqual(AudioReplay.keyPoints(lesson), [0, 10])
        XCTAssertEqual(AudioReplay.keyPoint(1, from: 5, session: lesson), 10)
        XCTAssertEqual(lesson.bookmarks?.map(\.seconds), [10, 10])
    }

    func testReferenceStartsAreExactInsideTheRecordingAndRejectUnplayableTimes() {
        XCTAssertEqual(AudioReplay.referenceStart(at: 1.25, duration: 1.25), 0)
        XCTAssertEqual(AudioReplay.referenceStart(at: 14.999, duration: 15), 14.999)
        XCTAssertEqual(AudioReplay.referenceStart(at: 15, duration: 15), 10)
        XCTAssertEqual(AudioReplay.referenceStart(at: 0, duration: 15), 0)
        XCTAssertNil(AudioReplay.referenceStart(at: 0, duration: 0))
        XCTAssertNil(AudioReplay.referenceStart(at: 1, duration: .infinity))
        XCTAssertNil(AudioReplay.referenceStart(at: .nan, duration: 10))
        XCTAssertNil(AudioReplay.referenceStart(at: -1, duration: 10))
        XCTAssertNil(AudioReplay.referenceStart(at: 10.1, duration: 10))
    }

    func testKeyPointsUseBookmarksAndLongTranscriptGapsWithoutDuplicatingOrInventingTimes() {
        var session = AudioSession(title: "Lezione")
        var media = AudioTimelineSegment(file: "audio/test.caf", start: 0, hostStart: 0); media.duration = 180; session.segments = [media]
        session.bookmarks = [.init(title: "Inizio", seconds: 0), .init(title: "Concetto", seconds: 60), .init(title: "Duplicato", seconds: 60.05), .init(title: "Non valido", seconds: .nan)]
        session.transcript = [.init(start: 90, duration: 10, text: "Ripresa"), .init(start: 0, duration: 20, text: "Prima"), .init(start: 18, duration: 42, text: "Si sovrappone")]
        XCTAssertEqual(AudioReplay.keyPoints(session), [0, 60, 90])
        XCTAssertEqual(AudioReplay.keyPoint(1, from: 60, session: session), 90)
        XCTAssertEqual(AudioReplay.keyPoint(-1, from: 90, session: session), 60)
        XCTAssertNil(AudioReplay.keyPoint(1, from: 100, session: session))
        XCTAssertNil(AudioReplay.keyPoint(-1, from: 0, session: session))
    }
    func testKeyPointsUseRecoveredPhrasesAndRespectManualMinuteCorrections() {
        var session = AudioSession(title: "Lezione interrotta")
        var media = AudioTimelineSegment(file: "audio/lezione.caf", start: 0, hostStart: 0)
        media.duration = 90
        session.segments = [media]
        session.transcriptionChunks = [
            .init(file: media.file, window: .init(start: 0, duration: 45), language: "it-IT",
                  segments: [.init(start: 1, duration: 3, text: "Apertura"), .init(start: 15, duration: 2, text: "Ripresa")]),
            .init(file: media.file, window: .init(start: 45, duration: 45), language: "it-IT",
                  segments: [.init(start: 74, duration: 1, text: "Conclusione")])
        ]
        session.bookmarks = [.init(title: "Rivedere", seconds: 62)]
        XCTAssertEqual(AudioReplay.keyPoints(session), [0, 15, 62, 74])
        session.transcriptCorrections = [.init(start: 0, text: "Primo minuto corretto")]
        XCTAssertEqual(AudioReplay.keyPoints(session), [0, 62, 74])
        XCTAssertEqual(AudioReplay.keyPoint(1, from: 62, session: session), 74)
    }
    func testShowAllCurrentStrokeIsOnlyTheRecentLinkedStrokeAndUnknownModeFallsBack() throws {
        let session = UUID()
        let anchors = [StrokeAnchor(signature: "old", audioSessionID: session, seconds: 1), StrokeAnchor(signature: "now", audioSessionID: session, seconds: 12)]
        XCTAssertEqual(AudioReplay.current(signatures: ["old", "unlinked", "now"], anchors: anchors, sessionID: session, seconds: 12.5), [2])
        XCTAssertTrue(AudioReplay.current(signatures: ["now"], anchors: anchors, sessionID: session, seconds: 18).isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(AudioReplayMode.self, from: Data("\"future\"".utf8)), .follow)
    }
}
