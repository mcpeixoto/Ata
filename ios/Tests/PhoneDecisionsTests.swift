import XCTest

// PhoneDecisions.swift and WidgetRecordingFace.swift are compiled into this
// bundle, so the decisions are tested without launching Ata.
final class PhoneDecisionsTests: XCTestCase {
    func testShowTheReasonOnlyWhenAtaIsOrIsBecomingForeground() {
        XCTAssertEqual(BlockedStart.presentation(appIsActive: true, becomingForeground: false), .showNow)
        XCTAssertEqual(BlockedStart.presentation(appIsActive: false, becomingForeground: true), .showNow)
        XCTAssertEqual(BlockedStart.presentation(appIsActive: true, becomingForeground: true), .showNow)
        XCTAssertEqual(BlockedStart.presentation(appIsActive: false, becomingForeground: false), .doNotArm)
    }

    func testStartAtTheFreeLimitThrowsAndRecordsNothing() {
        var recorded = false
        XCTAssertThrowsError(try RecordingStart.begin(needsPro: true, record: { recorded = true })) { error in
            XCTAssertEqual(error as? FreeQuotaError, .limitReached)
        }
        XCTAssertFalse(recorded)

        recorded = false
        XCTAssertNoThrow(try RecordingStart.begin(needsPro: false, record: { recorded = true }))
        XCTAssertTrue(recorded)
    }

    func testStartingARecordingPausesTheQueueTheWayIOSExpiryDoes() {
        let started = RecordingQueue.decide(.recordingWillStart, jobRunning: true)
        let expired = RecordingQueue.decide(.backgroundExpired, jobRunning: true)
        XCTAssertEqual(started, expired)
        XCTAssertTrue(started.queuePaused)
        XCTAssertTrue(started.cancelJob)
        XCTAssertTrue(started.savesMeetingAsPending)

        let idle = RecordingQueue.decide(.recordingWillStart, jobRunning: false)
        XCTAssertTrue(idle.queuePaused)
        XCTAssertFalse(idle.cancelJob)
        XCTAssertFalse(idle.savesMeetingAsPending)
    }

    func testStoppingARecordingResumesTheQueue() {
        let stopped = RecordingQueue.decide(.recordingStopped, jobRunning: true)
        XCTAssertFalse(stopped.queuePaused)
        XCTAssertFalse(stopped.cancelJob)
        XCTAssertFalse(stopped.savesMeetingAsPending)
    }

    func testTheMicrophoneMessageClearsOnlyOncePermissionIsGranted() {
        XCTAssertTrue(MicDenial.shouldClear(granted: true, showingDenial: true))
        XCTAssertFalse(MicDenial.shouldClear(granted: false, showingDenial: true))
        XCTAssertFalse(MicDenial.shouldClear(granted: true, showingDenial: false), "a full disk stays put")
    }

    func testANewRecordingThrowsAtThreeHundredMinutesAndNotAtTwoNinetyNine() {
        var recorded = false
        XCTAssertThrowsError(try RecordingStart.begin(usedMinutes: 300, isPro: false, record: { recorded = true })) { error in
            XCTAssertEqual(error as? FreeQuotaError, .limitReached)
        }
        XCTAssertFalse(recorded)

        recorded = false
        XCTAssertNoThrow(try RecordingStart.begin(usedMinutes: 299, isPro: false, record: { recorded = true }))
        XCTAssertTrue(recorded)
    }

    func testTheInboxPaywallIsOfferedOnceWhileFilesWaitAtTheLimit() {
        XCTAssertTrue(InboxOffer.shouldPresent(alreadyOffered: false, atLimit: true, pending: 2))
        XCTAssertFalse(InboxOffer.shouldPresent(alreadyOffered: true, atLimit: true, pending: 2))
        XCTAssertFalse(InboxOffer.shouldPresent(alreadyOffered: false, atLimit: false, pending: 2))
        XCTAssertFalse(InboxOffer.shouldPresent(alreadyOffered: false, atLimit: true, pending: 0))
    }

