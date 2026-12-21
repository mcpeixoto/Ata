import Foundation

/// Whether a ten-second trial heard each side, from the loudest sample.
/// The iPhone has no system-audio track, so it passes `peakMac` as 0.
struct TrialResult: Equatable {
    var heardMic: Bool
    var heardMac: Bool

    init(heardMic: Bool, heardMac: Bool) {
        self.heardMic = heardMic
        self.heardMac = heardMac
    }

    /// The microphone counts from 0.05: below that is room tone. System audio
    /// is quieter, so a call in the speakers still counts from 0.01. Same
    /// lines the Mac trial used before this was shared.
    init(peakMic: Float, peakMac: Float) {
        self.init(heardMic: peakMic >= 0.05, heardMac: peakMac >= 0.01)
    }
}

/// Setup was renumbered when it went from six steps to four on the Mac, and when
/// the iPhone's swapped `you` for connecting an AI. What an older build stored is
/// translated once, so someone half way through carries on from the same place.
enum OnboardingMigration {
    /// What `Pref.onboardingFlow` holds once the new numbers are in use.
    static let flow = 2
    /// welcome, permissions, summaries, you, test, done → the Mac's four steps.
    static let mac = [0, 1, 2, 2, 2, 3]
    /// welcome, useCase, permissions, you, tryIt, pro → the iPhone's six steps,
    /// where `you` is gone and connecting an AI comes before Pro.
    static let iphone = [0, 1, 2, 3, 3, 5]

    /// Run after `Metrics.settleEarlierChoice`, which still reads the old numbers.
    static func migrate(_ defaults: UserDefaults = Pref.d, steps: [Int]) {
        guard defaults.integer(forKey: Pref.onboardingFlow) < flow else { return }
        if let old = defaults.object(forKey: Pref.onboardingStep) as? Int {
            defaults.set(steps[min(max(old, 0), steps.count - 1)], forKey: Pref.onboardingStep)
        }
        // The furthest step so far, in the old numbers. The next one counts again.
        defaults.removeObject(forKey: "funnel.onboardingStep")
        defaults.set(flow, forKey: Pref.onboardingFlow)
    }
}

/// Turning the few seconds recorded during setup into words.
enum TrialTranscript {
    enum Engine: Equatable { case whisper, appleSpeech, waitForModel }

    /// Whisper Large is what meetings get, so it goes first. It is still
    /// downloading for most people here; Apple's recognizer fills in when it is
    /// on this Mac already.
    static func engine(whisperReady: Bool, appleReady: Bool) -> Engine {
        if whisperReady { return .whisper }
        return appleReady ? .appleSpeech : .waitForModel
    }

    /// The languages Apple's recognizer can write down now, the user's first.
    /// Asking for one that is not here would start a download during the try-out.
    static func readyLanguages(_ language: String) async -> [String] {
        guard AppleSpeechEngine.isAvailable else { return [] }
        let codes = language == "auto" ? LanguageChoice.plausible : [language]
        var ready: [String] = []
        for code in codes {
            guard let id = await AppleSpeechEngine.localeID(for: code) else { continue }
            if await AppleSpeechEngine.isInstalled(id) { ready.append(code) }
        }
        return ready
    }
}

/// Where the try-out is recorded: a folder of its own in the temporary
/// directory, never the staging folder, so a crash can't turn it into a meeting.
enum TrialClip {
    static let prefix = "ata-trial-"

