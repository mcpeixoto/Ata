#if os(macOS)
import AppKit
import Foundation

/// An AI app that can read meetings over MCP, by starting Ata with `--mcp`.
enum AgentClient: String, CaseIterable, Identifiable, Sendable {
    case claudeDesktop, claudeCode, cursor, chatGPT, vsCode, lmStudio

    /// The ones Ata can connect by itself. The others are not offered yet.
    static let shipped: [AgentClient] = [.claudeDesktop, .claudeCode, .cursor]

    var id: String { rawValue }

    /// A product name: never translated, so always `Text(verbatim:)`.
    var title: String {
        switch self {
        case .claudeDesktop: return "Claude"
        case .claudeCode: return "Claude Code"
        case .cursor: return "Cursor"
        case .chatGPT: return "ChatGPT"
        case .vsCode: return "VS Code"
        case .lmStudio: return "LM Studio"
        }
    }
}

enum ConnectionState: Equatable, Sendable {
    case notInstalled, notConnected, connected
    /// Connected to a copy of Ata that is not this one.
    case stale(command: String)
    /// Already localized.
    case unreadable(String)
}

enum AgentInstallError: LocalizedError, Equatable {
    case invalidConfig(String)
    case claudeMissing
    case clientRefused(String, String)
    case notOffered

    var errorDescription: String? {
        switch self {
        case .invalidConfig(let path):
            return L("Ata could not read %@. The file is not valid JSON, so nothing was changed.", path)
        case .claudeMissing:
            return L("Ata could not find the claude command. Install Claude Code, then try again.")
        case .clientRefused(let title, let output):
            return L("%@ did not accept the connection: %@", title, output)
        case .notOffered:
            return L("Not installed")
        }
    }
}

/// Everything the installer touches outside itself, so a test never reaches
/// the real home folder or the real `claude`.
struct AgentEnvironment: Sendable {
    var home: URL
    /// What the AI app has to start.
    var executable: String
    /// Is an app with this bundle id on the Mac?
    var appInstalled: @Sendable (String) -> Bool
    var run: @Sendable (URL, [String]) throws -> (status: Int32, output: String)

    static var live: AgentEnvironment {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        return AgentEnvironment(
            home: home,
            executable: Bundle.main.executablePath ?? "Ata",
            appInstalled: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil },
            run: { program, arguments in
                var environment = ProcessInfo.processInfo.environment
                // An app opened from the Finder gets a bare PATH, and a `claude`
                // installed with npm starts `node` from there.
                environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + home.path + "/.local/bin"
                let result = try ChildProcess.run(program, arguments, environment: environment,
                                                  directory: home, mergeErrors: true, timeout: 60)
                return (result.status, String(decoding: result.output, as: UTF8.self))
            })
    }
}

/// Runs a short command to its end. Blocks: never call it on the main thread.
enum ChildProcess {
    static func run(_ program: URL, _ arguments: [String], environment: [String: String]? = nil,
                    directory: URL? = nil, input: Data? = nil, mergeErrors: Bool = false,
                    timeout: TimeInterval) throws -> (status: Int32, output: Data, timedOut: Bool) {
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let directory { process.currentDirectoryURL = directory }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = mergeErrors ? output : FileHandle.nullDevice
        let stdin = input == nil ? nil : Pipe()
        process.standardInput = stdin ?? FileHandle.nullDevice
        try process.run()

        let expired = Expired()
        let killer = DispatchWorkItem {
            guard process.isRunning else { return }
            expired.set()
            process.terminate()
            // A child that ignores SIGTERM would keep the pipe open and the
            // spinner turning forever.
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        defer { killer.cancel() }

        if let input, let handle = stdin?.fileHandleForWriting {
            // A child that died before reading would otherwise kill Ata with SIGPIPE.
            _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
            try? handle.write(contentsOf: input)
            try? handle.close()
        }
        // Read before waiting: a full pipe would block the child for good.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data, expired.value)
    }

    private final class Expired: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        func set() { lock.lock(); flag = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    }
}

/// Work that waits on a file or another program, kept off the main thread and
/// off Swift's small pool of task threads.
enum Blocking {
    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(with: Result(catching: work)) }
        }
    }
}

