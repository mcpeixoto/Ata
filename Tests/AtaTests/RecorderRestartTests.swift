@testable import Ata
import XCTest

/// What a capture that stopped does next. The decisions only: no microphone,
/// no tap, no permission prompt.
final class RecorderRestartTests: XCTestCase {
    func testARevokedPermissionStopsRetrying() {
        XCTAssertEqual(Recorder.afterSystemFailure(RecorderError.systemAudioDenied, attempt: 1), .giveUp)
        XCTAssertEqual(Recorder.afterSystemFailure(RecorderError.systemAudioDenied, attempt: 40), .giveUp)
    }

    func testOtherFailuresRetryWithADelayCappedAtTenSeconds() {
        let error = RecorderError.systemAudio("create tap failed")
        XCTAssertEqual(Recorder.afterSystemFailure(error, attempt: 1), .retry(after: 1))
        XCTAssertEqual(Recorder.afterSystemFailure(error, attempt: 4), .retry(after: 4))
        XCTAssertEqual(Recorder.afterSystemFailure(error, attempt: 500), .retry(after: 10))
        XCTAssertEqual(Recorder.afterSystemFailure(CocoaError(.fileReadUnknown), attempt: 2), .retry(after: 2))
    }

    func testASupersededMicRetryDoesNothing() {
        XCTAssertTrue(Recorder.retryIsCurrent(token: 2, latest: 2, running: true))
        XCTAssertFalse(Recorder.retryIsCurrent(token: 1, latest: 2, running: true))
    }

    func testARetryThatFiresAfterStopDoesNothing() {
        XCTAssertFalse(Recorder.retryIsCurrent(token: 2, latest: 2, running: false))
        // Stopped, then a new recording started before the delay was over.
        XCTAssertFalse(Recorder.retryIsCurrent(token: 2, latest: 3, running: true))
    }

    func testTheLostAccessWarningIsNotShownAsARetry() {
        XCTAssertFalse(Recorder.warningIsRetry(Recorder.systemLostWarning))
    }
}
