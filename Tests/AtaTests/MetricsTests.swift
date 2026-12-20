@testable import Ata
import XCTest

/// The daily anonymous ping: what it carries, when, and that "off" means off.
final class MetricsTests: XCTestCase {
    private let suite = "ai.interactive.ata.tests.metrics"
    private var defaults: UserDefaults!

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: Pref.onboarded)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private let monday = Date(timeIntervalSince1970: 1_793_000_000)

    func testRecordingsAddUpUntilSent() {
        Metrics.recorded(seconds: 30 * 60, defaults: defaults)
        Metrics.recorded(seconds: 15 * 60, defaults: defaults)
        let due = Metrics.due(now: monday, defaults: defaults)
        XCTAssertEqual(due?.payload.meetings, 2)
        XCTAssertEqual(due?.payload.minutes, 45)

        // A recording that stops while the ping is in flight waits for tomorrow.
        Metrics.recorded(seconds: 60, defaults: defaults)
        Metrics.sent(due!, now: monday, defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: Pref.metricsPendingMeetings), 1)
        XCTAssertEqual(defaults.double(forKey: Pref.metricsPendingSeconds), 60)
    }

    func testOncePerUTCDay() {
        let due = Metrics.due(now: monday, defaults: defaults)!
        Metrics.sent(due, now: monday, defaults: defaults)
        XCTAssertNil(Metrics.due(now: monday.addingTimeInterval(3600), defaults: defaults))
        let tomorrow = Metrics.due(now: monday.addingTimeInterval(86_400), defaults: defaults)
        XCTAssertEqual(tomorrow?.payload.id, due.payload.id, "the same install keeps its id")
        XCTAssertEqual(tomorrow?.payload.meetings, 0, "an idle day still counts the install")
    }

    func testOffSendsNothingAndForgets() {
        Metrics.recorded(seconds: 600, defaults: defaults)
        _ = Metrics.due(now: monday, defaults: defaults)
        XCTAssertNotNil(defaults.string(forKey: Pref.metricsID))

        defaults.set(false, forKey: Pref.shareUsage)
        Metrics.recorded(seconds: 600, defaults: defaults)
        XCTAssertNil(Metrics.due(now: monday, defaults: defaults))
        XCTAssertNil(defaults.string(forKey: Pref.metricsID))
        XCTAssertEqual(defaults.integer(forKey: Pref.metricsPendingMeetings), 0)
        XCTAssertEqual(defaults.double(forKey: Pref.metricsPendingSeconds), 0)

        defaults.set(true, forKey: Pref.shareUsage)
        let again = Metrics.due(now: monday, defaults: defaults)
        XCTAssertEqual(again?.payload.meetings, 0, "nothing recorded while off is sent later")
    }

    func testNothingBeforeOnboarding() {
        defaults.set(false, forKey: Pref.onboarded)
        XCTAssertNil(Metrics.due(now: monday, defaults: defaults))
    }

    /// Setup counts from its first step, but nothing leaves until the answer.
    func testNothingBeforeTheChoice() {
        defaults.set(false, forKey: Pref.onboarded)
        Funnel.count(.onboardingStep(2), defaults: defaults)
        XCTAssertFalse(Metrics.hasChosen(defaults))
        XCTAssertNil(Metrics.due(now: monday, defaults: defaults))
        XCTAssertNil(defaults.string(forKey: Pref.metricsID), "not even an id is made")
    }

    func testPingsAfterChoiceBeforeOnboardingEnds() {
        defaults.set(false, forKey: Pref.onboarded)
        Funnel.count(.onboardingStep(2), defaults: defaults)
        Metrics.choose(true, defaults: defaults)
        XCTAssertEqual(Metrics.due(now: monday, defaults: defaults)?.payload.funnel, ["onboardingStep": 2])
    }

    func testChoosingNoForgets() {
        defaults.set(false, forKey: Pref.onboarded)
        Funnel.count(.onboardingStep(2), defaults: defaults)
        Metrics.recorded(seconds: 60, defaults: defaults)
        Metrics.choose(false, defaults: defaults)
        XCTAssertTrue(Metrics.hasChosen(defaults))
        XCTAssertNil(defaults.object(forKey: "funnel.onboardingStep"))
        XCTAssertNil(defaults.object(forKey: Pref.metricsPendingMeetings))
        XCTAssertNil(Metrics.due(now: monday, defaults: defaults))

        Metrics.choose(true, defaults: defaults)
        let due = Metrics.due(now: monday, defaults: defaults)
        XCTAssertNil(due?.payload.funnel, "what was counted before the no stays gone")
        XCTAssertEqual(due?.payload.meetings, 0)
    }

    func testOldInstallCountsAsChosen() {
        XCTAssertNil(defaults.object(forKey: Pref.usageChoiceMade))
        XCTAssertNotNil(Metrics.due(now: monday, defaults: defaults))
        Metrics.settleEarlierChoice(defaults: defaults)
        XCTAssertTrue(defaults.bool(forKey: Pref.usageChoiceMade))
        XCTAssertNotNil(Metrics.due(now: monday, defaults: defaults))
    }

    /// Closing the Mac's setup window marks it done. That is not an answer.
    func testClosingSetupBeforeTheQuestionIsNotAChoice() {
        defaults.set(false, forKey: Pref.onboarded)
        Metrics.settleEarlierChoice(defaults: defaults)
        defaults.set(true, forKey: Pref.onboarded)
        XCTAssertNil(Metrics.due(now: monday, defaults: defaults))
        Metrics.settleEarlierChoice(defaults: defaults)
        XCTAssertNil(Metrics.due(now: monday, defaults: defaults), "the next launch does not turn it into one")
    }

    /// Updated in the middle of setup: only someone past the question has answered it.
    func testUpdateDuringSetupKeepsAnAnswerAlreadyGiven() {
        #if os(macOS)
        XCTAssertEqual(OnboardingStep.you.rawValue, 3, "settleEarlierChoice compares with this")
        #endif
        defaults.set(false, forKey: Pref.onboarded)
        defaults.set(3, forKey: Pref.onboardingStep)
        Metrics.settleEarlierChoice(defaults: defaults)
        XCTAssertFalse(Metrics.hasChosen(defaults))

        defaults.removeObject(forKey: Pref.usageChoiceMade)
        defaults.set(4, forKey: Pref.onboardingStep)
        Metrics.settleEarlierChoice(defaults: defaults)
        XCTAssertTrue(Metrics.hasChosen(defaults))
    }

    /// A no while a ping is in flight: the reply must not write anything back.
    func testSwitchingOffDuringASendStaysForgotten() {
        let due = Metrics.due(now: monday, defaults: defaults)!
        Metrics.choose(false, defaults: defaults)
        Metrics.sent(due, now: monday, defaults: defaults)
        XCTAssertNil(defaults.object(forKey: Pref.metricsLastSent))
        XCTAssertNil(defaults.object(forKey: Pref.metricsPendingMeetings))
    }

    func testOwnIDNotTheDeviceID() {
        let id = Metrics.due(now: monday, defaults: defaults)!.payload.id
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertNotEqual(id, Device.id)
    }

    /// Anyone adding a field has to change this test, on purpose: the privacy
    /// page lists exactly these.
    func testPayloadCarriesExactlyTheseKeys() throws {
        let due = Metrics.due(now: monday, defaults: defaults)!
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(due.payload)) as! [String: Any]
        XCTAssertEqual(Set(json.keys),
                       ["id", "platform", "version", "build", "os", "locale", "meetings", "minutes"])
        XCTAssertEqual(json["platform"] as? String, "mac")
    }

    func testEndpoint() {
        let url = "https://example.workers.dev/v1/ping"
        XCTAssertNil(Metrics.endpoint(env: [:], plist: nil), "forks and tests send nothing")
        XCTAssertNil(Metrics.endpoint(env: [:], plist: ""))
        XCTAssertEqual(Metrics.endpoint(env: [:], plist: url)?.absoluteString, url)
        XCTAssertNil(Metrics.endpoint(env: ["ATA_MEETINGS_DIR": "/tmp/x"], plist: url), "scratch runs stay quiet")
        XCTAssertEqual(Metrics.endpoint(env: ["ATA_MEETINGS_DIR": "/tmp/x", "ATA_METRICS_URL": "http://localhost:8787/v1/ping"],
                                        plist: url)?.absoluteString, "http://localhost:8787/v1/ping")
    }

    func testLocaleIsLanguageAndRegionOnly() {
        XCTAssertEqual(Metrics.locale(Locale(identifier: "pt_PT@calendar=japanese;numbers=arab")), "pt-PT")
        XCTAssertEqual(Metrics.locale(Locale(identifier: "en")), "en")
    }

    func testDayIsUTC() {
        XCTAssertEqual(Metrics.day(Date(timeIntervalSince1970: 0)), "1970-01-01")
        XCTAssertEqual(Metrics.day(Date(timeIntervalSince1970: 86_399)), "1970-01-01")
        XCTAssertEqual(Metrics.day(Date(timeIntervalSince1970: 86_400)), "1970-01-02")
    }

    /// Sharing off is off: a counter that still moved would be sent after the switch came back.
    func testOffCountsNoFunnel() {
        defaults.set(false, forKey: Pref.shareUsage)
        Funnel.count(.limitHit, defaults: defaults)
        Funnel.count(.onboardingStep(3), defaults: defaults)
        Funnel.count(.paywallShown(.limit), defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "funnel.limitHit"))
        XCTAssertNil(defaults.object(forKey: "funnel.onboardingStep"))
        XCTAssertNil(defaults.object(forKey: "funnel.paywallShown.limit"))
    }

    /// A later, lower step must not wipe the furthest one reached.
    func testOnboardingKeepsTheHighestStep() {
        Funnel.count(.onboardingStep(2), defaults: defaults)
        Funnel.count(.onboardingStep(1), defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: "funnel.onboardingStep"), 2)
        Funnel.count(.onboardingStep(4), defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: "funnel.onboardingStep"), 4)
    }

    /// Same rule as meetings: what the ping carried comes off, what happened during the send stays.
    func testSentSubtractsFunnelCounts() {
        Funnel.count(.limitHit, defaults: defaults)
        Funnel.count(.limitHit, defaults: defaults)
        Funnel.count(.limitHit, defaults: defaults)
        let due = Metrics.due(now: monday, defaults: defaults)!
        XCTAssertEqual(due.payload.funnel, ["limitHit": 3])

        Funnel.count(.limitHit, defaults: defaults)
        Metrics.sent(due, now: monday, defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: "funnel.limitHit"), 1)

        let next = Metrics.due(now: monday.addingTimeInterval(86_400), defaults: defaults)
        XCTAssertEqual(next?.payload.funnel, ["limitHit": 1])
    }

    /// A key this build does not know must not leave the device.
    func testUnknownFunnelKeysAreDropped() {
        defaults.set(9, forKey: "funnel.notARealEvent")
        Funnel.count(.firstTranscript, defaults: defaults)
        Funnel.count(.paywallShown(.recordHome), defaults: defaults)
        Funnel.count(.purchased(.yearly), defaults: defaults)
        let due = Metrics.due(now: monday, defaults: defaults)!
        XCTAssertEqual(due.payload.funnel, [
            "firstTranscript": 1,
            "paywallShown.recordHome": 1,
            "purchased.yearly": 1,
        ])
        XCTAssertNil(due.payload.campaign)
    }

    /// The step is a high-water mark. Subtracting it the way a counter subtracts would
    /// turn "reached 5 while the ping was in flight" into 3.
    func testSentKeepsAHigherOnboardingStep() {
        Funnel.count(.onboardingStep(2), defaults: defaults)
        let due = Metrics.due(now: monday, defaults: defaults)!
        XCTAssertEqual(due.payload.funnel, ["onboardingStep": 2])
        Funnel.count(.onboardingStep(5), defaults: defaults)
        Metrics.sent(due, now: monday, defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: "funnel.onboardingStep"), 5)
    }

    /// Once the ping has reported a step and nothing further happened, it is not reported again.
    func testSentDropsTheOnboardingStepItCarried() {
        Funnel.count(.onboardingStep(2), defaults: defaults)
        let due = Metrics.due(now: monday, defaults: defaults)!
        Metrics.sent(due, now: monday, defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "funnel.onboardingStep"))
        let next = Metrics.due(now: monday.addingTimeInterval(86_400), defaults: defaults)
        XCTAssertNil(next?.payload.funnel)
    }

    /// The server takes 48 names. metrics/test/compat.test.ts lists these same 34.
    func testKnownNamesFitTheServer() {
        XCTAssertEqual(Funnel.knownNames.count, 34)
        for event in [Funnel.onboardingDone, .restartStarted, .restartCompleted, .modelDownloadFailed, .accountCreated,
                      .agentFirstCall, .agentCalls, .testRecording(.noMic), .aiConnected(.remoteChatGPT)] {
            XCTAssertTrue(Funnel.knownNames.contains(event.name), event.name)
        }
        for name in Funnel.knownNames {
            XCTAssertNotNil(name.wholeMatch(of: #/[a-z][A-Za-z0-9]{0,40}(\.[a-z][A-Za-z0-9]{0,40})?/#), name)
        }
    }

    func testCountOnceCountsOnceEvenAfterItWasSent() {
        Funnel.countOnce(.onboardingDone, defaults: defaults)
        Funnel.countOnce(.onboardingDone, defaults: defaults)
        let due = Metrics.due(now: monday, defaults: defaults)!
        XCTAssertEqual(due.payload.funnel, ["onboardingDone": 1])
        Metrics.sent(due, now: monday, defaults: defaults)
        Funnel.countOnce(.onboardingDone, defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "funnel.onboardingDone"))
    }

    func testCountOnceWhileOffIsNotCountedLater() {
        Metrics.choose(false, defaults: defaults)
        Funnel.countOnce(.firstTranscript, defaults: defaults)
        Metrics.choose(true, defaults: defaults)
        Funnel.countOnce(.firstTranscript, defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "funnel.firstTranscript"))
    }

    /// Updating must not report a first transcript for someone with a hundred of them.
    func testAnInstallInUseHasNoFirstsLeft() {
        Metrics.settleEarlierChoice(defaults: defaults)
        Funnel.countOnce(.firstTranscript, defaults: defaults)
        Funnel.countOnce(.onboardingDone, defaults: defaults)
        XCTAssertNil(Metrics.due(now: monday, defaults: defaults)?.payload.funnel)
    }

    func testANewInstallStillHasItsFirsts() {
        defaults.set(false, forKey: Pref.onboarded)
        Metrics.settleEarlierChoice(defaults: defaults)
        Funnel.countOnce(.firstTranscript, defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: "funnel.firstTranscript"), 1)
    }

    /// The server refuses more than 10 000, and a refused ping would never clear.
    func testACounterOverTheCapGoesInParts() {
        Funnel.count(.agentCalls, times: 10_001, defaults: defaults)
        let due = Metrics.due(now: monday, defaults: defaults)!
        XCTAssertEqual(due.payload.funnel, ["agentCalls": 10_000])
        Metrics.sent(due, now: monday, defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: "funnel.agentCalls"), 1)
    }

    func testRestartCompletedOnlyAfterARestartThatWorked() {
        Funnel.finishRestart(authorized: true, defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "funnel.restartCompleted"), "an ordinary launch")

        defaults.set(true, forKey: Pref.audioRestartPending)
        Funnel.finishRestart(authorized: false, defaults: defaults)
        Funnel.finishRestart(authorized: true, defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "funnel.restartCompleted"), "only the launch right after it")

        defaults.set(true, forKey: Pref.audioRestartPending)
        Funnel.finishRestart(authorized: true, defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: "funnel.restartCompleted"), 1)
    }

    func testTestRecordingOutcome() {
        XCTAssertEqual(Funnel.TestOutcome(TrialResult(heardMic: true, heardMac: true)), .ok)
        XCTAssertEqual(Funnel.TestOutcome(TrialResult(heardMic: false, heardMac: true)), .noMic)
        XCTAssertEqual(Funnel.TestOutcome(TrialResult(heardMic: true, heardMac: false)), .noMac)
        XCTAssertEqual(Funnel.TestOutcome(TrialResult(heardMic: false, heardMac: false)), .silent)
    }

    func testForgetClearsFunnel() {
        Funnel.count(.trialStarted, defaults: defaults)
        Funnel.count(.onboardingStep(2), defaults: defaults)
        Funnel.count(.featureLocked(.askMeetings), defaults: defaults)
        Metrics.forget(defaults)
        XCTAssertNil(defaults.object(forKey: "funnel.trialStarted"))
        XCTAssertNil(defaults.object(forKey: "funnel.onboardingStep"))
        XCTAssertNil(defaults.object(forKey: "funnel.featureLocked.askMeetings"))
        XCTAssertEqual(defaults.integer(forKey: Pref.metricsPendingMeetings), 0)
    }
}
