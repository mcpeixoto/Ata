@testable import Ata
import XCTest

/// The list of connected AI apps, as the server answers.
private final class FakeConnections: CloudConnectionsAPI {
    var calls: [String] = []
    var answer: Result<[CloudConnection], Error> = .success([])
    var during: (() async -> Void)?

    func connections(token: String) async throws -> [CloudConnection] {
        calls.append("list")
        let now = answer
        await during?()
        return try now.get()
    }

    func deleteConnection(id: String, token: String) async throws {
        calls.append("delete \(id)")
        if case .failure(let error) = answer { throw error }
    }
}

@MainActor
final class ConnectionsModelTests: XCTestCase {
    private var folder: URL!
    private var cloud: FakeCloud!
    private var api: FakeConnections!
    private var account: AtaAccount!
    private var model: ConnectionsModel!
    private var defaults: UserDefaults!
    private let claude = CloudConnection(id: "g1", clientName: "Claude")
    private let chatGPT = CloudConnection(id: "g2", clientName: "ChatGPT")

    override func setUp() async throws {
        FilesTests.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ata-connections-\(UUID().uuidString)")
        cloud = FakeCloud()
        api = FakeConnections()
        let suite = "ata-connections-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        account = AtaAccount(api: cloud, tokens: MemoryTokens(), fileURL: folder.appendingPathComponent("account.json"),
                             device: CloudDevice(name: "Mac", platform: "mac"), defaults: defaults)
        model = ConnectionsModel(api: api, account: account, defaults: defaults)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func signIn() async {
        await account.startEmail("me@example.com")
        await account.verify(code: "123456")
    }

    func testNobodySignedInAsksNothing() async {
        await model.refresh()
        XCTAssertEqual(api.calls, [])
    }

    func testTheAnswerBecomesTheList() async {
        await signIn()
        api.answer = .success([claude, chatGPT])
        await model.refresh()
        XCTAssertEqual(model.connections, [claude, chatGPT])
        XCTAssertFalse(model.unreachable)
    }

    func testAnErrorKeepsWhatWasKnown() async {
        await signIn()
        api.answer = .success([claude])
        await model.refresh()
        api.answer = .failure(CloudError.unreachable)
        await model.refresh()
        XCTAssertEqual(model.connections, [claude])
        XCTAssertTrue(model.unreachable)
        api.answer = .success([claude])
        await model.refresh()
        XCTAssertFalse(model.unreachable)
    }

    func testARefusedTokenEndsTheSession() async {
        await signIn()
        api.answer = .failure(CloudError.refused(status: 401, code: "unauthorized"))
        await model.refresh()
        XCTAssertNil(account.user)
        XCTAssertEqual(account.notice, .sessionEnded)
    }

    func testDisconnectingTakesItOffTheListOnlyWhenTheServerDid() async {
        await signIn()
        api.answer = .success([claude, chatGPT])
        await model.refresh()
        api.answer = .failure(CloudError.unreachable)
        await model.disconnect("g1")
        XCTAssertEqual(model.connections, [claude, chatGPT])
        XCTAssertTrue(model.unreachable)
        api.answer = .success([])
        await model.disconnect("g1")
        XCTAssertEqual(model.connections, [chatGPT])
        XCTAssertNil(model.disconnecting)
    }

    /// A list asked for before the disconnection still has the app in it.
    func testALateAnswerDoesNotBringADisconnectedAppBack() async {
        await signIn()
        api.answer = .success([claude])
        await model.refresh()
        api.during = { [model, api] in
            api?.during = nil
            await model?.disconnect("g1")
        }
        await model.refresh()
        XCTAssertEqual(model.connections, [])
    }

    func testAnotherPersonStartsWithNone() async {
        await signIn()
        api.answer = .success([claude])
        await model.refresh()
        await account.signOut()
        await model.refresh()
        XCTAssertEqual(model.connections, [])
        cloud.userID = "u2"
        await signIn()
        api.answer = .failure(CloudError.unreachable)
        await model.refresh()
        XCTAssertEqual(model.connections, [])
    }

    func testItLooksOftenOnlyWhileSomeoneIsConnecting() {
        XCTAssertEqual(ConnectionsModel.interval(connected: false, waited: 0), 5)
        XCTAssertEqual(ConnectionsModel.interval(connected: false, waited: 3600), 60)
        XCTAssertEqual(ConnectionsModel.interval(connected: true, waited: 0), 30)
    }

    /// The server's own shape (server/cloud/src/routes/connections.ts).
    func testTheServersAnswerIsRead() throws {
        struct Reply: Decodable { var connections: [CloudConnection] }
        let json = #"{"ok":true,"connections":[{"id":"g1","client_id":"https://claude.ai/x","client_name":"Claude","created_at":"2026-12-20T10:00:00.000Z","expires_at":null}]}"#
        XCTAssertEqual(try JSONDecoder().decode(Reply.self, from: Data(json.utf8)).connections, [claude])
        XCTAssertEqual(AtaCloud.connectionPath("a/b?c"), "/v1/connections/a%2Fb%3Fc")
    }
}

