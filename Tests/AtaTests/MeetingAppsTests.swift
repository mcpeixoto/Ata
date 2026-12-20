@testable import Ata
import XCTest

/// Any app on the microphone used to count as a meeting, so a dictation tool or
/// a voice chat with an assistant raised the "Record this meeting?" banner.
final class MeetingAppsTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func ignored(_ bundle: String) -> Bool {
        CoreAudioProbe.isIgnored(bundle, user: Set(MeetingApps.userIgnored(defaults).keys))
    }

    func testAssistantsAndDictationAreNotMeetings() {
        for bundle in ["com.openai.codex", "com.openai.chat", "com.anthropic.claudefordesktop",
                       "com.loom.desktop.native", "com.obsproject.obs-studio", "com.superduper.superwhisper"] {
            XCTAssertTrue(ignored(bundle), bundle)
        }
    }

    func testMeetingAppsStillCount() {
        for bundle in ["us.zoom.xos", "com.google.Chrome.helper", "com.tinyspeck.slackmacgap",
                       "com.apple.FaceTime", "com.apple.WebKit.GPU", "com.openai.atlas", ""] {
            XCTAssertFalse(ignored(bundle), bundle)
        }
    }

    func testAnAppTheUserIgnoredIsNotAMeeting() {
        XCTAssertFalse(ignored("com.example.radio"))
        MeetingApps.ignore(bundle: "com.example.radio", name: "Radio", in: defaults)
        XCTAssertTrue(ignored("com.example.radio"))
        XCTAssertEqual(MeetingApps.userIgnored(defaults), ["com.example.radio": "Radio"])
        XCTAssertFalse(ignored("com.example.radiology"), "another app, not a process of the ignored one")
    }

    func testAProcessWithoutABundleIsNeverIgnored() {
        MeetingApps.ignore(bundle: "", name: "Meeting", in: defaults)
        XCTAssertTrue(MeetingApps.userIgnored(defaults).isEmpty)
    }

    func testRestoringBringsItBack() {
        MeetingApps.ignore(bundle: "com.example.radio", name: "Radio", in: defaults)
        MeetingApps.ignore(bundle: "com.example.other", name: "Other", in: defaults)
        MeetingApps.restore(bundle: "com.example.radio", in: defaults)
        XCTAssertFalse(ignored("com.example.radio"))
        XCTAssertTrue(ignored("com.example.other"))
    }

    func testMatchingIgnoresCaseAndHelpers() {
        XCTAssertTrue(ignored("com.goodsnooze.MacWhisper"))
        XCTAssertTrue(ignored("com.anthropic.claudefordesktop.helper"))
        XCTAssertTrue(ignored("com.openai.chat-helper"))

        // Electron apps switch helpers between calls; saying no to one is saying no to the app.
        MeetingApps.ignore(bundle: "com.hnc.Discord.helper.Renderer", name: "Discord", in: defaults)
        XCTAssertTrue(ignored("com.hnc.Discord.helper"))
        XCTAssertTrue(ignored("com.hnc.discord"))
    }

    func testNeverIsOfferedOnlyWithABundleAndBelowTheLimit() {
        XCTAssertTrue(Notifier.detectedNotice(app: "Radio", atLimit: false, bundle: "com.example.radio").offersNever)
        XCTAssertFalse(Notifier.detectedNotice(app: "Radio", atLimit: false).offersNever)
        let limited = Notifier.detectedNotice(app: "Radio", atLimit: true, bundle: "com.example.radio")
        XCTAssertFalse(limited.offersNever)
        XCTAssertFalse(limited.offersRecord)
    }
}
