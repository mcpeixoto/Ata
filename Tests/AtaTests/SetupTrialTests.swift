@testable import Ata
import XCTest

/// The welcome window's try-out, the restart it asks for, and what the library
/// says once setup is over.
final class SetupTrialTests: XCTestCase {
    // MARK: The restart

    @MainActor
    func testAGrantAsksWhileTheWindowIsOpen() {
        XCTAssertEqual(SetupModel.restartAction(justGranted: true, holds: true, mayRestart: true), .ask)
        XCTAssertEqual(SetupModel.restartAction(justGranted: true, holds: true, mayRestart: false), .ask)
    }

    @MainActor
    func testAGrantRestartsByItselfWithNoWindow() {
        XCTAssertEqual(SetupModel.restartAction(justGranted: true, holds: false, mayRestart: true), .restart)
        XCTAssertEqual(SetupModel.restartAction(justGranted: true, holds: false, mayRestart: false), .wait)
        XCTAssertEqual(SetupModel.restartAction(justGranted: false, holds: true, mayRestart: true), .none)
        XCTAssertEqual(SetupModel.restartAction(justGranted: false, holds: false, mayRestart: true), .none)
    }

    // MARK: Which engine writes it down

    func testWhisperFirstThenAppleThenWait() {
        XCTAssertEqual(TrialTranscript.engine(whisperReady: true, appleReady: true), .whisper)
        XCTAssertEqual(TrialTranscript.engine(whisperReady: true, appleReady: false), .whisper)
        XCTAssertEqual(TrialTranscript.engine(whisperReady: false, appleReady: true), .appleSpeech)
        XCTAssertEqual(TrialTranscript.engine(whisperReady: false, appleReady: false), .waitForModel)
    }

    // MARK: The words

    private func said(_ speaker: String, _ start: Int, _ text: String) -> Segment {
        Segment(speaker: speaker, start: start, end: start + 2_000, text: text)
    }

    @MainActor
    func testOneSidesSentencesAreJoined() {
        let lines = TrialRecording.lines([
            said(Speakers.me, 0, " The launch is on Friday."),
            said(Speakers.me, 2_000, "I'll send the copy on Wednesday."),
            said(Speakers.others, 6_000, "And now the weather forecast."),
        ])
        XCTAssertEqual(lines.map(\.mine), [true, false])
        XCTAssertEqual(lines.first?.text, "The launch is on Friday. I'll send the copy on Wednesday.")
        XCTAssertEqual(lines.map(\.id), [0, 1])
    }

    /// A video playing in the speakers is also in the microphone.
    @MainActor
    func testTheMacsOwnSoundIsNotPutInYourMouth() {
        let lines = TrialRecording.lines([
            said(Speakers.me, 100, "welcome back to the evening news"),
            said(Speakers.others, 0, "Welcome back to the evening news."),
        ])
        XCTAssertEqual(lines.map(\.mine), [false])
    }

    @MainActor
    func testNoiseIsNotWords() {
        XCTAssertEqual(TrialRecording.lines([said(Speakers.me, 0, "[BLANK_AUDIO]"), said(Speakers.me, 1, "  ")]), [])
    }

    // MARK: Never kept

    func testTheTryOutIsRecordedOutsideTheLibraryAndSweptAfterACrash() throws {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("trial-clip-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let other = parent.appendingPathComponent("someone-elses", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

        let left = try TrialClip.makeFolder(in: parent)
        try Data([1]).write(to: left.appendingPathComponent("mic.wav"))
        TrialClip.sweep(in: parent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: left.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "only folders it made")

        TrialClip.remove(other)
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    // MARK: The library afterwards

    func testTheLibrarySaysOneThingAtATime() {
        var state = LibraryNotice.State()
        state.modelReady = false
        state.downloadProgress = 0.4
        state.appleIsOff = true
        XCTAssertEqual(LibraryNotice.choose(state), .downloading(0.4))
        state.downloadError = "No room"
        XCTAssertEqual(LibraryNotice.choose(state), .downloadFailed("No room"))

        state.modelReady = true
        XCTAssertEqual(LibraryNotice.choose(state), .menuBar)
        state.menuBarTipDismissed = true
        XCTAssertEqual(LibraryNotice.choose(state), .appleIntelligence)
        state.appleDismissed = true
        XCTAssertNil(LibraryNotice.choose(state), "the calendar waits for a first meeting")
        state.hasMeetings = true
        XCTAssertEqual(LibraryNotice.choose(state), .calendar)
        state.calendarDismissed = true
        XCTAssertNil(LibraryNotice.choose(state))
    }

    func testSomeoneWithMeetingsIsNotToldWhereAtaLives() {
        var state = LibraryNotice.State()
        state.hasMeetings = true
        state.calendarPrompt = true
        XCTAssertNil(LibraryNotice.choose(state))
    }

    /// The welcome shows the very meeting that is waiting in the library.
    func testTheWelcomeShowsTheExampleMeeting() {
        let sample = SampleMeeting.preview
        XCTAssertEqual(sample.lines.count, 6)
        XCTAssertFalse(sample.summary.isEmpty)
        XCTAssertEqual(sample.people.count, 2)
        XCTAssertTrue(sample.lines.contains { $0.start == sample.answeredAt }, "the citation points at a real line")
    }
}
