import XCTest

/// Welcome, what you record, the microphone, a sentence, your AI, then Pro.
/// Snapshot launches never show the system permission prompt, so this does not
/// tap those buttons. `-AtaOnboardingMicGranted` walks the try-it step, which
/// a launch without the microphone would skip. `-AtaOnboardingAccount` stands in
/// for a build with an Ata account; without one, connecting an AI is skipped.
final class OnboardingFlowUITests: XCTestCase {
    @MainActor
    func testWalksFiveStepsAndFinishesWithoutAnAccount() throws {
        let app = launch(account: false)
        walkToTryIt(app)
        tap("onboarding-next", in: app)
        finish(app)
    }

    @MainActor
    func testWalksSixStepsAndFinishesWithAnAccount() throws {
        let app = launch(account: true)
        XCTAssertTrue(app.staticTexts["Ask your AI about any of them."].exists)
        walkToTryIt(app)
        tap("onboarding-next", in: app)

        XCTAssertTrue(app.staticTexts["Connect your AI"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["onboarding-connect-skip"].waitForExistence(timeout: 10))
        tap("onboarding-next", in: app)
        finish(app)
    }

    @MainActor
    private func launch(account: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-AtaSnapshots", "onboarding",
            "-AtaOnboardingMicGranted",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-onboarded", "YES",
        ] + (account ? ["-AtaOnboardingAccount"] : [])
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ata-onboarding-flow-\(UUID().uuidString)", isDirectory: true)
        app.launchEnvironment = [
            "ATA_MEETINGS_DIR": folder.appendingPathComponent("meetings").path,
            "ATA_SUPPORT_DIR": folder.appendingPathComponent("support").path,
        ]
        app.launch()
        XCTAssertTrue(app.staticTexts["Every meeting, remembered."].waitForExistence(timeout: 30),
                      "the onboarding did not come up")
        return app
    }

    @MainActor
    private func walkToTryIt(_ app: XCUIApplication) {
        tap("onboarding-next", in: app)

        XCTAssertTrue(app.staticTexts["What will you record most?"].waitForExistence(timeout: 10))
        tap("onboarding-usecase-work", in: app)

        XCTAssertTrue(app.staticTexts["Let Ata hear the room"].waitForExistence(timeout: 10))
        tap("onboarding-next", in: app)

        XCTAssertTrue(app.staticTexts["Try it: say a sentence"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["onboarding-record"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["onboarding-skip"].exists, "the try-it step has one way on")
    }

    @MainActor
    private func finish(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["You're set"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.switches["onboarding-share-usage"].waitForExistence(timeout: 10))
        let finish = app.buttons["onboarding-finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 10))
        finish.tap()

        let record = app.buttons["Record a conversation"]
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: record)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed,
                       "the sheet stayed up")
        app.terminate()
    }

    @MainActor
    private func tap(_ identifier: String, in app: XCUIApplication) {
        let button = app.buttons[identifier]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: button)
        XCTAssertEqual(XCTWaiter().wait(for: [hittable], timeout: 5), .completed)
        button.tap()
    }
}
