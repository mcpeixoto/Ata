import Foundation

/// One anonymous ping a day: how many installs there are, on which version and
/// OS, how much they record, and the aggregate funnel counters below. The whole
/// payload is `Payload` — nothing about a meeting, a person or a file, and no
/// timestamp finer than the day. The country is read by the server from the
/// connection; the address itself is never stored. Off with one switch in
/// Settings, which also forgets the id and anything still waiting to be sent.
///
/// Counts, not an event stream. `onboardingStep` is the furthest step reached
/// since the last ping, not how many times a step was seen.
enum Funnel {
    enum Trigger: String, CaseIterable {
        case onboarding
        case eightyPercent
        case firstTranscript
        case limit
        case settings
        case feature
        case recordHome
    }

    /// Which kind of AI app connected. Camel case, because the server refuses hyphens.
    enum AIClient: String, CaseIterable {
        case localClaudeDesktop, localClaudeCode, localCursor
        /// Not counted yet: `countOnce` goes where a remote connection is confirmed.
        case remoteClaude, remoteChatGPT
        case other
    }

    /// What the ten-second test in the Mac's setup heard.
    enum TestOutcome: String, CaseIterable {
        case ok, noMic, noMac, silent
    }

    case onboardingStep(Int)
    case paywallShown(Trigger)
    case trialStarted
    case purchased(Plan)
    case limitHit
    case featureLocked(ProFeature)
    case firstTranscript
    /// Setup finished with its last button, not by closing the window.
    case onboardingDone
    /// The restart that allowing Mac audio takes, and coming back from it.
    case restartStarted
    case restartCompleted
    case modelDownloadFailed
    case testRecording(TestOutcome)
    /// Not counted yet: `countOnce` goes where the app stores a new Ata account's
    /// session. docs/privacy.md has to list it in the same change.
    case accountCreated
    case aiConnected(AIClient)
    case agentFirstCall
    case agentCalls

    /// The part after `funnel.` in UserDefaults, and the key in the ping.
    var name: String {
        switch self {
        case .onboardingStep: return "onboardingStep"
        case .paywallShown(let trigger): return "paywallShown.\(trigger.rawValue)"
        case .trialStarted: return "trialStarted"
        case .purchased(let plan): return "purchased.\(plan.rawValue)"
        case .limitHit: return "limitHit"
        case .featureLocked(let feature): return "featureLocked.\(feature.rawValue)"
        case .firstTranscript: return "firstTranscript"
        case .onboardingDone: return "onboardingDone"
        case .restartStarted: return "restartStarted"
        case .restartCompleted: return "restartCompleted"
        case .modelDownloadFailed: return "modelDownloadFailed"
        case .testRecording(let outcome): return "testRecording.\(outcome.rawValue)"
        case .accountCreated: return "accountCreated"
        case .aiConnected(let client): return "aiConnected.\(client.rawValue)"
        case .agentFirstCall: return "agentFirstCall"
        case .agentCalls: return "agentCalls"
        }
    }

    var storageKey: String { "funnel.\(name)" }
    /// Outside `funnel.`, so neither a sent ping nor `Metrics.forget` clears it.
    var onceKey: String { "funnelOnce.\(name)" }

    /// Everything this build will put in a ping. A `funnel.*` value written by
    /// a newer or older build that is not in here is left on disk and not sent.
    /// The server takes at most 48, and refuses the whole ping over that.
    static let knownNames: Set<String> = {
        var names: Set<String> = ["onboardingStep", "trialStarted", "limitHit", "firstTranscript",
                                  "onboardingDone", "restartStarted", "restartCompleted", "modelDownloadFailed",
                                  "accountCreated", "agentFirstCall", "agentCalls"]
        for outcome in TestOutcome.allCases { names.insert("testRecording.\(outcome.rawValue)") }
        for client in AIClient.allCases { names.insert("aiConnected.\(client.rawValue)") }
        for trigger in Trigger.allCases { names.insert("paywallShown.\(trigger.rawValue)") }
        for plan in Plan.allCases { names.insert("purchased.\(plan.rawValue)") }
        for feature in ProFeature.allCases { names.insert("featureLocked.\(feature.rawValue)") }
        return names
    }()

