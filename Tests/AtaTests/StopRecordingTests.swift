@testable import Ata
import XCTest

/// Stopping a recording must come back even when Core Audio doesn't: the
/// teardown runs off the main actor and is waited for only so long.
final class StopRecordingTests: XCTestCase {
    func testQuickWorkFinishesInTime() async {
        let finished = await BoundedWait.run(seconds: 5) {}
        XCTAssertTrue(finished)
    }

    func testStuckWorkIsNotWaitedForPastTheLimit() async {
        let started = Date()
        let finished = await BoundedWait.run(seconds: 0.2) { Thread.sleep(forTimeInterval: 3) }
        XCTAssertFalse(finished)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testWorkDoesNotRunOnTheMainThread() async {
        let onMain = Box()
        _ = await BoundedWait.run(seconds: 5) { onMain.value = Thread.isMainThread }
        XCTAssertEqual(onMain.value, false)
    }

    func testTheLimitIsShort() {
        XCTAssertLessThanOrEqual(Recorder.teardownLimit, 10)
    }

    private final class Box: @unchecked Sendable {
        var value: Bool?
    }
}

/// Stopping goes back to idle at once; filing the meeting runs here, one stop
/// after another, and the next recording waits for it.
final class FinisherTests: XCTestCase {
    @MainActor
    func testJobsRunInOrderEvenWhenTheFirstIsSlow() async {
        let finisher = Finisher()
        var order: [Int] = []
        finisher.run {
            try? await Task.sleep(nanoseconds: 200_000_000)
            order.append(1)
        }
        finisher.run { order.append(2) }
        XCTAssertEqual(finisher.pending, 2)
        await finisher.wait()
        XCTAssertEqual(order, [1, 2])
        XCTAssertEqual(finisher.pending, 0)
    }

    @MainActor
    func testRunReturnsBeforeTheJobIsDone() {
        let finisher = Finisher()
        var done = false
        finisher.run {
            try? await Task.sleep(nanoseconds: 100_000_000)
            done = true
        }
        XCTAssertFalse(done)
    }

    @MainActor
    func testWaitingWithNothingGivenReturnsAtOnce() async {
        let finisher = Finisher()
        await finisher.wait()
        XCTAssertEqual(finisher.pending, 0)
    }
}

/// Quitting in the middle of a recording files it by the rules Stop uses: the
/// minutes count, and a recording with no audio is a failure, not a queue entry.
final class RecordingEndTests: XCTestCase {
    private final class FakeQuotaStore: QuotaStore {
        var values: [String: String] = [:]
        var sets = 0
        func get(_ account: String) -> String? { values[account] }
        func set(_ value: String, for account: String) {
            sets += 1
            values[account] = value
        }
    }

    private var fake: FakeQuotaStore!

    override class func setUp() {
        super.setUp()
        FilesTests.setUp()
    }

    override func setUp() {
        super.setUp()
        fake = FakeQuotaStore()
        QuotaLedger.store = fake
        QuotaLedger.resetCache()
    }

    override func tearDown() {
        QuotaLedger.store = KeychainQuotaStore()
        QuotaLedger.resetCache()
        fake = nil
        super.tearDown()
    }

    private func recording(audio: Bool) throws -> Meeting {
        let m = try Meeting.new(app: "Zoom")
        if audio {
            let url = m.dir.appendingPathComponent("mic.wav")
            try (WavWriter.header(dataBytes: 32_000) + Data(count: 32_000)).write(to: url)
        }
        return m
    }

    func testQuittingMidRecordingCountsTheMinutes() throws {
        let end = Date()
        let m = RecordingEnd.closed(try recording(audio: true), duration: 600, endedAt: end)
        XCTAssertEqual(m.status, .pending)
        XCTAssertNil(m.error)
        XCTAssertEqual(m.endedAt, end)
        XCTAssertEqual(m.duration, 600)
        RecordingEnd.count(m)
        XCTAssertEqual(QuotaLedger.entries()[m.id]?.seconds ?? -1, 600, accuracy: 0.001)
    }

