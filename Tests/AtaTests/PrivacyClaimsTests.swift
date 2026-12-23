import XCTest
@testable import Ata

/// Copy that a user reads as a promise has to stay true: audio goes to the user's own
/// iCloud when sync is on, and ChatGPT takes custom connectors only on work plans.
final class PrivacyClaimsTests: XCTestCase {
    private func englishTable() throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Resources/en.lproj/Localizable.strings"), encoding: .utf8)
    }

    func testTheSignInPitchPromisesOnlyClaude() {
        XCTAssertTrue(AccountSignIn.detail.contains("Claude"))
        XCTAssertFalse(AccountSignIn.detail.contains("ChatGPT"))
    }

    func testNoStringSaysAudioStaysOnTheDevice() throws {
        let table = try englishTable().lowercased()
        for claim in ["audio stays on this", "audio never leaves", "stays on device"] {
            XCTAssertFalse(table.contains(claim), "\"\(claim)\" is false once iCloud sync is on")
        }
    }

    func testOnlyTheMacOnboardingDropsTheRepeatedTitle() {
        XCTAssertTrue(AccountSignIn.stepHasItsOwnTitle(.onboarding))
        XCTAssertFalse(AccountSignIn.stepHasItsOwnTitle(.settings))
        XCTAssertFalse(AccountSignIn.stepHasItsOwnTitle(.account))
    }
}