    func testEightyPercentShowsOnceAMonthAndIgnoresTheModalCap() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let recent = now.addingTimeInterval(-86_400)
        XCTAssertEqual(ProPrompt.due(used: 240, limit: 300, isPro: false, lastShown: recent, count: 4,
                                     event: .eightyPercent(alreadyThisMonth: false), now: now), .eightyPercent)
        XCTAssertNil(ProPrompt.due(used: 240, limit: 300, isPro: false, lastShown: nil, count: 0,
                                   event: .eightyPercent(alreadyThisMonth: true), now: now))
        XCTAssertNil(ProPrompt.due(used: 239, limit: 300, isPro: false, lastShown: nil, count: 0,
                                   event: .eightyPercent(alreadyThisMonth: false), now: now))
        XCTAssertNil(ProPrompt.due(used: 300, limit: 300, isPro: false, lastShown: nil, count: 0,
                                   event: .eightyPercent(alreadyThisMonth: false), now: now),
                     "at the limit the banner is not the prompt")
        XCTAssertNil(ProPrompt.due(used: 240, limit: 300, isPro: true, lastShown: nil, count: 0,
                                   event: .eightyPercent(alreadyThisMonth: false), now: now))
    }

    func testTheEightyPercentMonthRollsOnTheFirst() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let march = calendar.date(from: DateComponents(year: 2026, month: 3, day: 31))!
        let april = calendar.date(from: DateComponents(year: 2026, month: 4, day: 1))!
        XCTAssertEqual(ProPrompt.monthID(march, calendar: calendar), "2026-03")
        XCTAssertEqual(ProPrompt.monthID(april, calendar: calendar), "2026-04")
    }

    func testLimitAlwaysShowsForAFreeUserAndTheCapDoesNotApply() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(ProPrompt.due(used: 300, limit: 300, isPro: false, lastShown: now, count: 9,
                                     event: .limit, now: now), .limit)
        XCTAssertEqual(ProPrompt.due(used: 0, limit: 300, isPro: false, lastShown: nil, count: 0,
                                     event: .limit, now: now), .limit)
        XCTAssertNil(ProPrompt.due(used: 300, limit: 300, isPro: true, lastShown: nil, count: 0,
                                   event: .limit, now: now))
    }

    func testFirstTranscriptWaitsOutTheCapAndSkipsAReviewDay() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let ready = ProPrompt.Event.firstTranscript(foreground: true, recording: false,
                                                    celebrated: false, reviewPromptToday: false)
        XCTAssertEqual(ProPrompt.due(used: 10, limit: 300, isPro: false, lastShown: nil, count: 0,
                                     event: ready, now: now), .firstTranscript)
        XCTAssertNil(ProPrompt.due(used: 10, limit: 300, isPro: false,
                                   lastShown: now.addingTimeInterval(-86_400), count: 1,
                                   event: ready, now: now))
        XCTAssertEqual(ProPrompt.due(used: 10, limit: 300, isPro: false,
                                     lastShown: now.addingTimeInterval(-ProPrompt.modalGap), count: 1,
                                     event: ready, now: now), .firstTranscript)
        XCTAssertNil(ProPrompt.due(used: 10, limit: 300, isPro: false,
                                   lastShown: now.addingTimeInterval(-(ProPrompt.modalGap - 1)), count: 1,
                                   event: ready, now: now))
        XCTAssertEqual(ProPrompt.due(used: 10, limit: 300, isPro: false,
                                     lastShown: now.addingTimeInterval(-86_400), count: 0,
                                     event: ready, now: now), .firstTranscript,
                       "a date with nothing recorded does not block")
        XCTAssertNil(ProPrompt.due(used: 10, limit: 300, isPro: false, lastShown: nil, count: 0,
                                   event: .firstTranscript(foreground: false, recording: false,
                                                           celebrated: false, reviewPromptToday: false), now: now))
        XCTAssertNil(ProPrompt.due(used: 10, limit: 300, isPro: false, lastShown: nil, count: 0,
                                   event: .firstTranscript(foreground: true, recording: true,
                                                           celebrated: false, reviewPromptToday: false), now: now))
        XCTAssertNil(ProPrompt.due(used: 10, limit: 300, isPro: false, lastShown: nil, count: 0,
                                   event: .firstTranscript(foreground: true, recording: false,
                                                           celebrated: true, reviewPromptToday: false), now: now))
        XCTAssertNil(ProPrompt.due(used: 10, limit: 300, isPro: false, lastShown: nil, count: 0,
                                   event: .firstTranscript(foreground: true, recording: false,
                                                           celebrated: false, reviewPromptToday: true), now: now))
        XCTAssertNil(ProPrompt.due(used: 10, limit: 300, isPro: true, lastShown: nil, count: 0,
                                   event: ready, now: now))
        XCTAssertEqual(ProPrompt.firstTranscriptDelay, 2)
    }

    func testALockedFeatureAlwaysOpensForAFreeUser() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        for feature in ProPrompt.Feature.allCases {
            XCTAssertEqual(ProPrompt.due(used: 0, limit: 300, isPro: false, lastShown: now, count: 5,
                                         event: .feature(feature), now: now), .feature(feature))
            XCTAssertNil(ProPrompt.due(used: 0, limit: 300, isPro: true, lastShown: nil, count: 0,
                                       event: .feature(feature), now: now))
        }
    }

    func testTheYearlySavingAndTheTrialReminderComeFromThePrices() {
        let yearly = Decimal(string: "44.99")!
        let monthly = Decimal(string: "6.99")!
        XCTAssertEqual(PlanMath.savingsPercent(yearly: yearly, monthly: monthly), 46)
        XCTAssertNil(PlanMath.savingsPercent(yearly: Decimal(string: "100")!, monthly: monthly))
        XCTAssertNil(PlanMath.savingsPercent(yearly: yearly, monthly: 0))
        XCTAssertEqual(PlanMath.days(unit: .week, value: 1, count: 1), 7)
        XCTAssertEqual(PlanMath.reminderDay(trialDays: 7), 5)
        XCTAssertNil(PlanMath.days(unit: .month, value: 1, count: 1))
    }

    func testTheEmptyMeetingsStateHidesWhileAudioIsComingIn() {
        XCTAssertTrue(MeetingsPlaceholder.shown(meetings: 0, importing: 0, waitingForEngine: false))
        XCTAssertFalse(MeetingsPlaceholder.shown(meetings: 0, importing: 1, waitingForEngine: false))
        XCTAssertFalse(MeetingsPlaceholder.shown(meetings: 0, importing: 0, waitingForEngine: true))
        XCTAssertFalse(MeetingsPlaceholder.shown(meetings: 2, importing: 0, waitingForEngine: false))
    }

    private func walk(micGranted: Bool, accountAvailable: Bool) -> [OnboardingFlow.Step] {
        var step: OnboardingFlow.Step? = .welcome
        var seen: [OnboardingFlow.Step] = []
        while let current = step, seen.count < 10 {
            seen.append(current)
            step = OnboardingFlow.next(from: current, micGranted: micGranted, accountAvailable: accountAvailable)
        }
        return seen
    }

    private func walkBack(from last: OnboardingFlow.Step, micGranted: Bool, accountAvailable: Bool) -> [OnboardingFlow.Step] {
        var step: OnboardingFlow.Step? = last
        var seen: [OnboardingFlow.Step] = []
        while let current = step, seen.count < 10 {
            seen.append(current)
            step = OnboardingFlow.previous(from: current, micGranted: micGranted, accountAvailable: accountAvailable)
        }
        return seen
    }

    func testOnboardingWalksSixStepsWhenTheMicrophoneIsGranted() {
        XCTAssertEqual(OnboardingFlow.Step.allCases.map(\.rawValue), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(OnboardingFlow.Step.allCases, [.welcome, .useCase, .permissions, .tryIt, .connect, .pro])
        XCTAssertEqual(walk(micGranted: true, accountAvailable: true),
                       [.welcome, .useCase, .permissions, .tryIt, .connect, .pro])
        XCTAssertEqual(walkBack(from: .pro, micGranted: true, accountAvailable: true),
                       [.pro, .connect, .tryIt, .permissions, .useCase, .welcome])
    }

    func testTheTryItStepIsSkippedUntilTheMicrophoneIsGranted() {
        XCTAssertEqual(OnboardingFlow.next(from: .permissions, micGranted: true, accountAvailable: true), .tryIt)
        XCTAssertEqual(OnboardingFlow.next(from: .permissions, micGranted: false, accountAvailable: false), .pro)
        XCTAssertEqual(OnboardingFlow.previous(from: .pro, micGranted: false, accountAvailable: false), .permissions)
        XCTAssertEqual(OnboardingFlow.previous(from: .pro, micGranted: true, accountAvailable: false), .tryIt)
    }

    func testWithoutTheMicrophoneTryItIsSkippedButConnectIsNot() {
        XCTAssertEqual(walk(micGranted: false, accountAvailable: true),
                       [.welcome, .useCase, .permissions, .connect, .pro])
        XCTAssertEqual(walkBack(from: .pro, micGranted: false, accountAvailable: true),
                       [.pro, .connect, .permissions, .useCase, .welcome])
    }

    func testWithoutAnAccountConnectIsSkipped() {
        XCTAssertEqual(walk(micGranted: true, accountAvailable: false),
                       [.welcome, .useCase, .permissions, .tryIt, .pro])
        XCTAssertEqual(walk(micGranted: false, accountAvailable: false),
                       [.welcome, .useCase, .permissions, .pro])
        XCTAssertEqual(walkBack(from: .pro, micGranted: true, accountAvailable: false),
                       [.pro, .tryIt, .permissions, .useCase, .welcome])
    }

    func testTheLastStepEndsOnboarding() {
        XCTAssertNil(OnboardingFlow.next(from: .pro, micGranted: true, accountAvailable: true))
        XCTAssertNil(OnboardingFlow.next(from: .pro, micGranted: false, accountAvailable: false))
        XCTAssertNil(OnboardingFlow.previous(from: .welcome, micGranted: true, accountAvailable: true))
    }

    func testAUseCasePicksTheCategoryAndLeavesCallModeOffForWork() {
        XCTAssertEqual(UseCase.work.defaults, UseCase.Defaults(category: "work", mode: nil))
        XCTAssertEqual(UseCase.interviews.defaults, UseCase.work.defaults)
        XCTAssertEqual(UseCase.classes.defaults, UseCase.Defaults(category: "personal", mode: "inPerson"))
        XCTAssertEqual(UseCase.personal.defaults, UseCase.classes.defaults)
    }
}

