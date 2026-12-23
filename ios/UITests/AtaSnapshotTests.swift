import XCTest

/// Screenshots of the iPhone app in light and dark, for reviewing the UI without
/// a device. Run by ios/snapshots.sh, locally or in CI.
///
/// Every screen is a fresh launch with `-AtaSnapshots <screen>` (see
/// Sources/AtaiOS/PhoneSnapshots.swift) and its own copy of the fixtures, so no
/// screen depends on what another one did. The fixtures folder, with
/// `meetings/` and `support/` from scripts/lib/make-fixtures.py, comes from
/// `ATA_FIXTURES`; PNGs are written to `ATA_SNAPSHOT_DIR` when it is set, and
/// are attached to the result bundle either way. (xcodebuild hands both over
/// from `TEST_RUNNER_ATA_FIXTURES` and `TEST_RUNNER_ATA_SNAPSHOT_DIR`.)
final class AtaSnapshotTests: XCTestCase {
    /// The same names as `Snapshots.Screen` in the app.
    private static let screens = [
        "record-idle", "record-recording", "record-first-run", "record-transcribing", "meetings", "meeting-notes", "meeting-transcript",
        "people", "insights", "settings", "onboarding", "onboarding-usecase", "onboarding-permissions",
        "onboarding-try", "onboarding-connect", "onboarding-pro",
        // The screens people pay on and the one that explains iCloud: reviewed like the rest.
        "paywall", "paywall-limit", "paywall-monthly", "icloud-help",
        // Empty states, each at the XXL text size.
        "meetings-empty-xxl", "insights-empty-xxl", "people-off-xxl",
    ]

    /// `ATA_SNAPSHOT_LANG`: "en" (the default) or "pt".
    private static let language = ProcessInfo.processInfo.environment["ATA_SNAPSHOT_LANG"].flatMap { $0.isEmpty ? nil : $0 } ?? "en"

    /// `ATA_SNAPSHOT_SCREENS`: some of the names above, separated by commas. All of them when unset.
    private static let chosen: [String] = {
        let names = (ProcessInfo.processInfo.environment["ATA_SNAPSHOT_SCREENS"] ?? "").split(separator: ",").map(String.init)
        return names.isEmpty ? screens : names
    }()

    /// The app's own words in that language, so a screen is recognised by what it shows.
    private static let words: [String: String] = {
        let table = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/\(language).lproj/Localizable.strings")
        return NSDictionary(contentsOf: table) as? [String: String] ?? [:]
    }()

    private func w(_ key: String) -> String { Self.words[key] ?? key }

    override func setUpWithError() throws {
        // One screen that doesn't come up must not cost the rest of the set.
        continueAfterFailure = true
    }

    @MainActor
    func testLightScreens() throws {
        try photograph(appearance: "light")
    }

    @MainActor
    func testDarkScreens() throws {
        try photograph(appearance: "dark")
    }

