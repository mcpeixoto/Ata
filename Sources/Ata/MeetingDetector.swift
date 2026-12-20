import AppKit
import CoreAudio

/// Detects meetings in any app: when another process starts using the microphone
/// (Slack, Zoom, Teams, Meet in the browser, FaceTime, …), that counts as a meeting.
/// Uses Core Audio's list of audio processes (macOS 14+).
@MainActor
final class MeetingDetector {
    /// Name of the app using the microphone, or nil.
    private(set) var activeApp: String?
    /// Its bundle identifier; empty when the process has none.
    private(set) var activeBundle: String?
    var onStart: ((String) -> Void)?
    var onEnd: (() -> Void)?

    private var timer: Timer?
    private var seenCount = 0
    private var goneCount = 0
    private var candidate: String?

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        poll()
    }

    func stop() {
        timer?.invalidate(); timer = nil
        forget()
    }

    /// Drops the meeting without calling `onEnd` and keeps watching, for when
    /// the user says the app on the microphone is not a meeting.
    func forget() {
        activeApp = nil; activeBundle = nil; candidate = nil; seenCount = 0; goneCount = 0
    }

    private func poll() {
        if let user = CoreAudioProbe.micUser() {
            let app = user.name
            goneCount = 0
            if activeApp == nil {
                seenCount = (candidate == app) ? seenCount + 1 : 1
                candidate = app
                if seenCount >= 2 { // ~4 s in a row
                    activeApp = app
                    activeBundle = user.bundle
                    onStart?(app)
                }
            }
        } else {
            seenCount = 0; candidate = nil
            if activeApp != nil {
                goneCount += 1
                if goneCount >= 8 { // ~16 s with nobody on the mic
                    activeApp = nil
                    activeBundle = nil
                    goneCount = 0
                    onEnd?()
                }
            }
        }
    }
}

/// Apps that use the microphone without being a meeting: the ones Ata knows
/// about, and the ones the user answered "Never for this app" to.
///
/// A voice chat in a browser tab cannot be told from a Meet call: both are the
/// browser on the microphone. Browsers therefore stay out of the built-in list.
enum MeetingApps {
    /// Assistants, dictation and screen recorders, in lowercase. Each identifier
    /// was read from the app itself or from its Homebrew cask; guesses stay out,
    /// because a wrong one hides real meetings.
    static let builtInIgnored: [String] = [
        "com.openai.codex",              // ChatGPT (the current app kept Codex's identifier)
        "com.openai.chat",               // ChatGPT Classic
        "com.anthropic.claudefordesktop",
        "com.loom.desktop",
        "com.obsproject.obs-studio",
        "com.goodsnooze.macwhisper",
        "com.superduper.superwhisper",
        "com.electron.wispr-flow",
        "com.rogueamoeba.audiohijack",
        "pl.maketheweb.cleanshotx",
    ]

    static func isIgnored(bundle: String, user: Set<String>) -> Bool {
        let bundle = bundle.lowercased()
        return builtInIgnored.contains { covers($0, bundle) }
            || user.contains { covers($0.lowercased(), bundle) }
    }

    /// `app` itself or a process of it ("….helper", "…-helper"), but not another
    /// app whose identifier only starts with the same letters.
    private static func covers(_ app: String, _ bundle: String) -> Bool {
        guard !app.isEmpty, bundle.hasPrefix(app) else { return false }
        guard let next = bundle.dropFirst(app.count).first else { return true }
        return !next.isLetter && !next.isNumber
    }

    /// Bundle identifier → the name the user saw.
    static func userIgnored(_ d: UserDefaults = .standard) -> [String: String] {
        d.dictionary(forKey: Pref.ignoredMeetingApps) as? [String: String] ?? [:]
    }

    static func ignore(bundle: String, name: String, in d: UserDefaults = .standard) {
        let app = owner(of: bundle)
        // A key like "com" would cover every app under it.
        guard app.filter({ $0 == "." }).count >= 2 else { return }
        var apps = userIgnored(d)
        apps[app] = name.isEmpty ? app : name
        d.set(apps, forKey: Pref.ignoredMeetingApps)
    }

    static func restore(bundle: String, in d: UserDefaults = .standard) {
        var apps = userIgnored(d)
        apps[bundle] = nil
        d.set(apps, forKey: Pref.ignoredMeetingApps)
    }