final class CoalescedTests: XCTestCase {
    func testASecondReloadWhileOneRunsFoldsIntoOneMore() {
        var gate = Coalesced()
        XCTAssertTrue(gate.begin())
        XCTAssertFalse(gate.begin(), "one read at a time")
        XCTAssertTrue(gate.end(), "the call that landed meanwhile is owed a pass")
        XCTAssertTrue(gate.begin())
        XCTAssertFalse(gate.end())
    }

    func testThreeCallsMeanwhileStillMakeOnlyOneMorePass() {
        var gate = Coalesced()
        var passes = 0
        XCTAssertTrue(gate.begin())
        for _ in 0..<3 { XCTAssertFalse(gate.begin()) }
        repeat { passes += 1 } while gate.end() && gate.begin()
        XCTAssertEqual(passes, 2)
        XCTAssertFalse(gate.running)
    }

    func testAFinishedPassWithNothingAskedDoesNotRunAgain() {
        var gate = Coalesced()
        XCTAssertTrue(gate.begin())
        XCTAssertFalse(gate.end())
        XCTAssertFalse(gate.running)
        XCTAssertFalse(gate.again)
    }
}

final class BackgroundRunTests: XCTestCase {
    func testNothingStartsInTheBackgroundWithoutContinuedWork() {
        XCTAssertFalse(BackgroundRun.mayStart(appActive: false, hasContinuedWork: false))
    }

