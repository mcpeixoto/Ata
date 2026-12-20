import XCTest
@testable import Ata

/// Refusing Mac audio used to mean Ata could not record a meeting at all, and the
/// welcome window opened in the middle of the call. Now the microphone goes alone.
final class RecordingStartTests: XCTestCase {
    func testMacAudioIsRecordedWhenItIsAllowed() {
        XCTAssertTrue(RecordingStart.capturesMac(missing: false, restartPending: false))
    }

    func testRefusedMacAudioRecordsTheMicrophoneAlone() {
        XCTAssertFalse(RecordingStart.capturesMac(missing: true, restartPending: false))
    }

    func testAGrantWaitingForItsRestartRecordsTheMicrophoneAlone() {
        // The tap would only record silence until Ata restarts.
        XCTAssertFalse(RecordingStart.capturesMac(missing: false, restartPending: true))
    }

    func testTheWarningSaysWhatIsRecordedAndWhatToDo() {
        let warning = RecordingStart.micOnlyWarning
        XCTAssertTrue(warning.contains("microphone"))
        XCTAssertTrue(warning.contains("Settings"))
        XCTAssertFalse(Recorder.warningIsRetry(warning))
    }
}
