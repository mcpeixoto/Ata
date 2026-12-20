@testable import Ata
import XCTest

/// Connecting Ata to the AI apps edits files that belong to them. Everything
/// here runs in a temporary home, with a `claude` that only writes down what it
/// was asked.
final class AgentInstallTests: XCTestCase {
    private var home: URL!
    private let executable = "/Applications/Ata.app/Contents/MacOS/Ata"
    private let claudeConfig = "Library/Application Support/Claude/claude_desktop_config.json"

    override func setUpWithError() throws {
        try super.setUpWithError()
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ata-agent-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
        try super.tearDownWithError()
    }

    private final class Calls: @unchecked Sendable {
        var list: [(program: String, arguments: [String])] = []
    }

    private func environment(installed: Bool = true, calls: Calls = Calls(),
                             status: @escaping @Sendable ([String]) -> Int32 = { _ in 0 }) -> AgentEnvironment {
        AgentEnvironment(home: home, executable: executable, appInstalled: { _ in installed },
                         run: { program, arguments in
                             calls.list.append((program.path, arguments))
                             return (status(arguments), " said no \n")
                         })
    }

    @discardableResult
    private func write(_ text: String, to path: String, mode: Int = 0o644) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url
    }

    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func json(at url: URL) throws -> [String: Any] { try json(Data(contentsOf: url)) }

    private func mode(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
    }

    private func installFakeClaude() throws {
        try write("#!/bin/sh\n", to: ".local/bin/claude", mode: 0o755)
    }

    // MARK: JSON

    private let busy = """
    {
      "globalShortcut": "Alt+Space",
      "scale": 0.1, "tiny": 1.5e-300, "minus": -12.75,
      "big": 9007199254740993,
      "on": true, "one": 1, "nothing": null,
      "path": "a/b", "name": "Reunião 🎙",
      "preferences": {"list": [1, 2.5, "x", false, {}], "deep": {"k": []}},
      "mcpServers": {
        "other": {"command": "node", "args": ["server.js"], "env": {"KEY": "v"}},
        "web": {"url": "https://example.com/mcp", "headers": {"A": "b"}}
      }
    }
    """

    func testUpsertKeepsEverythingElse() throws {
        let out = try JSONServerConfig.upsert(Data(busy.utf8), command: executable)
        var after = try json(out)
        var servers = try XCTUnwrap(after["mcpServers"] as? [String: Any])
        let ata = try XCTUnwrap(servers.removeValue(forKey: "ata") as? [String: Any])
        XCTAssertEqual(ata["command"] as? String, executable)
        XCTAssertEqual(ata["args"] as? [String], ["--mcp"])
        after["mcpServers"] = servers
        XCTAssertEqual(after as NSDictionary, try json(Data(busy.utf8)) as NSDictionary)

        let text = String(decoding: out, as: UTF8.self)
        XCTAssertTrue(text.contains("\"scale\" : 0.1,"), text)
        XCTAssertTrue(text.contains("-12.75"))
        XCTAssertTrue(text.contains("9007199254740993"))
        XCTAssertTrue(text.contains("\"on\" : true"))
        XCTAssertTrue(text.contains("\"one\" : 1"))
        XCTAssertTrue(text.contains("https://example.com/mcp"), "slashes stay readable")
    }

    func testUpsertCreatesMcpServersWhenMissing() throws {
        let out = try json(JSONServerConfig.upsert(Data(#"{"preferences": {"a": 1}}"#.utf8), command: executable))
        XCTAssertNotNil(out["preferences"])
        XCTAssertNotNil((out["mcpServers"] as? [String: Any])?["ata"])
    }

    func testEmptyFileCountsAsEmptyObject() throws {
        for data in [nil, Data(), Data(" \n\t".utf8)] {
            XCTAssertNil(try JSONServerConfig.command(in: data))
            let out = try JSONServerConfig.upsert(data, command: executable)
            XCTAssertEqual(try JSONServerConfig.command(in: out), executable)
        }
    }

    func testRepairKeepsWhatWasAddedToOurEntry() throws {
        let old = #"{"mcpServers": {"ata": {"command": "/old/Ata", "args": [], "env": {"A": "b"}}}}"#
        let out = try json(JSONServerConfig.upsert(Data(old.utf8), command: executable))
        let ata = try XCTUnwrap((out["mcpServers"] as? [String: Any])?["ata"] as? [String: Any])
        XCTAssertEqual(ata["env"] as? [String: String], ["A": "b"])
        XCTAssertEqual(ata["command"] as? String, executable)
        XCTAssertEqual(ata["args"] as? [String], ["--mcp"])
    }

    // MARK: Files

    func testInvalidJSONThrowsAndLeavesTheFileUntouched() throws {
        let env = environment()
        for bad in ["{ \"mcpServers\": {", "// comment\n{}", "[]", #"{"mcpServers": []}"#, #"{"mcpServers": null}"#] {
            let url = try write(bad, to: claudeConfig)
            XCTAssertThrowsError(try AgentInstall.connect(.claudeDesktop, in: env), bad) {
                XCTAssertEqual($0 as? AgentInstallError, .invalidConfig(url.path))
            }
            XCTAssertThrowsError(try AgentInstall.disconnect(.claudeDesktop, in: env), bad)
            XCTAssertEqual(try Data(contentsOf: url), Data(bad.utf8))
            guard case .unreadable(let message) = AgentInstall.state(of: .claudeDesktop, in: env) else {
                return XCTFail("\(bad) should be unreadable")
            }
            XCTAssertTrue(message.contains(url.path))
        }
    }

    func testAnUnreadableFileIsNotAnEmptyOne() throws {
        let url = try write(busy, to: claudeConfig, mode: 0)
        XCTAssertThrowsError(try AgentInstall.connect(.claudeDesktop, in: environment()))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        XCTAssertEqual(try Data(contentsOf: url), Data(busy.utf8))
    }

    func testAReadOnlyFileIsLeftAlone() throws {
        let url = try write(busy, to: claudeConfig, mode: 0o444)
        XCTAssertThrowsError(try AgentInstall.connect(.claudeDesktop, in: environment()))
        XCTAssertEqual(try Data(contentsOf: url), Data(busy.utf8))
    }

    func testABackupIsWrittenBeforeTheChange() throws {
        let url = try write(busy, to: claudeConfig, mode: 0o600)
        try AgentInstall.connect(.claudeDesktop, in: environment())
        let backup = AgentInstall.backupURL(of: url)
        XCTAssertEqual(backup.lastPathComponent, "claude_desktop_config.json.ata-backup")
        XCTAssertEqual(try Data(contentsOf: backup), Data(busy.utf8))
        XCTAssertEqual(AgentInstall.state(of: .claudeDesktop, in: environment()), .connected)
        // These files can hold tokens.
        XCTAssertEqual(try mode(url), 0o600)
        XCTAssertEqual(try mode(backup), 0o600)
        let left = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        XCTAssertEqual(Set(left), [url.lastPathComponent, backup.lastPathComponent], "no temporary file stays behind")
    }

    func testConnectingTwiceDoesNotReplaceTheBackup() throws {
        let url = try write(busy, to: claudeConfig)
        try AgentInstall.connect(.claudeDesktop, in: environment())
        try AgentInstall.connect(.claudeDesktop, in: environment())
        XCTAssertEqual(try Data(contentsOf: AgentInstall.backupURL(of: url)), Data(busy.utf8))
    }

    func testAMissingConfigIsCreated() throws {
        try AgentInstall.connect(.claudeDesktop, in: environment())
        XCTAssertEqual(AgentInstall.state(of: .claudeDesktop, in: environment()), .connected)
        let url = home.appendingPathComponent(claudeConfig)
        XCTAssertFalse(FileManager.default.fileExists(atPath: AgentInstall.backupURL(of: url).path))
    }

    func testASymlinkedConfigStaysASymlink() throws {
        let real = try write(busy, to: "dotfiles/mcp.json", mode: 0o640)
        let link = home.appendingPathComponent(".cursor/mcp.json")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../dotfiles/mcp.json")
        try AgentInstall.connect(.cursor, in: environment())
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "../dotfiles/mcp.json")
        XCTAssertEqual(try JSONServerConfig.command(in: Data(contentsOf: real)), executable)
        XCTAssertEqual(try mode(real), 0o640)
    }

    func testASymlinkToAFileThatDoesNotExistYetStaysASymlink() throws {
        let link = home.appendingPathComponent(".cursor/mcp.json")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../dotfiles/mcp.json")
        try AgentInstall.connect(.cursor, in: environment())
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "../dotfiles/mcp.json")
        XCTAssertEqual(AgentInstall.state(of: .cursor, in: environment()), .connected)
    }

    /// The app may save its settings between our read and our write.
    func testAChangeMadeMeanwhileIsKept() throws {
        let url = try write(#"{"a": 1}"#, to: claudeConfig)
        var first = true
        try AgentInstall.writeConfig(url: url) { data in
            if first {
                first = false
                try Data(#"{"a": 2}"#.utf8).write(to: url)
            }
            return try JSONServerConfig.upsert(data, command: executable)
        }
        XCTAssertFalse(first)
        XCTAssertEqual(try json(at: url)["a"] as? Int, 2)
        XCTAssertEqual(AgentInstall.state(of: .claudeDesktop, in: environment()), .connected)
    }

    // MARK: State

    func testStateIsStaleWhenTheCommandIsAnotherPath() throws {
        try write(#"{"mcpServers": {"ata": {"command": "/old/Ata", "args": ["--mcp"]}}}"#, to: claudeConfig)
        XCTAssertEqual(AgentInstall.state(of: .claudeDesktop, in: environment()), .stale(command: "/old/Ata"))
        try AgentInstall.connect(.claudeDesktop, in: environment())
        XCTAssertEqual(AgentInstall.state(of: .claudeDesktop, in: environment()), .connected)
    }

    func testNotInstalledWhenTheAppIsMissing() throws {
        for client in AgentClient.allCases {
            XCTAssertEqual(AgentInstall.state(of: client, in: environment(installed: false)), .notInstalled)
        }
        try write(#"{"mcpServers": {}}"#, to: ".cursor/mcp.json")
        XCTAssertEqual(AgentInstall.state(of: .cursor, in: environment(installed: false)), .notConnected)
    }

    func testDisconnectRemovesOnlyAta() throws {
        let url = try write(busy, to: claudeConfig)
        try AgentInstall.connect(.claudeDesktop, in: environment())
        try AgentInstall.disconnect(.claudeDesktop, in: environment())
        XCTAssertEqual(try json(at: url) as NSDictionary, try json(Data(busy.utf8)) as NSDictionary)
        XCTAssertEqual(AgentInstall.state(of: .claudeDesktop, in: environment()), .notConnected)
    }

    func testDisconnectWithoutAtaChangesNothing() throws {
        let url = try write(busy, to: claudeConfig)
        try AgentInstall.disconnect(.claudeDesktop, in: environment())
        XCTAssertEqual(try Data(contentsOf: url), Data(busy.utf8))
        try AgentInstall.disconnect(.cursor, in: environment())
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".cursor").path))
    }

    // MARK: Claude Code

    func testClaudeCodeRunsRemoveThenAddWithUserScope() throws {
        try installFakeClaude()
        let calls = Calls()
        // `remove` fails when there was nothing to remove, and that is fine.
        try AgentInstall.connect(.claudeCode, in: environment(calls: calls) { $0.contains("remove") ? 1 : 0 })
        XCTAssertEqual(calls.list.map(\.arguments), [
            ["mcp", "remove", "--scope", "user", "ata"],
            ["mcp", "add", "--scope", "user", "ata", "--", executable, "--mcp"],
        ])
        XCTAssertEqual(Set(calls.list.map(\.program)), [home.path + "/.local/bin/claude"])
    }

    func testClaudeCodeSaysWhyItRefused() throws {
        try installFakeClaude()
        XCTAssertThrowsError(try AgentInstall.connect(.claudeCode, in: environment { _ in 1 })) {
            XCTAssertEqual($0 as? AgentInstallError, .clientRefused("Claude Code", "said no"))
        }
    }

    func testAFailedRepairPutsTheOldClaudeCodeEntryBack() throws {
        try installFakeClaude()
        _ = try write(#"{"mcpServers":{"ata":{"command":"/Old/Ata.app/Contents/MacOS/Ata","args":["--mcp"]}}}"#,
                      to: ".claude.json")
        let calls = Calls()
        // Adding the new path fails; putting the old one back works.
        let newPath = executable
        XCTAssertThrowsError(try AgentInstall.connect(.claudeCode, in: environment(calls: calls) { arguments in
            arguments.contains("add") && arguments.contains(newPath) ? 1 : 0
        }))
        XCTAssertEqual(calls.list.map(\.arguments).last,
                       ["mcp", "add", "--scope", "user", "ata", "--", "/Old/Ata.app/Contents/MacOS/Ata", "--mcp"])
    }

    func testClaudeCodeIsNotRunOnAConfigThatDoesNotParse() throws {
        try installFakeClaude()
        let url = try write("{ broken", to: ".claude.json")
        let calls = Calls()
        XCTAssertThrowsError(try AgentInstall.connect(.claudeCode, in: environment(calls: calls)))
        XCTAssertTrue(calls.list.isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), Data("{ broken".utf8))
    }

    func testClaudeCodeStateComesFromTheUserScope() throws {
        XCTAssertEqual(AgentInstall.state(of: .claudeCode, in: environment()), .notInstalled)
        XCTAssertThrowsError(try AgentInstall.connect(.claudeCode, in: environment())) {
            XCTAssertEqual($0 as? AgentInstallError, .claudeMissing)
        }
        try installFakeClaude()
        XCTAssertEqual(AgentInstall.state(of: .claudeCode, in: environment()), .notConnected)
        let url = try write(#"{"mcpServers": {"ata": {"type": "stdio", "command": "\#(executable)"}}}"#,
                            to: ".claude.json", mode: 0o600)
        XCTAssertEqual(AgentInstall.state(of: .claudeCode, in: environment()), .connected)
        let calls = Calls()
        try AgentInstall.disconnect(.claudeCode, in: environment(calls: calls))
        XCTAssertEqual(calls.list.map(\.arguments), [["mcp", "remove", "--scope", "user", "ata"]])
        XCTAssertEqual(try mode(AgentInstall.backupURL(of: url)), 0o600)
    }

    func testClaudeBinaryPrefersTheFirstCandidate() {
        let home = URL(fileURLWithPath: "/Users/someone")
        XCTAssertEqual(AgentInstall.claudeBinary(home: home) { _ in true }?.path, "/Users/someone/.local/bin/claude")
        XCTAssertEqual(AgentInstall.claudeBinary(home: home) { !$0.contains(".local") }?.path, "/opt/homebrew/bin/claude")
        XCTAssertNil(AgentInstall.claudeBinary(home: home) { _ in false })
    }

    func testChildProcessFeedsInputAndGivesUpOnTime() throws {
        let echo = try ChildProcess.run(URL(fileURLWithPath: "/bin/cat"), [], input: Data("hello".utf8), timeout: 20)
        XCTAssertEqual(echo.output, Data("hello".utf8))
        XCTAssertEqual(echo.status, 0)
        XCTAssertFalse(echo.timedOut)
        let slow = try ChildProcess.run(URL(fileURLWithPath: "/bin/sleep"), ["30"], timeout: 0.2)
        XCTAssertTrue(slow.timedOut)
    }

    // MARK: Codex

    func testCodexUpsertReplacesItsOwnTableOnly() {
        let toml = """
        model = "x"

        [mcp_servers.ata]
        command = "/old/Ata"
        args = ["--mcp"]

        # about the other one
        [mcp_servers.other]
        command = "node"
        """
        let expected = toml.replacingOccurrences(of: "/old/Ata", with: executable)
        XCTAssertEqual(CodexConfig.upsert(toml, command: executable), expected)
        XCTAssertEqual(CodexConfig.upsert(expected, command: executable), expected)

        let other = "[mcp_servers.other]\ncommand = \"node\"\n"
        XCTAssertEqual(CodexConfig.upsert(other, command: "/a \"b\"/Ata"),
                       other + "\n[mcp_servers.ata]\ncommand = \"/a \\\"b\\\"/Ata\"\nargs = [\"--mcp\"]\n")
        XCTAssertEqual(CodexConfig.upsert("", command: "/A"), "[mcp_servers.ata]\ncommand = \"/A\"\nargs = [\"--mcp\"]\n")
    }
}