final class ConnectAIStateTests: XCTestCase {
    private let user = CloudUser(id: "u", emailHint: nil, hasApple: true)

    private func stage(_ user: CloudUser?, _ email: String?, sync: Bool, changing: Bool = false) -> ConnectAIState.Stage {
        .now(user: user, pendingEmail: email, syncOn: sync, changing: changing)
    }

    func testOneThingAtATime() {
        XCTAssertEqual(stage(nil, nil, sync: false), .signIn)
        XCTAssertEqual(stage(nil, "a@b.pt", sync: false), .code(email: "a@b.pt"))
        // Signed in is not yet an answer about what may be sent.
        XCTAssertEqual(stage(user, nil, sync: false), .choose)
        XCTAssertEqual(stage(user, nil, sync: true), .connect)
        XCTAssertEqual(stage(user, nil, sync: true, changing: true), .choose)
        // Sync left on by a session that ended does not skip signing in.
        XCTAssertEqual(stage(nil, nil, sync: true), .signIn)
    }

    func testCategoriesNeedAtLeastOne() {
        XCTAssertTrue(ConnectAIState.Choice().isComplete)
        XCTAssertFalse(ConnectAIState.Choice(scope: CloudScope.categories).isComplete)
        XCTAssertTrue(ConnectAIState.Choice(scope: CloudScope.categories, categories: [""]).isComplete)
        XCTAssertTrue(ConnectAIState.Choice(scope: CloudScope.chosen).isComplete)
    }

    func testClaudeOpensWithAtaFilledIn() throws {
        let connector = try XCTUnwrap(URL(string: "https://cloud.example.com/mcp"))
        XCTAssertEqual(RemoteAI.claude.page(connector: connector)?.absoluteString,
                       "https://claude.ai/customize/connectors?modal=add-custom-connector&connectorName=Ata&connectorUrl=https%3A%2F%2Fcloud.example.com%2Fmcp")
        XCTAssertEqual(RemoteAI.chatGPT.page(connector: connector)?.absoluteString, "https://chatgpt.com/plugins")
        XCTAssertNil(RemoteAI.other.page(connector: connector))
    }

    /// This build has no `AtaCloudURL`, so the sidebar must not offer an account.
    func testNothingAboutAccountsWithoutAServer() {
        XCTAssertFalse(AtaCloud.isConfigured)
        XCTAssertFalse(SettingsView().showsCloud)
        XCTAssertFalse(SettingsView(pane: .cloud).showsCloud)
    }

    /// With iCloud on, audio does leave the device, so the screen never says it stays.
    func testThePrivacySentenceIsTheTrueOne() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/Ata/ConnectAIView.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("Your audio is never sent to Ata's servers."))
        XCTAssertFalse(text.localizedCaseInsensitiveContains("leaves your"))
        XCTAssertFalse(text.localizedCaseInsensitiveContains("leaves this"))
    }
}

@MainActor
final class RemoteAICountTests: XCTestCase {
    func testTheKindOfAppComesFromItsName() {
        XCTAssertEqual(ConnectionsModel.kind("Claude"), .remoteClaude)
        XCTAssertEqual(ConnectionsModel.kind("claude.ai"), .remoteClaude)
        XCTAssertEqual(ConnectionsModel.kind("ChatGPT"), .remoteChatGPT)
        XCTAssertEqual(ConnectionsModel.kind("OpenAI Connector"), .remoteChatGPT)
        XCTAssertEqual(ConnectionsModel.kind("Le Chat"), .other)
    }

    func testAConnectionIsCountedOnce() async throws {
        FilesTests.setUp()
        let suite = "ata-connections-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: Pref.shareUsage)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: folder) }
        let account = AtaAccount(api: FakeCloud(), tokens: MemoryTokens(), fileURL: folder.appendingPathComponent("account.json"),
                                 device: CloudDevice(name: "Mac", platform: "mac"), defaults: defaults)
        await account.startEmail("me@example.com")
        await account.verify(code: "123456")
        let api = CountingConnections()
        let model = ConnectionsModel(api: api, account: account, defaults: defaults)
        await model.refresh()
        await model.refresh()
        XCTAssertEqual(defaults.integer(forKey: Funnel.aiConnected(.remoteClaude).storageKey), 1)
        XCTAssertEqual(defaults.integer(forKey: Funnel.aiConnected(.other).storageKey), 1)
        XCTAssertEqual(defaults.object(forKey: Funnel.aiConnected(.remoteChatGPT).storageKey) as? Int, nil)
        XCTAssertEqual(defaults.integer(forKey: Funnel.accountCreated.storageKey), 1)
    }
}

private final class CountingConnections: CloudConnectionsAPI {
    func connections(token: String) async throws -> [CloudConnection] {
        [CloudConnection(id: "1", clientName: "Claude"), CloudConnection(id: "2", clientName: "Mistral")]
    }
    func deleteConnection(id: String, token: String) async throws {}
}
