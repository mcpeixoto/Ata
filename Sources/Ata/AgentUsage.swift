#if os(macOS)
import Foundation

/// How much connected AI apps ask, for the daily count: which kind of app, and
/// how many questions. Never a question, an answer or a meeting.
///
/// Each agent runs its own `Ata --mcp`, next to Ata itself, and UserDefaults has
/// no way to add one across processes: two of them would overwrite each other,
/// or put back a counter that `Metrics.sent` had just taken off. So those
/// processes never touch `funnel.*`. They add to one small file under a lock,
/// and only Ata moves it into the funnel, where it also keeps the once-only
/// marks. The file holds names from `Funnel` and numbers, nothing else.
enum AgentUsage {
    static var file: URL { Paths.supportDir.appendingPathComponent("agent-usage.json") }

    /// What the app calls itself in `initialize`, reduced to a kind. The name is not kept.
    static func client(named name: String) -> Funnel.AIClient {
        let name = name.lowercased()
        if name.contains("claude-code") { return .localClaudeCode }
        if name.contains("claude") { return .localClaudeDesktop }
        if name.contains("cursor") { return .localCursor }
        return .other
    }

    /// In the `--mcp` process, after each answer. Only answers that worked, and
    /// only while agents are let in. With sharing off the name is written with a
    /// zero, so the first connection is still known to be over if it comes back on.
    /// Set by Settings' "Test the connection", which is not an AI app.
    static let selfTestFlag = "ATA_AGENT_SELF_TEST"

    static func observe(request: Data, response: Data, defaults: UserDefaults = Pref.d, file: URL = file,
                        environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard environment[selfTestFlag] == nil,
              defaults.bool(forKey: Pref.agentAccess),
              let event = event(request: request, response: response) else { return }
        let amount = Metrics.isOn(defaults) ? 1 : 0
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        withCounts(in: file, create: true, wait: true) { counts in
            counts[event.name] = min(Metrics.maxMeetings, max(0, counts[event.name] ?? 0) + amount)
        }
    }

    private static func event(request: Data, response: Data) -> Funnel? {
        guard let asked = try? JSONSerialization.jsonObject(with: request) as? [String: Any],
              let method = asked["method"] as? String, method == "initialize" || method == "tools/call",
              let answer = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
              let result = answer["result"] as? [String: Any] else { return nil }
        if method == "tools/call" {
            return result["isError"] as? Bool == false ? .agentCalls : nil
        }
        let info = (asked["params"] as? [String: Any])?["clientInfo"] as? [String: Any]
        return .aiConnected(client(named: info?["name"] as? String ?? ""))
    }

    /// In Ata only: moves the file into the funnel and empties it. With sharing
    /// off the counts are dropped and just the once-only marks are kept.
    static func collect(defaults: UserDefaults = Pref.d, file: URL = file) {
        withCounts(in: file, create: false, wait: false) { counts in
            for client in Funnel.AIClient.allCases {
                let event = Funnel.aiConnected(client)
                if let seen = counts[event.name] { Funnel.countOnce(event, shared: seen > 0, defaults: defaults) }
            }
            if let calls = counts[Funnel.agentCalls.name] {
                Funnel.countOnce(.agentFirstCall, shared: calls > 0, defaults: defaults)
                Funnel.count(.agentCalls, times: calls, defaults: defaults)
            }
            counts = [:]
        }
    }

    /// Reads, changes and writes the file while holding its lock. The file is
    /// never replaced or removed, because the lock belongs to it. A file that
    /// can't be opened or read as counts is no counts: this is only statistics.
    private static func withCounts(in file: URL, create: Bool, wait: Bool, _ body: (inout [String: Int]) -> Void) {
        let fd = open(file.path, O_RDWR | O_CLOEXEC | (create ? O_CREAT : 0), 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        if wait {
            guard flock(fd, LOCK_EX) == 0 else { return }
        } else {
            // Ata asks from its main thread: give up after 50 ms and collect next time.
            var tries = 0
            while flock(fd, LOCK_EX | LOCK_NB) != 0 {
                tries += 1
                guard tries < 25 else { return }
                usleep(2_000)
            }
        }
        defer { flock(fd, LOCK_UN) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = (try? handle.readToEnd()) ?? Data()
        let before = (try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]
        var counts = before
        body(&counts)
        guard counts != before, let out = counts.isEmpty ? Data() : try? JSONEncoder().encode(counts) else { return }
        ftruncate(fd, 0)
        _ = out.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) }
    }
}
#endif
