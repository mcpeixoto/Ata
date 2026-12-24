@testable import Ata
import XCTest

final class FirstRunTests: XCTestCase {
    func testTheDownloadNeedsRoomAndAMargin() {
        let gb: Int64 = 1_000_000_000
        XCTAssertTrue(DiskCheck.hasRoom(available: 5 * gb, needed: gb))
        XCTAssertFalse(DiskCheck.hasRoom(available: gb, needed: gb), "exactly full is not room")
        XCTAssertTrue(DiskCheck.hasRoom(available: nil, needed: gb), "not knowing is no reason to refuse")
    }

    /// Found by quitting halfway for real: the resumed download arrived whole and
    /// was then thrown away, because only 200 counted as success.
    func testAResumedDownloadCountsAsFinished() {
        XCTAssertTrue(Downloader.isComplete(status: 200))
        XCTAssertTrue(Downloader.isComplete(status: 206))
        XCTAssertFalse(Downloader.isComplete(status: 404))
        XCTAssertFalse(Downloader.isComplete(status: 500))
    }

    func testOnlyApplicationsCountsAsSettled() {
        XCTAssertTrue(InstallLocation.isSettled("/Applications/Ata.app", home: "/Users/a"))
        XCTAssertTrue(InstallLocation.isSettled("/Users/a/Applications/Ata.app", home: "/Users/a"))
        XCTAssertFalse(InstallLocation.isSettled("/Users/a/Downloads/Ata.app", home: "/Users/a"))
        XCTAssertFalse(InstallLocation.isSettled("/Volumes/Ata/Ata.app", home: "/Users/a"))
        XCTAssertFalse(InstallLocation.isSettled("/private/var/folders/x/AppTranslocation/y/d/Ata.app", home: "/Users/a"))
    }

    func testAQueuedMeetingSaysWhatItIsWaitingFor() {
        XCTAssertNil(QueueReason.text(whisper: true, model: true, progress: nil, error: nil))
        XCTAssertTrue(QueueReason.text(whisper: true, model: false, progress: 0.64, error: nil)!.contains("64"))
        XCTAssertTrue(QueueReason.text(whisper: true, model: false, progress: nil, error: "offline")!.contains("offline"))
        XCTAssertNotNil(QueueReason.text(whisper: false, model: true, progress: nil, error: nil))
    }

    func testAQueuedMeetingSaysItWaitsForTheCall() {
        XCTAssertEqual(QueueReason.text(.init(call: true)), L("Waiting for your call to end."))
        XCTAssertTrue(QueueReason.text(.init(claimedBy: "Ana's iPhone"))!.contains("Ana's iPhone"))
    }

    func testTheFirstReasonWins() {
        var hold = QueueReason.Hold(call: true, repairing: true, movingToICloud: true, claimedBy: "Ana's iPhone",
                                    audioInCloud: true, behindAnother: true)
        XCTAssertEqual(QueueReason.text(hold), L("Waiting for your call to end."))
        hold.call = false
        XCTAssertEqual(QueueReason.text(hold), L("Checking this recording's audio first."))
        hold.repairing = false
        XCTAssertEqual(QueueReason.text(hold), L("Waiting for the move to iCloud to finish."))
        hold.movingToICloud = false
        XCTAssertEqual(QueueReason.text(hold), L("%@ is transcribing this meeting.", "Ana's iPhone"))
        hold.claimedBy = nil
        XCTAssertEqual(QueueReason.text(hold), L("Waiting for the audio to arrive from iCloud."))
        hold.audioInCloud = false
        XCTAssertEqual(QueueReason.text(hold), L("Waiting for another meeting to finish."))
    }

    func testNothingHoldingItGivesNoReason() {
        XCTAssertNil(QueueReason.text(QueueReason.Hold()))
    }

    func testOnlyAMeetingWithSpeechIsOwedASummary() {
        XCTAssertTrue(SummaryBackfill.shouldMark(summarize: true, appleAvailable: false, words: 10))
        XCTAssertFalse(SummaryBackfill.shouldMark(summarize: true, appleAvailable: true, words: 10))
        XCTAssertFalse(SummaryBackfill.shouldMark(summarize: false, appleAvailable: false, words: 10))
        XCTAssertFalse(SummaryBackfill.shouldMark(summarize: true, appleAvailable: false, words: 0))
    }