/// The `{"mcpServers": {"ata": {…}}}` file Claude and Cursor share. Only bytes
/// in, bytes out. Everything that is not `mcpServers.ata` comes out as it went in.
enum JSONServerConfig {
    struct Invalid: Error {}

    static let name = "ata"
    private static let servers = "mcpServers"

    static func upsert(_ data: Data?, command: String) throws -> Data {
        var root = try object(data)
        var all = try serverTable(root)
        let old = all[name] as? [String: Any]
        // What the person added to our entry (an `env`, say) stays. An entry
        // without a command is not ours to extend, so it is replaced.
        var entry = old?["command"] is String ? old ?? [:] : [:]
        entry["command"] = command
        entry["args"] = ["--mcp"]
        if let old, let data, (old as NSDictionary).isEqual(to: entry) { return data }
        all[name] = entry
        root[servers] = all
        return try encode(root)
    }

    static func remove(_ data: Data?) throws -> Data {
        var root = try object(data)
        var all = try serverTable(root)
        if all.removeValue(forKey: name) == nil, let data { return data }
        if root[servers] != nil { root[servers] = all }
        return try encode(root)
    }

    static func command(in data: Data?) throws -> String? {
        (try serverTable(object(data))[name] as? [String: Any])?["command"] as? String
    }

    static func hasEntry(in data: Data?) throws -> Bool {
        try serverTable(object(data))[name] != nil
    }

    private static func object(_ data: Data?) throws -> [String: Any] {
        guard let data, !data.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) else { return [:] }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Invalid() }
        return root
    }

    private static func serverTable(_ root: [String: Any]) throws -> [String: Any] {
        guard let value = root[servers] else { return [:] }
        guard let table = value as? [String: Any] else { throw Invalid() }
        return table
    }

    private static func encode(_ root: [String: Any]) throws -> Data {
        let out = try JSONSerialization.data(withJSONObject: shortNumbers(root),
                                             options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // Someone else's file. Nothing is written unless it reads back the same.
        guard let back = try? object(out), (back as NSDictionary).isEqual(to: root) else { throw Invalid() }
        return out
    }

    /// `JSONSerialization` writes 0.1 as 0.10000000000000001. The same number,
    /// but not what the person's file said; a decimal prints as it was.
    private static func shortNumbers(_ value: Any) -> Any {
        switch value {
        case let table as [String: Any]: return table.mapValues(shortNumbers)
        case let list as [Any]: return list.map(shortNumbers)
        case let number as NSNumber where CFGetTypeID(number) == CFNumberGetTypeID() && CFNumberIsFloatType(number):
            let decimal = NSDecimalNumber(string: "\(number.doubleValue)", locale: Locale(identifier: "en_US_POSIX"))
            return decimal.doubleValue == number.doubleValue ? decimal : number
        default: return value
        }
    }
}