    func testAnEmptyRecordingIsFailedAndCostsNothing() throws {
        let m = RecordingEnd.closed(try recording(audio: false), duration: 0, endedAt: Date())
        XCTAssertEqual(m.status, .failed)
        XCTAssertEqual(m.error, L("Empty recording"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: m.dir.path), "a failure never deletes the folder")
        RecordingEnd.count(m)
        XCTAssertTrue(QuotaLedger.entries().isEmpty)
    }

    func testCountingTwiceRecordsOnce() throws {
        var m = RecordingEnd.closed(try recording(audio: true), duration: 600, endedAt: Date())
        RecordingEnd.count(m)
        m.duration = 900
        RecordingEnd.count(m)
        XCTAssertEqual(fake.sets, 1)
        XCTAssertEqual(QuotaLedger.entries()[m.id]?.seconds ?? -1, 600, accuracy: 0.001)
    }
}

/// A recording ends by itself only when the app it began for lets the microphone go.
final class AutoStopTests: XCTestCase {
    func testARecordingStartedByHandIsNeverStoppedByAnotherApp() {
        var stop = AutoStop(app: nil)
        stop.appArrived("Slack", after: 60) // Slack takes the microphone halfway through…
        stop.appLeft(enabled: true) // …and lets it go
        XCTAssertNil(stop.due(detected: nil, quiet: 3_600))
    }

    func testARecordingThatBeganForAnAppStopsWhenTheAppLeaves() {
        var stop = AutoStop(app: "Zoom")
        XCTAssertNil(stop.due(detected: "Zoom", quiet: 60), "still in the meeting")
        XCTAssertNil(stop.due(detected: nil, quiet: 60), "not heard leaving yet")
        stop.appLeft(enabled: true)
        XCTAssertNil(stop.due(detected: nil, quiet: 9), "somebody was just talking")
        XCTAssertEqual(stop.due(detected: nil, quiet: 11), "Zoom", "named in the notification")
    }

    func testAnAppThatComesBackCallsItOff() {
        var stop = AutoStop(app: "Zoom")
        stop.appLeft(enabled: true)
        stop.appArrived("Zoom", after: 600)
        XCTAssertNil(stop.due(detected: nil, quiet: 60))
    }

    func testACalendarMeetingEndsWithTheCallThatOpenedJustAfterIt() {
        var stop = AutoStop(app: nil, scheduled: true)
        stop.appArrived("Zoom", after: 90)
        stop.appLeft(enabled: true)
        XCTAssertEqual(stop.due(detected: nil, quiet: 11), "Zoom")
    }

    func testACallTakenHalfwayThroughACalendarMeetingInARoomDoesNotEndIt() {
        var stop = AutoStop(app: nil, scheduled: true)
        stop.appArrived("Slack", after: 25 * 60)
        stop.appLeft(enabled: true)
        XCTAssertNil(stop.due(detected: nil, quiet: 3_600))
    }

    func testTheSettingTurnsItOff() {
        var stop = AutoStop(app: "Zoom")
        stop.appLeft(enabled: false)
        XCTAssertNil(stop.due(detected: nil, quiet: 60))
    }
}

/// Which warnings leave the menu as a notification, and how often.
final class RecordingAlertsTests: XCTestCase {
    func testEachProblemIsToldOncePerRecording() {
        var alerts = RecordingAlerts()
        XCTAssertEqual(alerts.new(in: Recorder.diskFullWarning), .storage)
        XCTAssertNil(alerts.new(in: Recorder.diskFullWarning), "the recorder says it every two seconds")
        XCTAssertEqual(alerts.new(in: Recorder.silentMicrophoneWarning), .microphone)
        XCTAssertEqual(alerts.new(in: Recorder.systemLostWarning), .systemAudio)
        XCTAssertNil(alerts.new(in: nil))
        XCTAssertNil(alerts.new(in: Recorder.silentMicrophoneWarning), "cleared and back is still the same problem")

        var next = RecordingAlerts()
        XCTAssertEqual(next.new(in: Recorder.diskFullWarning), .storage, "a new recording tells it again")
    }