    @MainActor
    private func photograph(appearance: String) throws {
        let env = ProcessInfo.processInfo.environment
        let fixtures = try XCTUnwrap(env["ATA_FIXTURES"].flatMap { $0.isEmpty ? nil : $0 },
                                     "Set TEST_RUNNER_ATA_FIXTURES to the folder ios/snapshots.sh makes")
        let output = env["ATA_SNAPSHOT_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        if let output {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        }

        for screen in Self.chosen {
            let name = "iphone-\(screen)-\(appearance)"
            let folder = try freshCopy(of: URL(fileURLWithPath: fixtures, isDirectory: true), named: name)
            if screen == "record-first-run" {
                // A first run has no meetings: an empty folder in place of the fixtures.
                let meetings = folder.appendingPathComponent("meetings", isDirectory: true)
                try FileManager.default.removeItem(at: meetings)
                try FileManager.default.createDirectory(at: meetings, withIntermediateDirectories: true)
            }

            let app = XCUIApplication()
            var arguments = [
                "-AtaSnapshots", screen,
                "-AtaSnapshotAppearance", appearance,
                // Argument-domain preferences: they win over anything stored, for this launch only.
                "-AppleLanguages", "(\(Self.language))", "-AppleLocale", Self.language == "pt" ? "pt_PT" : "en_US",
                "-myName", "Alex", "-language", "auto", "-onboarded", "YES",
                "-keepAudio", "YES", "-recogniseVoices", screen.hasPrefix("people-off") ? "NO" : "YES",
                "-summarize", "YES",
            ]
            if screen.hasSuffix("-xxl") {
                arguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"]
            }
            app.launchArguments = arguments
            app.launchEnvironment = [
                "ATA_MEETINGS_DIR": folder.appendingPathComponent("meetings").path,
                "ATA_SUPPORT_DIR": folder.appendingPathComponent("support").path,
            ]
            app.launch()

            if !ready(screen, in: app).waitForExistence(timeout: 30) {
                XCTFail("\(name): the screen did not come up")
            }
            if screen == "meeting-transcript" {
                let tab = app.segmentedControls.buttons[w("Transcript")]
                if tab.waitForExistence(timeout: 10) {
                    tab.tap()
                } else {
                    XCTFail("\(name): no Transcript tab")
                }
            }
            // Let the tab switch and the first layout pass settle.
            Thread.sleep(forTimeInterval: 1.5)

            let shot = XCUIScreen.main.screenshot()
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            if let output {
                do {
                    try shot.pngRepresentation.write(to: output.appendingPathComponent("\(name).png"))
                } catch {
                    XCTFail("\(name): \(error.localizedDescription)")
                }
            }
            app.terminate()
        }
    }

    /// Something only that screen has, so a launch that went elsewhere fails.
    @MainActor
    private func ready(_ screen: String, in app: XCUIApplication) -> XCUIElement {
        switch screen {
        case "record-idle": return app.buttons[w("Record a conversation")]
        case "record-recording": return app.buttons[w("Stop recording")]
        case "record-first-run": return app.descendants(matching: .any)["record-first-run"]
        case "record-transcribing": return app.descendants(matching: .any)["record-transcribing"]
        case "meetings": return app.navigationBars[w("Meetings")]
        // Not any segmented control: Record has one too.
        case "meeting-notes", "meeting-transcript": return app.segmentedControls.buttons[w("Transcript")]
        case "people": return app.navigationBars[w("People")]
        case "insights": return app.navigationBars[w("Insights")]
        case "settings": return app.navigationBars[w("Settings")]
        case "onboarding": return app.staticTexts[w("Every meeting, remembered.")]
        case "onboarding-usecase": return app.staticTexts[w("What will you record most?")]
        case "onboarding-permissions": return app.staticTexts[w("Let Ata hear the room")]
        case "onboarding-try": return app.staticTexts[w("Try it: say a sentence")]
        case "onboarding-connect": return app.staticTexts[w("Connect your AI")]
        case "onboarding-pro": return app.staticTexts[w("You're set")]
        case "paywall", "paywall-monthly": return app.staticTexts[w("Every meeting, written up.")]
        case "paywall-limit": return app.staticTexts[w("This month's free minutes are used.")]
        case "meetings-empty-xxl": return app.buttons[w("Record your first meeting")]
        case "insights-empty-xxl":
            // The empty card is one VoiceOver element, so the title is part of its label.
            return app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", w("No meetings yet"))).firstMatch
        case "people-off-xxl": return app.buttons[w("Turn on voice recognition")]
        default: return app.windows.firstMatch
        }
    }

    /// A copy of the fixtures for one launch, next to the originals: on a
    /// simulator the app reads the Mac's file system directly.
    private func freshCopy(of fixtures: URL, named name: String) throws -> URL {
        let fm = FileManager.default
        let runs = fixtures.deletingLastPathComponent().appendingPathComponent("runs", isDirectory: true)
        let folder = runs.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: runs, withIntermediateDirectories: true)
        if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
        try fm.copyItem(at: fixtures, to: folder)
        return folder
    }
}