    static func makeFolder(in parent: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let dir = parent.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func remove(_ dir: URL) {
        // Only ever a folder this made.
        guard dir.lastPathComponent.hasPrefix(prefix) else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    /// Anything a crash or a forced quit left behind.
    static func sweep(in parent: URL = FileManager.default.temporaryDirectory) {
        let kids = (try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []
        for kid in kids { remove(kid) }
    }
}

#if os(macOS)

extension Funnel.TestOutcome {
    init(_ heard: TrialResult) {
        switch (heard.heardMic, heard.heardMac) {
        case (true, true): self = .ok
        case (false, true): self = .noMic
        case (true, false): self = .noMac
        case (false, false): self = .silent
        }
    }
}

/// The steps of the welcome window, in order. The raw value is what
/// `Pref.onboardingStep` stores and what `Funnel` counts, so never renumber
/// without a new pass in `OnboardingMigration`.
enum OnboardingStep: Int, CaseIterable, Comparable {
    case welcome = 0, permissions, tryIt, connect

    static func < (a: OnboardingStep, b: OnboardingStep) -> Bool { a.rawValue < b.rawValue }

    /// The first step that is still owed: the welcome until it has been passed,
    /// then permissions while the microphone or Mac audio is missing.
    static func firstUnmet(persisted: Int?, mic: Bool, systemAudioMissing: Bool) -> OnboardingStep? {
        if (persisted ?? -1) < OnboardingStep.permissions.rawValue { return .welcome }
        return !mic || systemAudioMissing ? .permissions : nil
    }

    /// Where the window opens. A first run resumes at the furthest step reached,
    /// so the restart after the Mac audio grant comes back to `permissions`
    /// with its ticks. Reopened after setup was finished ("Fix…"), it goes to
    /// what is missing, or straight to the end.
    static func shown(persisted: Int?, onboarded: Bool, mic: Bool, systemAudioMissing: Bool) -> OnboardingStep {
        // Someone who finished setup has seen the welcome, whatever was stored.
        if onboarded { return !mic || systemAudioMissing ? .permissions : .connect }
        let unmet = firstUnmet(persisted: persisted, mic: mic, systemAudioMissing: systemAudioMissing)
        let saved = resolve(persisted ?? 0)
        // There is nothing to try without a microphone.
        if saved == .tryIt, !mic { return .permissions }
        return max(saved, unmet ?? saved)
    }

    /// A step stored by a newer build becomes the last one this build has.
    static func resolve(_ raw: Int) -> OnboardingStep {
        OnboardingStep(rawValue: max(raw, 0)) ?? .connect
    }

    /// Trying it out is skipped without a microphone, in both directions.
    func next(mic: Bool) -> OnboardingStep? {
        Self.allCases.first { $0 > self && (mic || $0 != .tryIt) }
    }

    func previous(mic: Bool) -> OnboardingStep? {
        Self.allCases.last { $0 < self && (mic || $0 != .tryIt) }
    }
}

/// Room for the model, with a margin so the download can't fill the disk.
enum DiskCheck {
    static let margin: Int64 = 500_000_000

    static func hasRoom(available: Int64?, needed: Int64) -> Bool {
        // Not knowing is no reason to refuse.
        guard let available else { return true }
        return available >= needed + margin
    }

    static func available(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// A recording of about an hour at the raw rate of both tracks.
    static let lowForRecording: Int64 = 250_000_000
}

/// Login items and the updater need the app to stay where it is, which a copy
/// running from a disk image or from Downloads won't.
enum InstallLocation {
    static func isSettled(_ bundlePath: String, home: String) -> Bool {
        bundlePath.hasPrefix("/Applications/") || bundlePath.hasPrefix(home + "/Applications/")
    }
}

/// Why a queued meeting is not being transcribed, in words a person can act on.
enum QueueReason {
    static func text(whisper: Bool, model: Bool, progress: Double?, error: String?) -> String? {
        if !whisper { return L("Ata's transcription program is missing. Install Ata again to fix it.") }
        if model { return nil }
        if let progress { return L("Waiting for Whisper Large to download (%d%%).", Int(progress * 100)) }
        if let error { return L("Whisper Large did not download: %@", error) }
        return L("Waiting for Whisper Large to download.")
    }

    /// What else can keep one meeting waiting once Whisper Large is there, the
    /// most telling first.
    struct Hold: Equatable {
        var call = false
        var repairing = false
        var movingToICloud = false
        /// The other device's name, while it is the one transcribing.
        var claimedBy: String?
        var audioInCloud = false
        var behindAnother = false
    }

    static func text(_ hold: Hold) -> String? {
        if hold.call { return L("Waiting for your call to end.") }
        if hold.repairing { return L("Checking this recording's audio first.") }
        if hold.movingToICloud { return L("Waiting for the move to iCloud to finish.") }
        if let device = hold.claimedBy { return L("%@ is transcribing this meeting.", device) }
        if hold.audioInCloud { return L("Waiting for the audio to arrive from iCloud.") }
        if hold.behindAnother { return L("Waiting for another meeting to finish.") }
        return nil
    }
}

/// Meetings transcribed while Apple Intelligence was off get their summary once it is on.
enum SummaryBackfill {
    static func shouldMark(summarize: Bool, appleAvailable: Bool, words: Int) -> Bool {
        summarize && !appleAvailable && words > 0
    }

    /// On the Mac every summary is written after its transcript, outside the
    /// queue, so any transcript with words owes one when summaries are on.
    static func owed(summarize: Bool, words: Int) -> Bool {
        summarize && words > 0
    }
}
#endif