    func testItStartsInFrontOrWithContinuedWork() {
        XCTAssertTrue(BackgroundRun.mayStart(appActive: true, hasContinuedWork: false))
        XCTAssertTrue(BackgroundRun.mayStart(appActive: false, hasContinuedWork: true))
        XCTAssertTrue(BackgroundRun.mayStart(appActive: true, hasContinuedWork: true))
    }

    func testAFailureWhileBackgroundedGoesBackInTheQueue() {
        XCTAssertTrue(BackgroundRun.requeues(sawBackground: true, requeuesSoFar: 0))
        XCTAssertTrue(BackgroundRun.requeues(sawBackground: true, requeuesSoFar: 1))
    }

    func testAFailureInFrontIsARealFailure() {
        XCTAssertFalse(BackgroundRun.requeues(sawBackground: false, requeuesSoFar: 0))
    }

    func testTheThirdBackgroundFailureIsReal() {
        XCTAssertFalse(BackgroundRun.requeues(sawBackground: true, requeuesSoFar: 2))
    }
}

final class WidgetRecordingFaceTests: XCTestCase {
    func testTheWidgetFreezesWhilePausedAndContinuesAfterResume() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let running = WidgetRecordingFace.face(isRecording: true, isPaused: false, recordedSeconds: 90, now: now)
        XCTAssertEqual(running.recordingSince, now.addingTimeInterval(-90))
        XCTAssertNil(running.pausedSeconds)
        XCTAssertTrue(running.isRecording)