    /// Electron and Chromium apps record from a helper, and not always the same
    /// one. The app is what the user said no to.
    /// Only a whole ".helper" component counts: "com.helpermedia.app" is an app
    /// of its own, not a helper of "com".
    static func owner(of bundle: String) -> String {
        var from = bundle.startIndex
        while let helper = bundle.range(of: ".helper", options: .caseInsensitive, range: from..<bundle.endIndex) {
            guard helper.upperBound < bundle.endIndex else { return String(bundle[..<helper.lowerBound]) }
            if ".-( ".contains(bundle[helper.upperBound]) { return String(bundle[..<helper.lowerBound]) }
            from = helper.upperBound
        }
        return bundle
    }

    /// Saying no from a banner forgets the meeting on the microphone only when
    /// it is that app's, and nothing is being recorded: a stale banner for
    /// another app must not take the current meeting's auto-stop with it.
    static func forgetsDetection(ignored bundle: String, activeBundle: String?, recording: Bool) -> Bool {
        !recording && !bundle.isEmpty && activeBundle == bundle
    }
}

enum CoreAudioProbe {
    struct MicUser: Equatable {
        let bundle: String
        let name: String
    }

    static func meetingAppUsingMic() -> String? { micUser()?.name }

    /// The first process other than Ata that is capturing from the microphone
    /// right now and could be a meeting.
    static func micUser() -> MicUser? {
        let ignoredByUser = Set(MeetingApps.userIgnored().keys)
        let myPID = ProcessInfo.processInfo.processIdentifier
        for id in processObjects() {
            guard (get(id, kAudioProcessPropertyIsRunningInput, UInt32(0)) ?? 0) != 0 else { continue }
            let pid = get(id, kAudioProcessPropertyPID, pid_t(-1)) ?? -1
            guard pid != myPID else { continue }
            let bundle = string(id, kAudioProcessPropertyBundleID) ?? ""
            if isIgnored(bundle, user: ignoredByUser) { continue }
            return MicUser(bundle: bundle, name: displayName(bundle: bundle, pid: pid))
        }
        return nil
    }

    static func isIgnored(_ bundle: String, user: Set<String>) -> Bool {
        if bundle.isEmpty { return false }
        if bundle.hasPrefix("ai.interactive.ata") { return true }
        // Apple processes that use the mic without being meetings (Siri, dictation, …). FaceTime counts.
        if bundle.hasPrefix("com.apple."),
           !(bundle.hasPrefix("com.apple.FaceTime") || bundle.hasPrefix("com.apple.Safari")
                     || bundle.hasPrefix("com.apple.WebKit")) {
            return true
        }
        return MeetingApps.isIgnored(bundle: bundle, user: user)
    }

    private static let known: [(String, String)] = [
        ("com.tinyspeck.slackmacgap", "Slack"),
        ("us.zoom", "Zoom"),
        ("com.microsoft.teams", "Teams"),
        ("com.google.Chrome", "Chrome"),
        ("com.brave.Browser", "Brave"),
        ("company.thebrowser", "Arc"),
        ("org.mozilla.firefox", "Firefox"),
        ("com.microsoft.edgemac", "Edge"),
        ("com.apple.Safari", "Safari"),
        ("com.apple.WebKit", "Safari"),
        ("com.apple.FaceTime", "FaceTime"),
        ("com.hnc.Discord", "Discord"),
        ("com.cisco.webexmeetings", "Webex"),
        ("com.cisco.webex", "Webex"),
        ("net.whatsapp", "WhatsApp"),
        ("desktop.WhatsApp", "WhatsApp"),
        ("com.skype", "Skype"),
        ("com.around", "Around"),
        ("so.tuple", "Tuple"),
    ]

    static func displayName(bundle: String, pid: pid_t) -> String {
        let lower = bundle.lowercased()
        if let match = known.first(where: { lower.hasPrefix($0.0.lowercased()) }) { return match.1 }
        if let app = NSRunningApplication(processIdentifier: pid), let name = app.localizedName {
            return name.replacingOccurrences(of: " Helper", with: "")
        }
        return bundle.isEmpty ? L("Meeting") : (bundle.split(separator: ".").last.map(String.init) ?? L("Meeting"))
    }

    // MARK: Core Audio

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func processObjects() -> [AudioObjectID] {
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let err = ids.withUnsafeMutableBytes { buf in
            AudioObjectGetPropertyData(system, &addr, 0, nil, &size, buf.baseAddress!)
        }
        return err == noErr ? ids : []
    }

    private static func get<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
        var addr = address(selector)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let err = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, ptr)
        }
        return err == noErr ? value : nil
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let err = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, ptr)
        }
        guard err == noErr, let cf = value?.takeRetainedValue() else { return nil }
        return cf as String
    }
}