/// `~/.codex/config.toml`, which the ChatGPT app also reads. Not offered yet.
enum CodexConfig {
    /// Replaces the `[mcp_servers.ata]` table, or adds it at the end. Works on
    /// the text: there is no TOML parser here, and every other line has to stay.
    static func upsert(_ toml: String, command: String) -> String {
        let table = ["[mcp_servers.ata]", "command = \"\(escaped(command))\"", "args = [\"--mcp\"]"]
        var lines = toml.components(separatedBy: "\n")
        let isOurs: (String) -> Bool = {
            $0.range(of: #"^\s*\[\s*mcp_servers\s*\.\s*"?ata"?\s*\]\s*(#.*)?$"#, options: .regularExpression) != nil
        }
        if let start = lines.firstIndex(where: isOurs) {
            var end = lines[(start + 1)...].firstIndex {
                $0.trimmingCharacters(in: .whitespaces).hasPrefix("[")
            } ?? lines.endIndex
            // Blank lines and comments above the next table belong to that table.
            while end > start + 1 {
                let line = lines[end - 1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard line.isEmpty || line.hasPrefix("#") else { break }
                end -= 1
            }
            lines.replaceSubrange(start..<end, with: table)
            return lines.joined(separator: "\n")
        }
        let body = table.joined(separator: "\n") + "\n"
        if toml.isEmpty { return body }
        return toml + (toml.hasSuffix("\n") ? "\n" : "\n\n") + body
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}

/// Connects Ata to the AI apps on this Mac, and takes it out again.
enum AgentInstall {
    static let claudeDesktopBundle = "com.anthropic.claudefordesktop"
    static let cursorBundle = "com.todesktop.230313mzl4w4u92"

    static func state(of client: AgentClient, in env: AgentEnvironment) -> ConnectionState {
        guard isInstalled(client, in: env), let config = config(of: client, in: env) else { return .notInstalled }
        do {
            let command: String?
            do { command = try JSONServerConfig.command(in: contents(of: config)) } catch is JSONServerConfig.Invalid {
                throw AgentInstallError.invalidConfig(config.path)
            }
            guard let command else { return .notConnected }
            return command == env.executable ? .connected : .stale(command: command)
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }

    static func connect(_ client: AgentClient, in env: AgentEnvironment) throws {
        guard let config = config(of: client, in: env) else { throw AgentInstallError.notOffered }
        guard client == .claudeCode else {
            return try writeConfig(url: config) { try JSONServerConfig.upsert($0, command: env.executable) }
        }
        let claude = try claudeCommand(in: env)
        try backUpBeforeClaude(config)
        let previous = try? JSONServerConfig.command(in: contents(of: config))
        // `add` refuses a name that exists. Nothing to remove is fine too.
        _ = try env.run(claude, ["mcp", "remove", "--scope", "user", JSONServerConfig.name])
        do {
            try check(client, env.run(claude, ["mcp", "add", "--scope", "user", JSONServerConfig.name,
                                               "--", env.executable, "--mcp"]))
        } catch {
            // A failed add must not leave the person with less than they had.
            if let previous {
                _ = try? env.run(claude, ["mcp", "add", "--scope", "user", JSONServerConfig.name,
                                          "--", previous, "--mcp"])
            }
            throw error
        }
    }

    static func disconnect(_ client: AgentClient, in env: AgentEnvironment) throws {
        guard let config = config(of: client, in: env) else { throw AgentInstallError.notOffered }
        // No file, or no Ata in it: there is nothing to take out.
        guard try contents(of: config) != nil else { return }
        guard client == .claudeCode else {
            return try writeConfig(url: config) { try JSONServerConfig.remove($0) }
        }
        let claude = try claudeCommand(in: env)
        guard try backUpBeforeClaude(config) else { return }
        try check(client, env.run(claude, ["mcp", "remove", "--scope", "user", JSONServerConfig.name]))
    }

    static func claudeBinary(home: URL, exists: (String) -> Bool) -> URL? {
        let candidates = [
            home.path + "/.local/bin/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            home.path + "/.claude/local/claude",
            home.path + "/.npm-global/bin/claude",
            home.path + "/.bun/bin/claude",
        ]
        return candidates.first(where: exists).map { URL(fileURLWithPath: $0) }
    }

    // MARK: Where things are

    private static func config(of client: AgentClient, in env: AgentEnvironment) -> URL? {
        switch client {
        case .claudeDesktop:
            return env.home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
        case .claudeCode: return env.home.appendingPathComponent(".claude.json")
        case .cursor: return env.home.appendingPathComponent(".cursor/mcp.json")
        case .chatGPT, .vsCode, .lmStudio: return nil
        }
    }

    private static func isInstalled(_ client: AgentClient, in env: AgentEnvironment) -> Bool {
        switch client {
        case .claudeDesktop: return env.appInstalled(claudeDesktopBundle)
        case .claudeCode: return (try? claudeCommand(in: env)) != nil
        case .cursor:
            return FileManager.default.fileExists(atPath: env.home.appendingPathComponent(".cursor").path)
                || env.appInstalled(cursorBundle)
        case .chatGPT, .vsCode, .lmStudio: return false
        }
    }

    // MARK: Claude Code

    private static func claudeCommand(in env: AgentEnvironment) throws -> URL {
        guard let claude = claudeBinary(home: env.home, exists: FileManager.default.isExecutableFile(atPath:)) else {
            throw AgentInstallError.claudeMissing
        }
        return claude
    }

    /// `claude` edits its own file. A file it cannot parse is not handed to it,
    /// because it may start over from an empty one. True when Ata is in the file.
    @discardableResult
    private static func backUpBeforeClaude(_ config: URL) throws -> Bool {
        guard let data = try contents(of: config) else { return false }
        do {
            guard try JSONServerConfig.hasEntry(in: data) else {
                try backUp(data, of: realFile(config))
                return false
            }
        } catch is JSONServerConfig.Invalid {
            throw AgentInstallError.invalidConfig(config.path)
        }
        try backUp(data, of: realFile(config))
        return true
    }

    private static func check(_ client: AgentClient, _ result: (status: Int32, output: String)) throws {
        guard result.status != 0 else { return }
        throw AgentInstallError.clientRefused(
            client.title, result.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: Files

    /// Changes someone else's config: a copy first, then the new file swapped
    /// in whole. Any error leaves the original as it was.
    static func writeConfig(url: URL, transform: (Data?) throws -> Data) throws {
        let file = realFile(url)
        // The app may save its own settings while this runs. Its version wins,
        // and the change is made again on top of it.
        for _ in 0..<5 {
            let before = try contents(of: file)
            let after: Data
            do { after = try transform(before) } catch is JSONServerConfig.Invalid {
                throw AgentInstallError.invalidConfig(url.path)
            }
            if after == before { return }
            if let before {
                guard FileManager.default.isWritableFile(atPath: file.path) else {
                    throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: file.path])
                }
                try backUp(before, of: file)
            } else {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
            }
            if try swapIn(after, at: file, like: file, expecting: before) { return }
        }
        throw POSIXError(.EBUSY)
    }

    static func backupURL(of file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent + ".ata-backup")
    }

    private static func backUp(_ data: Data, of file: URL) throws {
        try swapIn(data, at: backupURL(of: file), like: file, expecting: nil, check: false)
    }

    /// Nil only when there is no file. One that cannot be read is an error,
    /// never an empty config.
    private static func contents(of url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    /// Follows a symlink (dotfiles) by hand, so the link stays a link even when
    /// its target does not exist yet.
    private static func realFile(_ url: URL) -> URL {
        var path = url.path
        for _ in 0..<32 {
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { break }
            path = target.hasPrefix("/") ? target : (path as NSString).deletingLastPathComponent + "/" + target
        }
        return URL(fileURLWithPath: path)
    }

    /// Writes beside `destination` and renames over it. These files can hold
    /// tokens, so the new one is private until it has the permissions of `model`.
    /// False when `destination` is no longer `expecting`.
    @discardableResult
    private static func swapIn(_ data: Data, at destination: URL, like model: URL,
                               expecting: Data?, check: Bool = true) throws -> Bool {
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".ata-\(UUID().uuidString).tmp")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw posixError() }
        var swapped = false
        defer { if !swapped { unlink(temporary.path) } }
        do {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            try handle.write(contentsOf: data)
            var info = stat()
            if stat(model.path, &info) == 0 {
                copyfile(model.path, temporary.path, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR))
                guard fchmod(fd, info.st_mode & 0o7777) == 0 else { throw posixError() }
            }
            try handle.synchronize()
        }
        if check, try contents(of: destination) != expecting { return false }
        guard rename(temporary.path, destination.path) == 0 else { throw posixError() }
        swapped = true
        return true
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
#endif
