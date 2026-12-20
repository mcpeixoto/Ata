@testable import Ata
import XCTest

final class OnboardingStepTests: XCTestCase {
    private func shown(_ persisted: Int?, onboarded: Bool = false, mic: Bool = true,
                       missing: Bool = false) -> OnboardingStep {
        OnboardingStep.shown(persisted: persisted, onboarded: onboarded, mic: mic, systemAudioMissing: missing)
    }

    func testAFirstRunStartsAtTheWelcome() {
        XCTAssertEqual(shown(nil, mic: false, missing: true), .welcome)
        XCTAssertEqual(shown(0, mic: false, missing: true), .welcome, "not past the welcome yet")
    }

    /// The Mac audio grant restarts Ata. It must come back to the permissions
    /// step, now with ticks, not jump ahead to what is no longer missing.
    func testTheRestartAfterTheAudioGrantLandsOnPermissions() {
        XCTAssertEqual(shown(OnboardingStep.permissions.rawValue), .permissions)
    }

    func testTheShownStepIsTheFurtherOfStoredAndFirstUnmet() {
        XCTAssertEqual(OnboardingStep.firstUnmet(persisted: nil, mic: true, systemAudioMissing: false), .welcome)
        XCTAssertEqual(OnboardingStep.firstUnmet(persisted: 1, mic: false, systemAudioMissing: false), .permissions)
        XCTAssertEqual(OnboardingStep.firstUnmet(persisted: 1, mic: true, systemAudioMissing: true), .permissions)
        XCTAssertNil(OnboardingStep.firstUnmet(persisted: 1, mic: true, systemAudioMissing: false))
        XCTAssertEqual(shown(OnboardingStep.tryIt.rawValue), .tryIt, "a later step is kept")
        // Continued without Mac audio: Mac audio is still missing, but the step reached wins.
        XCTAssertEqual(shown(OnboardingStep.tryIt.rawValue, missing: true), .tryIt)
        XCTAssertEqual(shown(OnboardingStep.connect.rawValue, missing: true), .connect)
    }

    func testThereIsNothingToTryWithoutAMicrophone() {
        XCTAssertEqual(OnboardingStep.permissions.next(mic: true), .tryIt)
        XCTAssertEqual(OnboardingStep.permissions.next(mic: false), .connect)
        XCTAssertEqual(OnboardingStep.connect.previous(mic: true), .tryIt)
        XCTAssertEqual(OnboardingStep.connect.previous(mic: false), .permissions)
        XCTAssertEqual(shown(OnboardingStep.tryIt.rawValue, mic: false), .permissions, "taken away since")
    }

    func testTheEndsOfTheSequence() {
        XCTAssertNil(OnboardingStep.welcome.previous(mic: true))
        XCTAssertNil(OnboardingStep.connect.next(mic: true))
        XCTAssertEqual(OnboardingStep.allCases, [.welcome, .permissions, .tryIt, .connect])
        XCTAssertEqual(shown(99), .connect, "a step from a newer build lands on the last one")
    }

    /// "Fix…" reopens a finished setup at what is missing, and someone who
    /// finished never sees the welcome again unless they ask for it.
    func testAReopenedSetupGoesToWhatIsMissing() {
        XCTAssertEqual(shown(nil, onboarded: true, mic: false), .permissions)
        XCTAssertEqual(shown(OnboardingStep.connect.rawValue, onboarded: true, missing: true), .permissions)
        XCTAssertEqual(shown(nil, onboarded: true), .connect)
        XCTAssertEqual(shown(OnboardingStep.tryIt.rawValue, onboarded: true), .connect)
    }

    func testStoredValuesNeverChange() {
        // Pref.onboardingStep and the funnel store these numbers.
        XCTAssertEqual(OnboardingStep.allCases.map(\.rawValue), [0, 1, 2, 3])
    }

    // MARK: When the window opens by itself

    private func opens(onboarded: Bool = false, resumes: Bool = false, quiet: Bool = false,
                       loginItem: Bool = false) -> Bool {
        LaunchWindow.showsSetup(onboarded: onboarded, resumes: resumes,
                                arguments: quiet ? ["Ata", LaunchWindow.quietArgument] : ["Ata"],
                                loginItemEvent: loginItem, loginItemOn: loginItem, uptime: 10_000)
    }

    func testAnUnfinishedSetupOpensAgainWhenAtaIsOpened() {
        XCTAssertTrue(opens())
        XCTAssertFalse(opens(onboarded: true))
        XCTAssertFalse(opens(loginItem: true), "at login it stays a banner in the menu")
    }

    /// The restart for Mac audio is quiet. The window comes back only if it was there.
    func testTheWindowComesBackAfterTheRestartItAskedFor() {
        XCTAssertTrue(opens(resumes: true, quiet: true))
        XCTAssertTrue(opens(onboarded: true, resumes: true, quiet: true), "also while reviewing a finished setup")
        XCTAssertFalse(opens(quiet: true), "closed before the restart, so it stays closed")
    }
}