    /// Counts only while sharing is on. The onboarding step keeps the highest
    /// value seen; every other case adds `times`.
    static func count(_ event: Funnel, times: Int = 1, defaults: UserDefaults = Pref.d) {
        guard Metrics.isOn(defaults), times > 0 else { return }
        let key = event.storageKey
        switch event {
        case .onboardingStep(let step):
            defaults.set(max(defaults.integer(forKey: key), step), forKey: key)
        default:
            defaults.set(defaults.integer(forKey: key) + times, forKey: key)
        }
    }

    /// The first time on this install, and never again. The mark is made even
    /// with sharing off: what happened then is not a first time later.
    /// `shared` is false for something that happened while sharing was off.
    static func countOnce(_ event: Funnel, shared: Bool = true, defaults: UserDefaults = Pref.d) {
        guard !defaults.bool(forKey: event.onceKey) else { return }
        defaults.set(true, forKey: event.onceKey)
        if shared { count(event, defaults: defaults) }
    }

    /// At launch: did the restart for Mac audio bring back an Ata that has it?
    static func finishRestart(authorized: @autoclosure () -> Bool, defaults: UserDefaults = Pref.d) {
        guard defaults.bool(forKey: Pref.audioRestartPending) else { return }
        defaults.removeObject(forKey: Pref.audioRestartPending)
        if authorized() { count(.restartCompleted, defaults: defaults) }
    }

    /// Known counters that are actually stored. Nil when there is nothing to
    /// send, so an old server that ignores unknown JSON keys also sees no key.
    static func snapshot(_ defaults: UserDefaults) -> [String: Int]? {
        var counts: [String: Int] = [:]
        for name in knownNames {
            let key = "funnel.\(name)"
            guard defaults.object(forKey: key) != nil else { continue }
            let value = defaults.integer(forKey: key)
            // Step 0 is the first step. Every other counter starts at 1.
            if name != "onboardingStep", value <= 0 { continue }
            // The server refuses more, and a refused ping would come back every day.
            // `Metrics.sent` takes off only what went, so the rest goes tomorrow.
            counts[name] = min(Metrics.maxMeetings, value)
        }
        return counts.isEmpty ? nil : counts
    }
}

enum Metrics {
    struct Payload: Equatable {
        let id: String
        let platform: String
        let version: String
        let build: String
        let os: String
        let locale: String
        let meetings: Int
        let minutes: Int
        /// Absent when there is nothing to report. Keys are `Funnel.knownNames` only.
        let funnel: [String: Int]?
        /// Apple Search Ads campaign id or "organic" on the iPhone, the slug of a
        /// `CampaignLink` on the Mac. Absent until one is stored.
        let campaign: String?
    }

    /// What a ping covers, so only that much is taken off the counters once it
    /// lands: a recording that stops while it is in flight is kept for tomorrow.
    struct Due: Equatable {
        let payload: Payload
        let seconds: Double
    }

    static let maxMeetings = 10_000

    static func isOn(_ defaults: UserDefaults = Pref.d) -> Bool {
        defaults.object(forKey: Pref.shareUsage) as? Bool ?? true
    }

    /// Whether the question has been answered. Installs from before
    /// `usageChoiceMade` existed answered it on the way through setup.
    static func hasChosen(_ defaults: UserDefaults = Pref.d) -> Bool {
        defaults.object(forKey: Pref.usageChoiceMade) as? Bool ?? defaults.bool(forKey: Pref.onboarded)
    }

    /// The answer, from setup or from Settings. A no deletes what was counted
    /// while the question was still open.
    static func choose(_ on: Bool, defaults: UserDefaults = Pref.d) {
        defaults.set(on, forKey: Pref.shareUsage)
        defaults.set(true, forKey: Pref.usageChoiceMade)
        if !on {
            collectAgentUsage(defaults)
            forget(defaults)
        }
    }

    /// What `Ata --mcp` left for this process. Only for the real settings: a
    /// test with its own must not empty the file of the Ata in use.
    private static func collectAgentUsage(_ defaults: UserDefaults) {
        #if os(macOS)
        if defaults === Pref.d { AgentUsage.collect(defaults: defaults) }
        #endif
    }