    func testARetryOrASilentMacStaysInTheMenu() {
        var alerts = RecordingAlerts()
        XCTAssertNil(alerts.new(in: L("No microphone — retrying…")))
        XCTAssertNil(alerts.new(in: L("Reconnecting system audio…")))
        XCTAssertNil(alerts.new(in: L("Ata can't hear the other side — check the call's output device")))
        XCTAssertNil(alerts.new(in: RecordingStart.micOnlyWarning))
    }
}

/// No room for meeting.json at Stop. A folder nothing can be written into stands
/// in for the full disk.
final class UnsavedRecordingsTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        FilesTests.setUp()
    }

    private func writable(_ dir: URL, _ on: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: on ? 0o755 : 0o555], ofItemAtPath: dir.path)
    }

    /// Stopped, with 1 s of audio, and its meeting.json still saying "recording".
    private func stopped() throws -> Meeting {
        let m = try Meeting.new(app: "Zoom", staged: true)
        try (WavWriter.header(dataBytes: 0) + Data(count: 32_000)).write(to: m.micURL)
        XCTAssertTrue(Library.save(m))
        let dir = m.dir
        try writable(dir, false)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        return RecordingEnd.closed(m, duration: 1, endedAt: Date())
    }

    func testAMeetingThatCannotBeSavedIsReportedAndLeftWhereItIs() throws {
        let m = try stopped()
        XCTAssertNil(RecordingEnd.file(m))
        XCTAssertTrue(FileManager.default.fileExists(atPath: m.micURL.path), "audio is never deleted")
        XCTAssertTrue(m.dir.path.hasPrefix(Device.stagingDir.path), "the next launch still finds it")
        XCTAssertEqual(Library.load(m.id)?.status, .recording)
    }

    @MainActor
    func testItIsSavedAndQueuedOnceThereIsRoom() async throws {
        let m = try stopped()
        XCTAssertNil(RecordingEnd.file(m))
        var filed: [Meeting] = []
        let unsaved = UnsavedRecordings(every: 0.05) { filed.append($0) }
        unsaved.keep(m)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(filed.isEmpty)
        XCTAssertTrue(unsaved.holds(m.id), "still trying")

        try writable(m.dir, true)
        let deadline = Date().addingTimeInterval(5)
        while filed.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }

        XCTAssertTrue(unsaved.isEmpty)
        let saved = try XCTUnwrap(filed.first.flatMap { Library.load($0.id) })
        XCTAssertEqual(saved.status, .pending)
        XCTAssertEqual(saved.duration, 1)
        XCTAssertTrue(RunEnd.awaits(saved), "the queue takes it")
        XCTAssertTrue(saved.dir.path.hasPrefix(Paths.meetingsDir.path))
        XCTAssertFalse(saved.dir.path.hasPrefix(Device.stagingDir.path), "out of staging")
        XCTAssertEqual(try Data(contentsOf: saved.micURL),
                       WavWriter.header(dataBytes: 32_000) + Data(count: 32_000), "the header is put right too")
        try? FileManager.default.removeItem(at: saved.dir)
    }

    @MainActor
    func testAMeetingDeletedMeanwhileIsNotBroughtBack() async throws {
        let m = try stopped()
        try writable(m.dir, true)
        try FileManager.default.removeItem(at: m.dir)
        let unsaved = UnsavedRecordings(every: 0.02) { _ in XCTFail("nothing to file") }
        unsaved.keep(m)
        let deadline = Date().addingTimeInterval(5)
        while !unsaved.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(unsaved.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: m.dir.path))
    }
}
