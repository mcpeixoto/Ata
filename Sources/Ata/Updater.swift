import AppKit
import Foundation

/// Checks GitHub Releases for a newer tag and installs it.
///
/// Releases are signed with the developer's Developer ID and notarized by Apple.
/// Before anything is swapped in, the downloaded app is verified with
/// `codesign` and `spctl`, and its Team ID is compared to the running app's —
/// so a tampered or re-signed download is refused even if the download itself
/// was intercepted.
/// Installing replaces the running app and relaunches it. Not while a recording
/// or a transcription is under way, and not while a meeting just stopped is still
/// being filed: that quit is answered later, and the installer calls it from a task.
enum UpdateInstall {
    static func allowed(recording: Bool, transcribing: Bool, finishing: Bool) -> Bool {
        !recording && !transcribing && !finishing
    }

    /// A refusal puts the offer back, rather than reporting a failed install.
    static func refused(version: String, notes: String) -> Updater.State {
        .available(version: version, notes: notes)
    }
}

@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum State: Equatable {
        case idle
        case checking
        case available(version: String, notes: String)
        case downloading(Double)
        case installing
        case upToDate
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastCheck: Date?

    /// Where release metadata comes from. Overridable so a fork only has to
    /// change `Pref.updateFeed` (or the Info.plist) rather than the code.
    private var feedURL: URL {
        if let custom = Pref.d.string(forKey: Pref.updateFeed), let url = URL(string: custom), !custom.isEmpty {
            return url
        }
        let repo = Bundle.main.object(forInfoDictionaryKey: "AtaRepository") as? String ?? "mcpeixoto/Ata"
        return URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
    }

    var releasesPage: URL {
        let repo = Bundle.main.object(forInfoDictionaryKey: "AtaRepository") as? String ?? "mcpeixoto/Ata"
        return URL(string: "https://github.com/\(repo)/releases")!
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private var downloader: Downloader?
    private var pendingFallback: URLRequest?
    private var pendingAsset: URL?
    /// Kept while a download is in progress, so a refusal can put the offer back.
    private var offer: (version: String, notes: String)?

    // MARK: - Checking

    /// Called at launch and once a day after that, when the user has automatic
    /// checks on. Silent: it only moves `state` to `.available`.
    func checkInBackground() {
        guard Pref.d.bool(forKey: Pref.autoUpdate) else { return }
        if let last = lastCheck, Date().timeIntervalSince(last) < 23 * 3600 { return }
        check(silent: true)
    }

    func check(silent: Bool = false) {
        guard canCheck else { return }
        state = .checking
        Task {
            do {
                let release = try await fetchLatest()
                lastCheck = Date()
                guard let release else {
                    state = silent ? .idle : .upToDate
                    return
                }
                if Self.isNewer(release.version, than: Self.currentVersion), release.asset != nil {
                    pendingAsset = release.asset
                    offer = (release.version, release.notes)
                    pendingFallback = release.fallback
                    state = .available(version: release.version, notes: release.notes)
                    if silent { Notifier.shared.updateAvailable(version: release.version) }
                } else {
                    pendingAsset = nil
                    offer = nil
                    pendingFallback = nil
                    state = silent ? .idle : .upToDate
                }
            } catch {
                state = silent ? .idle : .failed(error.localizedDescription)
            }
        }
    }

    /// Whether another check may start. Being up to date, or having failed, is
    /// never a reason to refuse one: only a check already running, or an
    /// install in progress, is.
    var canCheck: Bool { Self.canCheck(in: state) }

    static func canCheck(in state: State) -> Bool {
        switch state {
        case .checking, .downloading, .installing: return false
        case .idle, .upToDate, .available, .failed: return true
        }
    }

    private var isDownloading: Bool {
        switch state {
        case .downloading, .installing: return true
        default: return false
        }
    }

    private struct Release {
        let version: String
        let notes: String
        let asset: URL?
        let fallback: URLRequest?
    }

    private func fetchLatest() async throws -> Release? {
        var req = URLRequest(url: feedURL)
        // GitHub lets its release metadata be cached for a minute. Someone who
        // clicks "check again" because a release just landed means now, so the
        // cache is skipped rather than answering from it.
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Ata/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil } // no releases published yet
        guard (200..<300).contains(code) else {
            throw NSError(domain: "Ata.Updater", code: code, userInfo: [
                NSLocalizedDescriptionKey: L("Could not reach the update server (HTTP %d).", code),
            ])
        }
        let payload = try JSONDecoder().decode(GitHubRelease.self, from: data)
        if payload.draft == true || payload.prerelease == true { return nil }
        let asset = payload.zipAsset
        return Release(version: Self.normalize(payload.tag_name),
                       notes: payload.body ?? "",
                       asset: asset.flatMap { URL(string: $0.browser_download_url) },
                       fallback: asset?.apiRequest)
    }

    struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
            let url: String?

            /// The same file through the API, which only hands over the bytes
            /// when asked for them this way.
            var apiRequest: URLRequest? {
                guard var request = url.flatMap(URL.init(string:)).map({ URLRequest(url: $0) }) else { return nil }
                request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
                return request
            }
        }
        let tag_name: String
        let body: String?
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]

        var zipAsset: Asset? { assets.first { $0.name.lowercased().hasSuffix(".zip") } }
    }

    // MARK: - Versions

    nonisolated static func normalize(_ tag: String) -> String {
        tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
    }

    /// Numeric compare of dot-separated versions, so 2.10 > 2.9.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let lhs = a.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
        let rhs = b.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
        for i in 0..<max(lhs.count, rhs.count) {
            let l = i < lhs.count ? lhs[i] : 0
            let r = i < rhs.count ? rhs[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    // MARK: - Installing

    func installUpdate() {
        guard let asset = pendingAsset, !isDownloading else { return }
        // Installing restarts the app. A recording or a transcription would be
        // cut off; a meeting still being filed deadlocks the quit this asks for.
        guard Self.installAllowed(on: AppStore.shared) else {
            keepOffer()
            return
        }
        state = .downloading(0)
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("Ata-update-\(UUID().uuidString).zip")

        let d = Downloader(dest: dest, fallback: pendingFallback) { [weak self] p in
            Task { @MainActor in
                guard let self, self.isDownloading else { return }
                self.state = .downloading(p)
            }
        } completion: { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.state = .failed(error.localizedDescription)
                    try? FileManager.default.removeItem(at: dest)
                    return
                }
                await self.swapIn(zip: dest)
            }
        }
        downloader = d
        d.start(asset)
    }

    private func swapIn(zip: URL) async {
        state = .installing
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("Ata-update-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: zip)
            try? FileManager.default.removeItem(at: work)
        }

        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            try await run("/usr/bin/ditto", ["-xk", zip.path, work.path])

            guard let app = try FileManager.default
                .contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "app" }) else {
                throw NSError(domain: "Ata.Updater", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: L("The download did not contain an app."),
                ])
            }

            try await verify(app)
            try checkMinimumSystem(of: app)

            // A meeting may have started while this downloaded; never restart under it.
            guard Self.installAllowed(on: AppStore.shared) else {
                keepOffer()
                return
            }

            // Replace the running bundle, then relaunch from the new copy.
            let installed = URL(fileURLWithPath: Bundle.main.bundlePath)
            let backup = installed.deletingLastPathComponent()
                .appendingPathComponent("Ata.app.old-\(UUID().uuidString)")
            try? FileManager.default.removeItem(at: backup)
            try FileManager.default.moveItem(at: installed, to: backup)
            do {
                try FileManager.default.copyItem(at: app, to: installed)
            } catch {
                // Put the working app back before giving up.
                try? FileManager.default.removeItem(at: installed)
                try? FileManager.default.moveItem(at: backup, to: installed)
                throw error
            }
            relaunch(installed, backup: backup)
        } catch {
            NSLog("Ata: update failed: \(error)")
            state = .failed(L("The update could not be installed, and Ata is unchanged. Try again, or download it from the releases page."))
        }
    }

    /// Refuses anything that is not a notarized build from the same team as the
    /// app that is running.
    private func verify(_ app: URL) async throws {
        try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])

        let assessment = try? await output("/usr/sbin/spctl", ["-a", "-vv", "-t", "install", app.path])
        let notarized = (assessment ?? "").contains("accepted")
        guard notarized else {
            throw NSError(domain: "Ata.Updater", code: 2, userInfo: [
                NSLocalizedDescriptionKey: L("The downloaded update is not notarized by Apple. Nothing was installed."),
            ])
        }

        let newTeam = try await teamID(of: app)
        let ownTeam = try await teamID(of: URL(fileURLWithPath: Bundle.main.bundlePath))
        guard let newTeam, let ownTeam, newTeam == ownTeam else {
            throw NSError(domain: "Ata.Updater", code: 3, userInfo: [
                NSLocalizedDescriptionKey: L("The downloaded update is signed by a different developer. Nothing was installed."),
            ])
        }
    }

    private func teamID(of app: URL) async throws -> String? {
        let text = try await output("/usr/bin/codesign", ["-dv", "--verbose=4", app.path])
        guard let line = text.split(separator: "\n").first(where: { $0.hasPrefix("TeamIdentifier=") }) else {
            return nil
        }
        let value = line.replacingOccurrences(of: "TeamIdentifier=", with: "").trimmingCharacters(in: .whitespaces)
        return value == "not set" ? nil : value
    }

    private func relaunch(_ app: URL, backup: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", Self.relaunchScript(app: app.path, backup: backup.path, trial: UpdateTrial.file)]
        UpdateTrial.handingOver = true
        do {
            try p.run()
        } catch {
            // Nothing would bring Ata back, so don't leave. Next launch runs the new copy.
            NSLog("Ata: could not schedule the relaunch: \(error)")
            UpdateTrial.handingOver = false
            try? FileManager.default.removeItem(at: backup)
            state = .failed(L("The update is installed. Quit Ata and open it again to finish."))
            return
        }
        NSApp.terminate(nil)
    }

    /// Runs after Ata has quit, which is the only moment a build that won't start
    /// can still be undone: the new copy gets `settle` seconds to be running, or to
    /// have been quit by the person (`UpdateTrial`), and otherwise the old one goes
    /// back. The old one is only thrown away once the new one has run.
    ///
    /// Only the app itself counts as running. An `--mcp` child an agent started
    /// before the update has the same path and outlives it, whatever the new copy does.
    nonisolated static func relaunchScript(app: String, backup: String, open: String = "/usr/bin/open",
                                           settle: Int = 20, trial: URL? = nil) -> String {
        let a = shellQuoted(app), b = shellQuoted(backup), o = shellQuoted(open)
        let mark = trial.map {
            "/bin/mkdir -p \(shellQuoted($0.deletingLastPathComponent().path)); trial=\(shellQuoted($0.path))"
        } ?? "trial="
        return """
        bin=\(shellQuoted(app + "/Contents/MacOS/Ata"))
        running() {
          /bin/ps -xww -o command= | while IFS= read -r line; do
            case "$line " in
              "$bin "*|"/private$bin "*)
                case "$line " in
                  *" --mcp "*) ;;
                  *) echo yes ;;
                esac ;;
            esac
          done
        }
        sleep 1
        \(mark)
        marked=no
        [ -n "$trial" ] && /usr/bin/touch "$trial" && marked=yes
        \(o) \(a) --args \(LaunchWindow.quietArgument)
        sleep \(settle)
        if [ -n "$(running)" ] || { [ $marked = yes ] && [ ! -e "$trial" ]; }; then
          /bin/rm -rf \(b)
        else
          /bin/rm -rf \(a)
          /bin/mv \(b) \(a)
          \(o) \(a) --args \(LaunchWindow.quietArgument)
        fi
        [ -z "$trial" ] || /bin/rm -f "$trial"
        """
    }

    nonisolated private static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - Process helpers

    @discardableResult
    nonisolated private func run(_ path: String, _ args: [String]) async throws -> String {
        try await output(path, args)
    }

    /// Refuses a release that needs a newer macOS than this Mac has: swapped in,
    /// it would simply never launch again.
    private func checkMinimumSystem(of app: URL) throws {
        let plist = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let minimum = plist?["LSMinimumSystemVersion"] as? String else { return }
        let parts = minimum.split(separator: ".").map { Int($0) ?? 0 }
        let needed = OperatingSystemVersion(majorVersion: parts.first ?? 0,
                                            minorVersion: parts.count > 1 ? parts[1] : 0,
                                            patchVersion: parts.count > 2 ? parts[2] : 0)
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(needed) else {
            throw NSError(domain: "Ata.Updater", code: 4, userInfo: [
                NSLocalizedDescriptionKey: L("This update needs macOS %@ or later. Nothing was installed.", minimum),
            ])
        }
    }

    /// Runs a command-line tool off the main thread (spctl can take seconds and
    /// talks to the network) and returns what it printed.
    nonisolated private func output(_ path: String, _ args: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
          DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            // Read before waiting so a chatty tool cannot fill the pipe and deadlock.
            do {
                try p.run()
            } catch {
                cont.resume(throwing: error)
                return
            }
            // A tool that hangs (spctl waits on the network) would leave the update
            // "installing" for good. Ended, it reads as a failure like any other.
            DispatchQueue.global().asyncAfter(deadline: .now() + 120) { if p.isRunning { p.terminate() } }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self)
            if p.terminationStatus == 0 {
                cont.resume(returning: text)
            } else {
                let tail = text.split(separator: "\n").suffix(3).joined(separator: " ")
                cont.resume(throwing: NSError(domain: "Ata.Updater", code: Int(p.terminationStatus), userInfo: [
                    NSLocalizedDescriptionKey: tail.isEmpty
                        ? L("%@ failed with code %d", (path as NSString).lastPathComponent, p.terminationStatus)
                        : tail,
                ]))
            }
          }
        }
    }

    func dismiss() {
        state = .idle
    }

    /// The offer stays on screen: the download can wait until Ata is idle.
    private func keepOffer() {
        guard let offer else { return }
        state = UpdateInstall.refused(version: offer.version, notes: offer.notes)
    }

    private static func installAllowed(on store: AppStore) -> Bool {
        UpdateInstall.allowed(recording: store.phase != .idle,
                              transcribing: store.transcribingID != nil,
                              finishing: store.isFinishing)
    }

    // MARK: - Command line

    /// `Ata --update-now`: check, and install if there is something newer,
    /// without any UI. Exits 0 when already up to date; on success the app is
    /// replaced and relaunched as usual. Handy for scripting, and the way the
    /// updater is tested end to end.
    static var commandLineRequested: Bool { CommandLine.arguments.contains("--update-now") }

    func runFromCommandLine() {
        func say(_ s: String) { print("Ata updater: \(s)"); fflush(stdout) }
        say("running \(Self.currentVersion), checking \(feedURL.absoluteString)")
        Pref.d.set(true, forKey: Pref.autoUpdate)
        check()
        Task { @MainActor in
            var reported = ""
            while true {
                let line: String
                switch state {
                case .idle, .checking: line = "checking…"
                case .upToDate:
                    say("already up to date")
                    exit(0)
                case .available(let version, _):
                    line = "found \(version), installing"
                    installUpdate()
                case .downloading(let p): line = "downloading \(Int(p * 100) / 10 * 10)%"
                case .installing: line = "verifying and installing"
                case .failed(let message):
                    say("failed: \(message)")
                    exit(1)
                }
                if line != reported { say(line); reported = line }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }
}

/// Tells the relaunch script that a new version which is no longer running was
/// quit, not crashed. The script leaves a file before it opens the new copy, and
/// an orderly quit takes it away. A crash can't.
enum UpdateTrial {
    static let file = Paths.supportDir.appendingPathComponent("update-trial")
    /// This copy is the old one, quitting to make room: the file isn't about it.
    @MainActor static var handingOver = false

    @MainActor static func quitCleanly(_ file: URL = file) {
        guard !handingOver else { return }
        try? FileManager.default.removeItem(at: file)
    }
}