        // Thirty seconds of pause must not move the clock.
        let paused = WidgetRecordingFace.face(isRecording: true, isPaused: true, recordedSeconds: 90,
                                              now: now.addingTimeInterval(30))
        XCTAssertNil(paused.recordingSince)
        XCTAssertEqual(paused.pausedSeconds, 90)
        XCTAssertEqual(WidgetRecordingFace.clock(paused.pausedSeconds!), "1:30")
        XCTAssertTrue(paused.isRecording)

        let resumedAt = now.addingTimeInterval(30)
        let resumed = WidgetRecordingFace.face(isRecording: true, isPaused: false, recordedSeconds: 90, now: resumedAt)
        XCTAssertEqual(resumed.recordingSince, resumedAt.addingTimeInterval(-90))
        XCTAssertEqual(resumedAt.timeIntervalSince(resumed.recordingSince!), 90, accuracy: 0.001)
        XCTAssertNil(resumed.pausedSeconds)

        let idle = WidgetRecordingFace.face(isRecording: false, isPaused: true, recordedSeconds: 90, now: resumedAt)
        XCTAssertFalse(idle.isRecording)
        XCTAssertNil(idle.recordingSince)
        XCTAssertNil(idle.pausedSeconds)
        XCTAssertEqual(WidgetRecordingFace.clock(3661), "1:01:01")
        XCTAssertEqual(WidgetRecordingFace.clock(0), "0:00")
    }

    /// The paywall says "Day 5: reminder" only when a reminder can arrive.
    func testTheReminderIsPromisedOnlyWhenItCanBeKept() {
        XCTAssertEqual(PlanMath.promisedReminderDay(trialDays: 7, notificationsDenied: false), 5)
        XCTAssertNil(PlanMath.promisedReminderDay(trialDays: 7, notificationsDenied: true))
        XCTAssertNil(PlanMath.promisedReminderDay(trialDays: 2, notificationsDenied: false))
    }
}