    /// At launch, before the setup window can open. `onboarded` alone can't
    /// stand for an answer from here on: closing the Mac's setup window used
    /// to set it too, without the question having been seen. So what an older build
    /// recorded is written down once, as a yes-they-answered or a not-yet.
    static func settleEarlierChoice(defaults: UserDefaults = Pref.d) {
        guard defaults.object(forKey: Pref.usageChoiceMade) == nil else { return }
        // The question was step 3 of both setups, `you`. On the Mac these are the
        // old numbers: `OnboardingMigration` runs after this.
        let passed = defaults.integer(forKey: Pref.onboardingStep) > 3
        let onboarded = defaults.bool(forKey: Pref.onboarded)
        defaults.set(onboarded || passed, forKey: Pref.usageChoiceMade)
        // An install that has been in use: its next transcript is not its first,
        // and opening setup again to review it is not finishing it.
        if onboarded {
            for event in [Funnel.onboardingDone, .firstTranscript] {
                defaults.set(true, forKey: event.onceKey)
            }
        }
    }

    /// Called when a recording stops on this device. Imported and synced
    /// meetings never pass through here, so nothing is counted twice.
    static func recorded(seconds: TimeInterval, defaults: UserDefaults = Pref.d) {
        guard isOn(defaults), seconds > 0, seconds.isFinite else { return }
        defaults.set(defaults.integer(forKey: Pref.metricsPendingMeetings) + 1, forKey: Pref.metricsPendingMeetings)
        defaults.set(defaults.double(forKey: Pref.metricsPendingSeconds) + seconds, forKey: Pref.metricsPendingSeconds)
    }

    /// Today's ping, or nil: switched off, the question not answered yet, or
    /// already sent today.
    ///
    /// Someone who leaves setup before the question never sends anything, not
    /// even a count without an id; those only show as downloads without a ping.
    /// Someone who said yes and left later does, with the step they reached.
    static func due(now: Date = Date(), defaults: UserDefaults = Pref.d) -> Due? {
        guard isOn(defaults) else {
            forget(defaults)
            return nil
        }
        guard hasChosen(defaults) else { return nil }
        let today = day(now)
        guard defaults.string(forKey: Pref.metricsLastSent) != today else { return nil }
        let id: String
        if let saved = defaults.string(forKey: Pref.metricsID) {
            id = saved
        } else {
            // Its own id, never `Device.id`: that one is written into every
            // meeting.json, and would tie these numbers to meeting files.
            id = UUID().uuidString
            defaults.set(id, forKey: Pref.metricsID)
        }
        let seconds = max(0, defaults.double(forKey: Pref.metricsPendingSeconds))
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let payload = Payload(
            id: id,
            platform: platform,
            version: info("CFBundleShortVersionString"),
            build: info("CFBundleVersion"),
            os: "\(os.majorVersion).\(os.minorVersion)",
            locale: locale(),
            meetings: min(maxMeetings, max(0, defaults.integer(forKey: Pref.metricsPendingMeetings))),
            minutes: min(maxMeetings, Int((seconds / 60).rounded())),
            funnel: Funnel.snapshot(defaults),
            campaign: campaign(defaults))
        return Due(payload: payload, seconds: seconds)
    }

