@testable import Ata
import AVFoundation
import XCTest

/// Review findings on capture and detection before 4.2.1. Decisions only where
/// the real thing needs a tap, a permission prompt or a meeting on the microphone.
final class CaptureTuningTests: XCTestCase {
    // MARK: System audio after access was taken away

    func testARestartAfterLosingAccessDoesNotClearIt() {
        // The tap starts, the status reads authorized, and nothing arrives.
        XCTAssertTrue(Recorder.gaveUpAfterRestart(wasGivenUp: true))
        XCTAssertFalse(Recorder.gaveUpAfterRestart(wasGivenUp: false))
    }

    // MARK: A restart that finishes after stop

    private final class FakeTap {}

    func testATapStartedAfterStopIsStoppedAndNotKept() {
        let late = FakeTap()
        let plan = Recorder.settle(new: late, current: false, existing: nil)
        XCTAssertNil(plan.install)
        XCTAssertEqual(plan.stop.count, 1)
        XCTAssertTrue(plan.stop.first === late)
    }

    func testAStaleRestartLeavesTheNextRecordingsTapAlone() {
        let next = FakeTap(), late = FakeTap()
        let plan = Recorder.settle(new: late, current: false, existing: next)
        XCTAssertTrue(plan.install === next)
        XCTAssertEqual(plan.stop.map(ObjectIdentifier.init), [ObjectIdentifier(late)])
    }

    func testInstallingATapStopsTheOneItReplaces() {
        let old = FakeTap(), new = FakeTap()
        let plan = Recorder.settle(new: new, current: true, existing: old)
        XCTAssertTrue(plan.install === new)
        XCTAssertEqual(plan.stop.map(ObjectIdentifier.init), [ObjectIdentifier(old)])
        let again = Recorder.settle(new: new, current: true, existing: new)
        XCTAssertTrue(again.install === new)
        XCTAssertTrue(again.stop.isEmpty)
    }

    // MARK: Helpers and "Never"

    func testOnlyAWholeHelperComponentIsCut() {
        XCTAssertEqual(MeetingApps.owner(of: "com.helpermedia.app"), "com.helpermedia.app")
        XCTAssertEqual(MeetingApps.owner(of: "com.hnc.Discord.helper.Renderer"), "com.hnc.Discord")
        XCTAssertEqual(MeetingApps.owner(of: "com.example.app.Helper"), "com.example.app")
        XCTAssertEqual(MeetingApps.owner(of: "com.example.app.helper-gpu"), "com.example.app")
        XCTAssertEqual(MeetingApps.owner(of: "com.example.app.helper (Renderer)"), "com.example.app")
        XCTAssertEqual(MeetingApps.owner(of: "com.example.helpers.app.helper"), "com.example.helpers.app")
    }

    func testIgnoringAnAppNamedHelperSomethingIgnoresOnlyThatApp() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        MeetingApps.ignore(bundle: "com.helpermedia.app", name: "Helper Media", in: defaults)
        let user = Set(MeetingApps.userIgnored(defaults).keys)
        XCTAssertEqual(user, ["com.helpermedia.app"])
        XCTAssertTrue(CoreAudioProbe.isIgnored("com.helpermedia.app", user: user))
        XCTAssertFalse(CoreAudioProbe.isIgnored("com.tinyspeck.slackmacgap", user: user))
    }

    func testAKeyTooShortToNameOneAppIsNotStored() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        MeetingApps.ignore(bundle: "com.helper", name: "?", in: defaults)
        MeetingApps.ignore(bundle: "com.example", name: "?", in: defaults)
        XCTAssertTrue(MeetingApps.userIgnored(defaults).isEmpty)
    }

    func testNeverOnAStaleBannerKeepsTheCurrentMeeting() {
        XCTAssertFalse(MeetingApps.forgetsDetection(ignored: "com.example.radio", activeBundle: "us.zoom.xos",
                                                    recording: false))
        XCTAssertFalse(MeetingApps.forgetsDetection(ignored: "com.example.radio", activeBundle: nil, recording: false))
        XCTAssertFalse(MeetingApps.forgetsDetection(ignored: "us.zoom.xos", activeBundle: "us.zoom.xos",
                                                    recording: true), "the recording keeps its auto-stop")
        XCTAssertTrue(MeetingApps.forgetsDetection(ignored: "us.zoom.xos", activeBundle: "us.zoom.xos",
                                                   recording: false))
    }

    // MARK: Meter with the voice off channel 0

    func testTheMeterHearsAVoiceOnTheThirdCapsule() throws {
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 3))
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false,
                                   channelLayout: layout)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096))
        buffer.frameLength = 4_096
        let data = try XCTUnwrap(buffer.floatChannelData)
        for c in 0..<3 {
            for i in 0..<4_096 { data[c][i] = c == 2 ? sin(2 * .pi * 440 * Float(i) / 48_000) * 0.5 : 0 }
        }
        XCTAssertGreaterThan(WavWriter.meterLevel(buffer), 0.5)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let writer = try WavWriter(url: dir.appendingPathComponent("mic.wav"), startHostSeconds: 0)
        writer.append(buffer, hostSeconds: nil)
        writer.close()
        XCTAssertGreaterThanOrEqual(writer.peakLevel, 0.05, "would raise \"can't hear your microphone\"")
    }
}
