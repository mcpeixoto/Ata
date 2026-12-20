@testable import Ata
import XCTest

/// What `Ata --mcp` counts, and how it reaches the daily ping without the two
/// processes ever writing the same setting.
final class AgentUsageTests: XCTestCase {
    private let suite = "ai.interactive.ata.tests.agentusage"
    private var defaults: UserDefaults!
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("support/agent-usage.json") }

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: Pref.onboarded)
        defaults.set(true, forKey: Pref.agentAccess)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ata-usage-\(UUID().uuidString)")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func connect(_ name: String) {
        observe(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"\#(name)"}}}"#,
                #"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18"}}"#)
    }

    private func call(isError: Bool = false) {
        observe(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"search_meetings","arguments":{"query":"secret"}}}"#,
                #"{"jsonrpc":"2.0","id":2,"result":{"content":[],"isError":\#(isError)}}"#)
    }

    private func observe(_ request: String, _ response: String) {
        AgentUsage.observe(request: Data(request.utf8), response: Data(response.utf8), defaults: defaults, file: file)
    }

    private func funnel() -> [String: Int]? {
        AgentUsage.collect(defaults: defaults, file: file)
        return Funnel.snapshot(defaults)
    }

    func testClientNames() {
        XCTAssertEqual(AgentUsage.client(named: "claude-code"), .localClaudeCode)
        XCTAssertEqual(AgentUsage.client(named: "claude-ai"), .localClaudeDesktop)
        XCTAssertEqual(AgentUsage.client(named: "Claude Desktop"), .localClaudeDesktop)
        XCTAssertEqual(AgentUsage.client(named: "cursor-vscode"), .localCursor)
        XCTAssertEqual(AgentUsage.client(named: "codex-mcp-client"), .other)
        XCTAssertEqual(AgentUsage.client(named: ""), .other)
    }

    /// A client connects every time it starts. It was connected once.
    func testConnectionsCountOnceAndCallsAddUp() {
        connect("cursor-vscode")
        call()
        XCTAssertEqual(funnel(), ["aiConnected.localCursor": 1, "agentFirstCall": 1, "agentCalls": 1])
        connect("cursor-vscode")
        connect("claude-code")
        call()
        call()
        XCTAssertEqual(funnel(), ["aiConnected.localCursor": 1, "aiConnected.localClaudeCode": 1,
                                  "agentFirstCall": 1, "agentCalls": 3])
        XCTAssertEqual(funnel()?["agentCalls"], 3, "collecting an empty file adds nothing")
    }

    /// The race this file exists for: a question asked while the ping is in
    /// flight, and the marks still holding once the ping has cleared the counters.
    func testACallDuringASendIsKeptAndFirstsAreNotCountedAgain() {
        connect("claude-code")
        call()
        AgentUsage.collect(defaults: defaults, file: file)
        let due = Metrics.due(defaults: defaults)!
        XCTAssertEqual(due.payload.funnel, ["aiConnected.localClaudeCode": 1, "agentFirstCall": 1, "agentCalls": 1])
        connect("claude-code")
        call()
        AgentUsage.collect(defaults: defaults, file: file)
        Metrics.sent(due, defaults: defaults)
        XCTAssertEqual(funnel(), ["agentCalls": 1])
    }

    func testFailuresAndOtherMessagesDoNotCount() {
        call(isError: true)
        observe(#"{"id":1,"method":"tools/list"}"#, #"{"id":1,"result":{}}"#)
        observe(#"{"id":1,"method":"initialize","params":[]}"#, #"{"id":1,"error":{"code":-32602}}"#)
        observe("not json", #"{"id":null,"error":{"code":-32700}}"#)
        XCTAssertNil(funnel())
    }

    func testSettingsOwnTestIsNotAConnectedApp() {
        let selfTest = [AgentUsage.selfTestFlag: "1"]
        AgentUsage.observe(request: Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"ata-self-test"}}}"#.utf8),
                           response: Data(#"{"jsonrpc":"2.0","id":1,"result":{}}"#.utf8),
                           defaults: defaults, file: file, environment: selfTest)
        AgentUsage.observe(request: Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_meetings","arguments":{}}}"#.utf8),
                           response: Data(#"{"jsonrpc":"2.0","id":2,"result":{"isError":false,"content":[]}}"#.utf8),
                           defaults: defaults, file: file, environment: selfTest)
        XCTAssertNil(funnel())
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testAccessOffCountsNothing() {
        defaults.set(false, forKey: Pref.agentAccess)
        connect("claude-code")
        call()
        XCTAssertNil(funnel())
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testSharingOffCountsNothingAndUsesUpTheFirsts() {
        Metrics.choose(false, defaults: defaults)
        connect("claude-code")
        call()
        Metrics.choose(true, defaults: defaults)
        XCTAssertNil(funnel())
        connect("claude-code")
        call()
        XCTAssertEqual(funnel(), ["agentCalls": 1])
    }

    /// Counted while on, collected after the switch went off: gone.
    func testANoDropsWhatWasStillInTheFile() {
        call()
        defaults.set(false, forKey: Pref.shareUsage)
        XCTAssertNil(funnel())
        defaults.set(true, forKey: Pref.shareUsage)
        XCTAssertNil(funnel())
    }

    func testTheFileHoldsOnlyNamesAndNumbers() throws {
        connect("My Private Agent")
        call()
        let saved = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: file))
        XCTAssertEqual(saved, ["aiConnected.other": 1, "agentCalls": 1])
    }

    func testADamagedFileIsStartedOver() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"agentCalls":"#.utf8).write(to: file)
        XCTAssertNil(funnel())
        call()
        XCTAssertEqual(funnel()?["agentCalls"], 1)
    }

    /// Several agents at once, each opening the file itself as separate
    /// processes do, while Ata keeps collecting. None lost, none counted twice.
    func testNothingIsLostOrDoubledUnderContention() {
        let file = file
        let done = DispatchGroup()
        for _ in 0..<6 {
            DispatchQueue.global().async(group: done) {
                let own = UserDefaults(suiteName: "ai.interactive.ata.tests.agentusage")!
                let request = Data(#"{"id":1,"method":"tools/call"}"#.utf8)
                let response = Data(#"{"id":1,"result":{"isError":false}}"#.utf8)
                for _ in 0..<50 {
                    AgentUsage.observe(request: request, response: response, defaults: own, file: file)
                }
            }
        }
        while done.wait(timeout: .now() + .milliseconds(2)) == .timedOut {
            AgentUsage.collect(defaults: defaults, file: file)
        }
        XCTAssertEqual(funnel(), ["agentFirstCall": 1, "agentCalls": 300])
    }
}