    /// The server took it: take what it covered off the counters.
    static func sent(_ due: Due, now: Date = Date(), defaults: UserDefaults = Pref.d) {
        // Switched off while it was in flight: there is nothing left to take off.
        guard defaults.string(forKey: Pref.metricsID) == due.payload.id else { return }
        defaults.set(day(now), forKey: Pref.metricsLastSent)
        let meetings = defaults.integer(forKey: Pref.metricsPendingMeetings) - due.payload.meetings
        let seconds = defaults.double(forKey: Pref.metricsPendingSeconds) - due.seconds
        defaults.set(max(0, meetings), forKey: Pref.metricsPendingMeetings)
        defaults.set(max(0, seconds), forKey: Pref.metricsPendingSeconds)
        guard let funnel = due.payload.funnel else { return }
        for (name, reported) in funnel {
            let key = "funnel.\(name)"
            // The step is how far they got, not a tally. Taking the sent number
            // off a higher step reached while the ping was in flight would
            // report the difference next time (5 − 2 = 3) instead of step 5.
            if name == "onboardingStep" {
                if defaults.integer(forKey: key) <= reported {
                    defaults.removeObject(forKey: key)
                }
                continue
            }
            let left = defaults.integer(forKey: key) - reported
            if left > 0 {
                defaults.set(left, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }

    static func forget(_ defaults: UserDefaults = Pref.d) {
        for key in [Pref.metricsID, Pref.metricsPendingMeetings, Pref.metricsPendingSeconds, Pref.metricsLastSent,
                    Pref.attributionCampaign] {
            defaults.removeObject(forKey: key)
        }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("funnel.") {
            defaults.removeObject(forKey: key)
        }
    }

    private static func campaign(_ defaults: UserDefaults) -> String? {
        guard let value = defaults.string(forKey: Pref.attributionCampaign), !value.isEmpty else { return nil }
        return value
    }

    /// Where pings go. No `AtaMetricsURL` in the Info.plist (a fork, `swift
    /// test`, snapshots) means nothing is sent. A scratch run with
    /// `ATA_MEETINGS_DIR` stays quiet too, unless `ATA_METRICS_URL` says where.
    static func endpoint(env: [String: String] = ProcessInfo.processInfo.environment,
                         plist: String? = Bundle.main.object(forInfoDictionaryKey: "AtaMetricsURL") as? String) -> URL? {
        if let custom = env["ATA_METRICS_URL"], !custom.isEmpty { return URL(string: custom) }
        if env["ATA_MEETINGS_DIR"] != nil { return nil }
        guard let plist, !plist.isEmpty else { return nil }
        return URL(string: plist)
    }

    private static var sending = false

    /// At launch and on the maintenance tick. Silent: a failure is retried on
    /// the next one.
    @MainActor
    static func sendIfDue() {
        guard !sending, let url = endpoint() else { return }
        collectAgentUsage(Pref.d)
        guard let due = due() else { return }
        sending = true
        Task { @MainActor in
            defer { sending = false }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Ata/\(due.payload.version)", forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 15
            req.httpBody = try? JSONEncoder().encode(due.payload)
            guard let (_, response) = try? await URLSession.shared.data(for: req),
                  let code = (response as? HTTPURLResponse)?.statusCode,
                  (200..<300).contains(code) else { return }
            sent(due)
        }
    }

    static func day(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static var platform: String {
        #if os(macOS)
        return "mac"
        #else
        return "ios"
        #endif
    }

    /// Language and region only, "pt-PT": the full identifier can carry a
    /// calendar, numbering system and more, which say nothing useful.
    static func locale(_ l: Locale = .current) -> String {
        let language = l.language.languageCode?.identifier ?? "und"
        guard let region = l.region?.identifier else { return language }
        return "\(language)-\(region)"
    }

    private static func info(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "0"
    }
}

extension Metrics.Payload: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, platform, version, build, os, locale, meetings, minutes, funnel, campaign
    }

    /// A nil funnel or campaign is left out. An old server rejects unknown keys,
    /// and a null would be one; the privacy list is the keys that are present.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(platform, forKey: .platform)
        try c.encode(version, forKey: .version)
        try c.encode(build, forKey: .build)
        try c.encode(os, forKey: .os)
        try c.encode(locale, forKey: .locale)
        try c.encode(meetings, forKey: .meetings)
        try c.encode(minutes, forKey: .minutes)
        try c.encodeIfPresent(funnel, forKey: .funnel)
        try c.encodeIfPresent(campaign, forKey: .campaign)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        platform = try c.decode(String.self, forKey: .platform)
        version = try c.decode(String.self, forKey: .version)
        build = try c.decode(String.self, forKey: .build)
        os = try c.decode(String.self, forKey: .os)
        locale = try c.decode(String.self, forKey: .locale)
        meetings = try c.decode(Int.self, forKey: .meetings)
        minutes = try c.decode(Int.self, forKey: .minutes)
        funnel = try c.decodeIfPresent([String: Int].self, forKey: .funnel)
        campaign = try c.decodeIfPresent(String.self, forKey: .campaign)
    }
}
