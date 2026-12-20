import XCTest

/// Screenshots of every state of Connect AI, light and dark, in English and Portuguese. One
/// launch each: the button in the bar goes to the next state (`ConnectAIGallery`). A state
/// longer than the screen gets a second shot of its end.
final class ConnectAISnapshotTests: XCTestCase {
    /// The same names as `ConnectAIState.Fixture` in the app.
    private static let states = ["signin", "code", "error", "choose", "syncing", "not-connected", "chatgpt",
                                 "other", "connected", "offline"]

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    @MainActor
    func testEnglish() throws { try photograph(language: "en", locale: "en_US") }

    @MainActor
    func testPortuguese() throws { try photograph(language: "pt", locale: "pt_PT") }

    @MainActor
    private func photograph(language: String, locale: String) throws {
        let env = ProcessInfo.processInfo.environment
        let fixtures = try XCTUnwrap(env["ATA_FIXTURES"].flatMap { $0.isEmpty ? nil : $0 },
                                     "Set TEST_RUNNER_ATA_FIXTURES to the folder ios/snapshots.sh makes")
        let output = env["ATA_SNAPSHOT_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        for appearance in ["light", "dark"] {
            let app = XCUIApplication()
            app.launchArguments = ["-AtaSnapshots", "connect-ai", "-AtaSnapshotAppearance", appearance,
                                   "-AppleLanguages", "(\(language))", "-AppleLocale", locale, "-onboarded", "YES"]
            app.launchEnvironment = ["ATA_MEETINGS_DIR": fixtures + "/meetings", "ATA_SUPPORT_DIR": fixtures + "/support"]
            app.launch()
            for state in Self.states {
                let name = "iphone-connect-ai-\(state)-\(appearance)-\(language)"
                let next = app.buttons["connect-ai-\(state)"]
                guard next.waitForExistence(timeout: 30) else {
                    XCTFail("\(name): the screen did not come up")
                    break
                }
                let top = try shoot(name, to: output)
                app.swipeUp()
                let end = XCUIScreen.main.screenshot().pngRepresentation
                if end != top { _ = try shoot(name + "-end", to: output) }
                next.tap()
            }
            app.terminate()
        }
    }

    @MainActor
    private func shoot(_ name: String, to output: URL?) throws -> Data {
        // Let the push, the swipe or the first layout settle.
        Thread.sleep(forTimeInterval: 0.8)
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let png = shot.pngRepresentation
        try output.map { try png.write(to: $0.appendingPathComponent("\(name).png")) }
        return png
    }
}
