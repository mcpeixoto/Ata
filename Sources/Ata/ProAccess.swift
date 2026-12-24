import Combine
import Foundation

/// What an Ata Pro subscription unlocks, beyond the free minutes. Free features
/// stay free; these are the ones a lock is allowed to cover.
enum ProFeature: String, CaseIterable {
    case askMeetings
    case customTemplates
    case documentExport

    var title: String {
        switch self {
        case .askMeetings: return L("Ask all your meetings")
        case .customTemplates: return L("Your own summary formats")
        case .documentExport: return L("Export a meeting as a document")
        }
    }

    /// Runs on Apple Intelligence, which many iPhones that run Ata don't have.
    var needsAppleIntelligence: Bool {
        switch self {
        case .askMeetings, .customTemplates: return true
        case .documentExport: return false
        }
    }

    /// The feature that opened the paywall first, then the rest in `allCases` order.
    /// Nil keeps that order, so a paywall opened from Settings does not reshuffle.
    /// `appleIntelligence` false leaves out what this device could never run.
    static func lines(highlighted: ProFeature?, appleIntelligence: Bool = true) -> [ProFeature] {
        let all = allCases.filter { appleIntelligence || !$0.needsAppleIntelligence }
        guard let highlighted, all.contains(highlighted) else { return all }
        return [highlighted] + all.filter { $0 != highlighted }
    }
}

/// A paid plan. Monthly and yearly are the App Store subscription; lifetime is
/// the Mac licence. The iPhone never offers the licence (App Review 3.1.1).
enum Plan: String, CaseIterable {
    case monthly
    case yearly
    case lifetime
}

/// Whether this device is Pro, from whichever source has said so. The iPhone
/// pushes StoreKit in; the Mac reads the phone's mirror (and, later, a licence).
/// A nudge, not a lock: the Mac app is open source.
@MainActor
final class ProAccess: ObservableObject {
    static let shared = ProAccess()

    enum Source: Hashable {
        case storeKit
        case iCloudMirror
        case licence
    }

    @Published private(set) var isPro = false

    /// Pro is one switch. `feature` is which control asked; none of them unlocks alone.
    func allows(_ feature: ProFeature) -> Bool { isPro }

    @Published private(set) var sources: Set<Source> = []
    /// When the StoreKit entitlement ends, if it has an end. Nil while the
    /// cached "Pro" flag is all we know, and when it is not Pro.
    @Published private(set) var storeKitExpires: Date?

    func setStoreKit(active: Bool, expires: Date?) {
        if active {
            sources.insert(.storeKit)
            storeKitExpires = expires
        } else {
            sources.remove(.storeKit)
            storeKitExpires = nil
        }
        publish()
        #if os(iOS)
        // A launch that only has the cached flag calls this with no date. `0`
        // on the mirror means "not Pro", so that call must not publish it; the
        // refresh that knows the real expiration writes the mirror.
        guard !Snapshots.rendering, !active || expires != nil else { return }
        ProMirror.write(proUntil: active ? expires : nil)
        #endif
    }

    func setMirror(active: Bool) {
        if active {
            sources.insert(.iCloudMirror)
        } else {
            sources.remove(.iCloudMirror)
        }
        publish()
    }

    /// A Mac licence. The iPhone never calls this (App Review 3.1.1).
    func setLicence(active: Bool) {
        if active {
            sources.insert(.licence)
        } else {
            sources.remove(.licence)
        }
        publish()
    }

    /// Any source is enough. On the Mac the ones that get set are the iCloud
    /// mirror and the licence; StoreKit stays in the set so a source that was
    /// recorded is not dropped.
    private func publish() {
        isPro = !sources.isEmpty
    }

    #if os(macOS)
    private var mirrorObserver: NSObjectProtocol?

    /// Reads `proUntil` now, and again whenever iCloud says another device wrote it.
    /// An ad-hoc build has no ubiquity entitlement: the read is 0 and this stays off.
    func start() {
        setMirror(active: ProMirror.isActive())
        guard mirrorObserver == nil else { return }
        mirrorObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: NSUbiquitousKeyValueStore.default,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.setMirror(active: ProMirror.isActive())
            }
        }
    }
    #endif
}

/// The iPhone writes `proUntil` (epoch seconds, or `0` when not Pro) into the
/// iCloud key-value store. The Mac only reads it, and treats Pro as still on
/// for three days after that instant: the phone rewrites the key only when it
/// is opened. An ad-hoc Mac build has no ubiquity entitlement; the store then
/// reads as 0 and this stays off, and it does not crash.
enum ProMirror {
    static let key = "proUntil"
    /// Three days, in seconds. The grace is `now < proUntil + grace`.
    static let grace: TimeInterval = 3 * 24 * 60 * 60

    /// What `read` sees. The app reads iCloud; tests hand back a fixed epoch.
    static var epoch: () -> Double = {
        NSUbiquitousKeyValueStore.default.double(forKey: key)
    }

    /// iPhone only. The Mac never writes this key.
    static func write(proUntil: Date?) {
        #if os(iOS)
        let store = NSUbiquitousKeyValueStore.default
        store.set(proUntil?.timeIntervalSince1970 ?? 0, forKey: key)
        store.synchronize()
        #endif
    }

    /// The entitlement's expiration, or nil when the stored value is missing,
    /// `0` (not Pro) or negative.
    static func read() -> Date? {
        let value = epoch()
        guard value > 0 else { return nil }
        return Date(timeIntervalSince1970: value)
    }

    static func isActive(now: Date = Date()) -> Bool {
        guard let until = read() else { return false }
        return now < until.addingTimeInterval(grace)
    }
}