    func testASummaryOwedStaysThroughStorageAndOldMeetingsLackIt() throws {
        var m = Meeting(id: "t", startedAt: Date(timeIntervalSince1970: 0), endedAt: nil, duration: nil, app: nil,
                        status: .done, error: nil)
        XCTAssertNil(try JSONDecoder.roundTrip(m).summaryPending)
        m.summaryPending = true
        XCTAssertEqual(try JSONDecoder.roundTrip(m).summaryPending, true)
    }

    func testAMutedMicrophoneIsNoticedButAQuietRoomIsNot() {
        XCTAssertTrue(Recorder.micIsSilent(micPeak: 0, systemPeak: 0.4, elapsed: 31))
        XCTAssertFalse(Recorder.micIsSilent(micPeak: 0, systemPeak: 0.4, elapsed: 29), "too early to say")
        XCTAssertFalse(Recorder.micIsSilent(micPeak: 0.02, systemPeak: 0.4, elapsed: 60), "room noise is not silence")
        XCTAssertFalse(Recorder.micIsSilent(micPeak: 0, systemPeak: 0, elapsed: 60), "nothing is happening yet")
    }

    func testATrialHearsTheMicrophoneAndTheMacAtDifferentLevels() {
        XCTAssertEqual(TrialResult(peakMic: 0.05, peakMac: 0), TrialResult(heardMic: true, heardMac: false))
        XCTAssertFalse(TrialResult(peakMic: 0.049, peakMac: 0.4).heardMic)
        XCTAssertEqual(TrialResult(peakMic: 0, peakMac: 0.01), TrialResult(heardMic: false, heardMac: true))
        XCTAssertFalse(TrialResult(peakMic: 1, peakMac: 0.009).heardMac)
        XCTAssertEqual(TrialResult(peakMic: 0.05, peakMac: 0.01), TrialResult(heardMic: true, heardMac: true))
    }

    func testAMicrophoneThatSpeaksAgainClearsTheSilentWarning() {
        XCTAssertTrue(Recorder.clearMicWarning(micPeak: 0.01, warned: true))
        XCTAssertFalse(Recorder.clearMicWarning(micPeak: 0.009, warned: true), "still under the silence line")
        XCTAssertFalse(Recorder.clearMicWarning(micPeak: 1, warned: false), "nothing was raised")
        XCTAssertTrue(Recorder.warningIsRetry(L("No microphone — retrying…")))
        XCTAssertTrue(Recorder.warningIsRetry(L("Reconnecting system audio…")))
        XCTAssertFalse(Recorder.warningIsRetry(L("Ata can't save this recording — the disk may be full. Free up space now.")))
        XCTAssertFalse(Recorder.warningIsRetry(L("Ata can't hear your microphone — check it isn't muted")))
    }
}

private extension JSONDecoder {
    static func roundTrip(_ m: Meeting) throws -> Meeting {
        try JSONDecoder().decode(Meeting.self, from: JSONEncoder().encode(m))
    }
}

