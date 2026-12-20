@testable import Ata
import XCTest

/// Setup went from six steps to four. Someone who updates half way through must
/// land on the step that replaced the one they were on.
final class OnboardingMigrationTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "ata-onboarding-migration-tests"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func migrate() { OnboardingMigration.migrate(defaults, steps: OnboardingMigration.mac) }

    func testEveryOldStepHasANewOne() {
        // welcome, permissions, summaries, you, test, done
        let expected: [OnboardingStep] = [.welcome, .permissions, .tryIt, .tryIt, .tryIt, .connect]
        for (old, new) in expected.enumerated() {
            defaults.removePersistentDomain(forName: suite)
            defaults.set(old, forKey: Pref.onboardingStep)
            migrate()
            XCTAssertEqual(defaults.integer(forKey: Pref.onboardingStep), new.rawValue, "old step \(old)")
        }
    }

    func testTheOldCountGoes() {
        defaults.set(4, forKey: Pref.onboardingStep)
        defaults.set(4, forKey: "funnel.onboardingStep")
        migrate()
        XCTAssertNil(defaults.object(forKey: "funnel.onboardingStep"), "4 does not exist in the new numbers")
    }

    func testItHappensOnce() {
        defaults.set(5, forKey: Pref.onboardingStep)
        migrate()
        defaults.set(1, forKey: "funnel.onboardingStep")
        migrate()
        XCTAssertEqual(defaults.integer(forKey: Pref.onboardingStep), OnboardingStep.connect.rawValue)
        XCTAssertEqual(defaults.integer(forKey: "funnel.onboardingStep"), 1)
    }

    func testAFreshInstallOnlyRemembersTheNumbering() {
        migrate()
        XCTAssertNil(defaults.object(forKey: Pref.onboardingStep))
        XCTAssertEqual(defaults.integer(forKey: Pref.onboardingFlow), OnboardingMigration.flow)
    }

    /// The iPhone's `OnboardingFlow` is not built on the Mac, so its steps are numbers here:
    /// welcome 0, useCase 1, permissions 2, tryIt 3, connect 4, pro 5.
    func testEveryOldIPhoneStepHasANewOne() {
        // welcome, useCase, permissions, you, tryIt, pro
        let expected = [0, 1, 2, 3, 3, 5]
        for (old, new) in expected.enumerated() {
            defaults.removePersistentDomain(forName: suite)
            defaults.set(old, forKey: Pref.onboardingStep)
            defaults.set(old, forKey: "funnel.onboardingStep")
            OnboardingMigration.migrate(defaults, steps: OnboardingMigration.iphone)
            XCTAssertEqual(defaults.integer(forKey: Pref.onboardingStep), new, "old step \(old)")
            XCTAssertNil(defaults.object(forKey: "funnel.onboardingStep"))
        }
        // Nobody lands on connecting an AI without having seen the steps before it.
        XCTAssertFalse(OnboardingMigration.iphone.contains(4))
    }

    /// The order `App` and `PhoneStore` run them in. On the iPhone `you` was step 3 as well,
    /// so the same line decides there.
    func testAnIPhoneAnswerAlreadyGivenSurvivesTheNewNumbers() {
        defaults.set(4, forKey: Pref.onboardingStep)
        Metrics.settleEarlierChoice(defaults: defaults)
        OnboardingMigration.migrate(defaults, steps: OnboardingMigration.iphone)
        XCTAssertTrue(Metrics.hasChosen(defaults))
        XCTAssertEqual(defaults.integer(forKey: Pref.onboardingStep), 3)

        defaults.removePersistentDomain(forName: suite)
        defaults.set(3, forKey: Pref.onboardingStep)
        Metrics.settleEarlierChoice(defaults: defaults)
        OnboardingMigration.migrate(defaults, steps: OnboardingMigration.iphone)
        XCTAssertFalse(Metrics.hasChosen(defaults), "on `you` but not past it: the switch is asked again on Pro")
    }

    /// The order `App` runs them in. The old test step came after the question
    /// about usage stats, so that answer stands; the step before it did not.
    func testAnAnswerAlreadyGivenSurvivesTheNewNumbers() {
        defaults.set(4, forKey: Pref.onboardingStep)
        Metrics.settleEarlierChoice(defaults: defaults)
        migrate()
        XCTAssertTrue(Metrics.hasChosen(defaults))

        defaults.removePersistentDomain(forName: suite)
        defaults.set(2, forKey: Pref.onboardingStep)
        Metrics.settleEarlierChoice(defaults: defaults)
        migrate()
        XCTAssertFalse(Metrics.hasChosen(defaults))
        XCTAssertNil(Metrics.due(defaults: defaults), "nothing leaves before the last step is answered")
    }
}