/// The script runs for real, against folders standing in for the app.
final class UpdateRollbackTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func run(_ script: String) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        try p.run()
        p.waitUntilExit()
    }

    func testABuildThatDoesNotStartIsReplacedByTheOldOne() throws {
        let root = try folder()
        let app = root.appendingPathComponent("It's Ata.app"), backup = root.appendingPathComponent("old.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try "new".write(to: app.appendingPathComponent("v"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        try "old".write(to: backup.appendingPathComponent("v"), atomically: true, encoding: .utf8)

        // `open` that does nothing: the new copy never runs.
        try run(Updater.relaunchScript(app: app.path, backup: backup.path, open: "/usr/bin/true", settle: 0))

        XCTAssertEqual(try String(contentsOf: app.appendingPathComponent("v"), encoding: .utf8), "old")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    func testABuildThatRunsDropsTheBackup() throws {
        let root = try folder()
        let app = root.appendingPathComponent("Ata.app"), backup = root.appendingPathComponent("old.app")
        let binary = app.appendingPathComponent("Contents/MacOS/Ata")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: binary.path)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)

        let running = Process()
        running.executableURL = binary
        running.arguments = ["5"]
        try running.run()
        defer { running.terminate() }

        try run(Updater.relaunchScript(app: app.path, backup: backup.path, open: "/usr/bin/true", settle: 0))

        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: binary.path))
    }

    /// An installed new version and the old one set aside, both with a "v" file.
    private func update(in root: URL, binary source: String) throws -> (app: URL, backup: URL, binary: URL) {
        let fm = FileManager.default
        let app = root.appendingPathComponent("Ata.app"), backup = root.appendingPathComponent("old.app")
        let binary = app.appendingPathComponent("Contents/MacOS/Ata")
        try fm.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(atPath: source, toPath: binary.path)
        try "new".write(to: app.appendingPathComponent("v"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        try "old".write(to: backup.appendingPathComponent("v"), atomically: true, encoding: .utf8)
        return (app, backup, binary)
    }

    /// Stands in for /usr/bin/open: runs `body` instead of opening the app.
    private func opener(in root: URL, _ body: String) throws -> URL {
        let url = root.appendingPathComponent("open.sh")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// An agent's `--mcp` child from before the update has the app's path too.
    func testALeftoverMCPProcessDoesNotVouchForACrashedVersion() throws {
        let root = try folder()
        let (app, backup, binary) = try update(in: root, binary: "/bin/bash")

        let agent = Process()
        agent.executableURL = binary
        agent.arguments = ["-c", "/bin/sleep 20; true", "--mcp"]
        try agent.run()
        defer { agent.terminate() }

        try run(Updater.relaunchScript(app: app.path, backup: backup.path, open: "/usr/bin/true", settle: 0))

        XCTAssertTrue(agent.isRunning)
        XCTAssertEqual(try String(contentsOf: app.appendingPathComponent("v"), encoding: .utf8), "old")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    /// Quit within the settling time: the new version ran, so it stays, and Ata stays closed.
    @MainActor
    func testAVersionThePersonQuitIsKept() throws {
        let root = try folder()
        let (app, backup, _) = try update(in: root, binary: "/bin/sleep")
        let trial = root.appendingPathComponent("support/update-trial")
        let opened = root.appendingPathComponent("opened")
        let open = try opener(in: root, "echo x >> '\(opened.path)'")

        let script = Process()
        script.executableURL = URL(fileURLWithPath: "/bin/sh")
        script.arguments = ["-c", Updater.relaunchScript(app: app.path, backup: backup.path, open: open.path,
                                                         settle: 3, trial: trial)]
        try script.run()
        let deadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: opened.path), Date() < deadline { usleep(50_000) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: trial.path), "left before the new copy opens")
        // What applicationWillTerminate does in the new copy.
        UpdateTrial.quitCleanly(trial)
        script.waitUntilExit()

        XCTAssertEqual(try String(contentsOf: app.appendingPathComponent("v"), encoding: .utf8), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
        XCTAssertEqual(try String(contentsOf: opened, encoding: .utf8), "x\n", "not opened a second time")
    }

    /// The same, but it went down without quitting.
    func testAVersionThatCrashedIsReplaced() throws {
        let root = try folder()
        let (app, backup, _) = try update(in: root, binary: "/bin/sleep")
        let trial = root.appendingPathComponent("support/update-trial")

        try run(Updater.relaunchScript(app: app.path, backup: backup.path, open: "/usr/bin/true", settle: 0,
                                       trial: trial))

        XCTAssertEqual(try String(contentsOf: app.appendingPathComponent("v"), encoding: .utf8), "old")
        XCTAssertFalse(FileManager.default.fileExists(atPath: trial.path), "nothing left behind")
    }

    /// The old copy quits to make room for the new one: that is not the new one quitting.
    @MainActor
    func testTheOldCopyQuittingDoesNotCountAsTheNewOneQuitting() throws {
        let file = try folder().appendingPathComponent("update-trial")
        try Data().write(to: file)
        UpdateTrial.handingOver = true
        defer { UpdateTrial.handingOver = false }
        UpdateTrial.quitCleanly(file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }
}
