@testable import Ata
import CryptoKit
import XCTest

final class MemoryTokens: TokenStore {
    var token: String?
    var reads = 0
    func save(_ token: String) { self.token = token }
    func read() -> String? { reads += 1; return token }
    var exists: Bool { token != nil }
    func clear() { token = nil }
}

/// The server, as far as the app can tell.
final class FakeCloud: AtaCloudAPI {
    struct Put { var id: String; var meeting: CloudMeeting }
    var calls: [String] = []
    var deleteTokens: [String] = []
    var puts: [Put] = []
    var people: [CloudPeople] = []
    var nonce: String?
    var userID = "u1"
    /// What the next calls throw, first to last; nil is a success.
    var answers: [Error?] = []
    var during: (() async -> Void)?

    private func answer(_ call: String) async throws {
        calls.append(call)
        await during?()
        if !answers.isEmpty, let error = answers.removeFirst() { throw error }
    }

    private var session: CloudSession {
        CloudSession(token: "ata_dt_\(userID)", user: CloudUser(id: userID, emailHint: "m***@example.com", hasApple: false))
    }

    func signInApple(identityToken: String, nonce: String, authorizationCode: String?, device: CloudDevice) async throws -> CloudSession {
        self.nonce = nonce
        try await answer("apple")
        return session
    }

    func startEmail(_ email: String) async throws { try await answer("start \(email)") }
    func verifyEmail(_ email: String, code: String, device: CloudDevice) async throws -> CloudSession {
        try await answer("verify \(email) \(code)")
        return session
    }
    func logout(token: String) async throws { try await answer("logout \(token)") }
    func deleteAccount(token: String) async throws { try await answer("deleteAccount") }
    func putMeeting(_ body: Data, id: String, token: String) async throws {
        try await answer("put \(id)")
        puts.append(Put(id: id, meeting: try JSONDecoder().decode(CloudMeeting.self, from: body)))
    }
    func deleteMeeting(id: String, token: String) async throws {
        try await answer("delete \(id)")
        deleteTokens.append(token)
    }
    func putPeople(_ body: Data, token: String) async throws {
        try await answer("people")
        people.append(try JSONDecoder().decode(CloudPeople.self, from: body))
    }
}

@MainActor
final class AtaAccountTests: XCTestCase {
    private var file: URL!
    private var api: FakeCloud!
    private var tokens: MemoryTokens!
    private var account: AtaAccount!
    private var changes: [AtaAccount.Change] = []
    private var metrics: UserDefaults!
    private let suite = "ata-account-\(UUID().uuidString)"

    override func setUp() async throws {
        FilesTests.setUp()
        file = FileManager.default.temporaryDirectory.appendingPathComponent("ata-account-\(UUID().uuidString)/account.json")
        api = FakeCloud()
        tokens = MemoryTokens()
        metrics = UserDefaults(suiteName: suite)
        metrics.set(true, forKey: Pref.shareUsage)
        account = make()
        changes = []
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        metrics.removePersistentDomain(forName: suite)
    }

    private func make() -> AtaAccount {
        let a = AtaAccount(api: api, tokens: tokens, fileURL: file, device: CloudDevice(name: "Test", platform: "mac"),
                           metrics: metrics)
        a.onChange = { [weak self] in self?.changes.append($0) }
        return a
    }

    private func signIn() async {
        await account.startEmail(" Me@Example.com ")
        await account.verify(code: "123 456")
    }

    func testTheCodeSignsInAndIsRemembered() async throws {
        await signIn()
        XCTAssertEqual(api.calls, ["start me@example.com", "verify me@example.com 123456"])
        XCTAssertEqual(account.user?.id, "u1")
        XCTAssertEqual(tokens.token, "ata_dt_u1")
        XCTAssertEqual(changes, [.signedIn])
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("ata_dt_"), "the token stays in the keychain")

        let next = make()
        next.applySaved()
        XCTAssertEqual(next.user?.id, "u1")
        XCTAssertEqual(tokens.reads, 0, "reading the keychain at launch can raise a prompt")
    }

    func testAnAccountIsCountedOnceWhenItIsMadeNotWhenItIsRestored() async {
        let key = Funnel.accountCreated.storageKey
        account.applySaved()
        XCTAssertEqual(metrics.integer(forKey: key), 0)
        await signIn()
        XCTAssertEqual(metrics.integer(forKey: key), 1)
        make().applySaved()
        await account.signOut()
        await signIn()
        XCTAssertEqual(metrics.integer(forKey: key), 1)
    }

    func testSavedWithoutATokenIsNobody() async {
        await signIn()
        tokens.token = nil
        let next = make()
        next.applySaved()
        XCTAssertNil(next.user)
        XCTAssertNil(next.token())
    }

    func testAccountFileWithoutItsTokenSignsOutCleanly() async {
        await signIn()
        // As after a restore onto another device: the file came back, the token didn't.
        tokens.token = nil
        let next = make()
        next.applySaved()
        XCTAssertNil(next.user)
        XCTAssertEqual(next.notice, .sessionEnded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        next.applySaved()
        XCTAssertNil(next.user)
    }

    func testTheTokenNeverLeavesThisDevice() throws {
        XCTAssertEqual(KeychainTokenStore.account, "ata-cloud-token")
        let token = try XCTUnwrap(Keychain.addQuery("t", for: KeychainTokenStore.account, accessible: KeychainTokenStore.accessible))
        XCTAssertEqual(token[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        // Every other item keeps what it had.
        let other = try XCTUnwrap(Keychain.addQuery("k", for: "something-else", accessible: kSecAttrAccessibleAfterFirstUnlock))
        XCTAssertEqual(other[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlock as String)
        XCTAssertNil(Keychain.addQuery("", for: "x", accessible: kSecAttrAccessibleAfterFirstUnlock))
    }

    func testAskingForACodeSaysWhyItCantBeSent() async {
        api.answers = [CloudError.refused(status: 503, code: "email_unavailable")]
        await account.startEmail("me@example.com")
        XCTAssertEqual(account.notice, .emailUnavailable)
        XCTAssertNil(account.pendingEmail)

        api.answers = [CloudError.refused(status: 429, code: "too_many_attempts")]
        await account.startEmail("me@example.com")
        XCTAssertEqual(account.notice, .addressLocked, "not \"ask for a new one\": that is what was refused")
    }

    func testSignOutSendsWhatIsWaitingFirst() async {
        await signIn()
        var order: [String] = []
        account.beforeSignOut = { [api] token in
            order.append("before \(token), \(api?.calls.last ?? "")")
        }
        await account.signOut()
        XCTAssertEqual(order, ["before ata_dt_u1, verify me@example.com 123456"])
        XCTAssertEqual(api.calls.last, "logout ata_dt_u1")
        XCTAssertNil(account.user)
    }

    func testSignOutClearsEverythingEvenOffline() async {
        await signIn()
        api.answers = [CloudError.unreachable]
        await account.signOut()
        XCTAssertEqual(api.calls.last, "logout ata_dt_u1")
        XCTAssertNil(account.user)
        XCTAssertNil(tokens.token)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(changes, [.signedIn, .signedOut])
    }

    func testAnAccountTheServerDidNotDeleteIsStillThere() async {
        await signIn()
        api.answers = [CloudError.unreachable]
        let failed = await account.deleteAccount()
        XCTAssertFalse(failed)
        XCTAssertEqual(account.user?.id, "u1")
        XCTAssertEqual(tokens.token, "ata_dt_u1")
        XCTAssertEqual(account.notice, .unreachable)

        let deleted = await account.deleteAccount()
        XCTAssertTrue(deleted)
        XCTAssertNil(account.user)
        XCTAssertEqual(changes, [.signedIn, .deleted])
    }

    func testOnlyTheCurrentSessionExpires() async {
        await signIn()
        account.sessionExpired(token: "old")
        XCTAssertNotNil(account.user)
        account.sessionExpired(token: "ata_dt_u1")
        XCTAssertNil(account.user)
        XCTAssertEqual(account.notice, .sessionEnded)
    }

    func testRefusalsSayWhatToDo() async {
        await account.startEmail("not an address")
        XCTAssertEqual(account.notice, .badEmail)
        XCTAssertEqual(api.calls, [])

        await account.startEmail("me@example.com")
        await account.verify(code: "12345")
        XCTAssertEqual(account.notice, .wrongCode)
        XCTAssertEqual(api.calls.count, 1, "an impossible code doesn't use up a try")

        for (code, notice) in [("invalid_code", AccountNotice.wrongCode), ("code_expired", .wrongCode),
                               ("too_many_attempts", .tooManyCodes), ("rate_limited", .slowDown),
                               ("apple_unavailable", .appleFailed), ("internal_error", .unreachable)] {
            api.answers = [CloudError.refused(status: 400, code: code)]
            await account.verify(code: "123456")
            XCTAssertEqual(account.notice, notice, code)
            XCTAssertNil(account.user)
        }
    }

    func testAppleGetsTheHashAndTheServerTheNonce() async throws {
        let hash = account.newNonce()
        await account.signInWithApple(identityToken: "jwt", authorizationCode: nil)
        let raw = try XCTUnwrap(api.nonce)
        XCTAssertTrue((16...256).contains(raw.count))
        XCTAssertEqual(hash, SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(account.user?.id, "u1")

        await account.signInWithApple(identityToken: "jwt", authorizationCode: nil)
        XCTAssertEqual(api.calls, ["apple"], "a nonce is used once")
    }

    // MARK: The wire

    func testAddresses() {
        XCTAssertNil(AtaCloud.base("http://x"))
        XCTAssertNil(AtaCloud.base(""))
        XCTAssertNil(AtaCloud.base(nil))
        XCTAssertEqual(AtaCloud.base(" https://cloud.example.com ")?.host, "cloud.example.com")
        XCTAssertEqual(AtaCloud.meetingPath("2026 a/b?#é%"), "/v1/meetings/2026%20a%2Fb%3F%23%C3%A9%25")
        let base = URL(string: "https://cloud.example.com/")!
        XCTAssertEqual(AtaCloud.endpoint(base, AtaCloud.meetingPath("a b"))?.absoluteString,
                       "https://cloud.example.com/v1/meetings/a%20b")
    }

    func testOnlyAtasOwnAnswersCount() throws {
        func accept(_ text: String, _ status: Int) -> CloudError? {
            do { _ = try AtaCloudHTTP.accept(Data(text.utf8), status: status); return nil } catch { return error as? CloudError }
        }
        XCTAssertNil(accept(#"{"ok":true}"#, 200))
        XCTAssertEqual(accept("<html>Welcome to the hotel</html>", 200), .unreachable)
        XCTAssertEqual(accept("<html>", 401), .unreachable)
        XCTAssertEqual(accept(#"{"ok":false,"error":"stale","updated_at":"2026-12-20T10:00:00.000Z"}"#, 409),
                       .refused(status: 409, code: "stale", updatedAt: "2026-12-20T10:00:00.000Z"))
    }

    func testADeviceNameFitsTheServer() {
        XCTAssertEqual(CloudDevice.name("  "), Device.kind)
        XCTAssertLessThanOrEqual(CloudDevice.name(String(repeating: "👩‍👩‍👧", count: 60)).utf16.count, 100)
    }

    // MARK: What ships

    private func plist(_ path: String) throws -> [String: Any] {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: repo.appendingPathComponent(path)), format: nil) as? [String: Any])
    }

    func testBothAppsNameTheSameServerOrNone() throws {
        let mac = try XCTUnwrap(plist("Resources/Info.plist")["AtaCloudURL"] as? String)
        let phone = try XCTUnwrap(plist("Resources/iOS/Info.plist")["AtaCloudURL"] as? String)
        XCTAssertEqual(mac, phone)
        XCTAssertTrue(mac.isEmpty || AtaCloud.base(mac) != nil)
    }

    /// The iPhone can't ask whether it has the entitlement, so a key says so. Shown
    /// without it, Apple's button only ever fails.
    func testTheIPhoneShowsApplesButtonOnlyWithTheEntitlement() throws {
        let shown = try XCTUnwrap(plist("Resources/iOS/Info.plist")["AtaAppleSignIn"] as? Bool)
        let entitled = try plist("Resources/iOS/Ata.entitlements")["com.apple.developer.applesignin"] != nil
        XCTAssertEqual(shown, entitled)
    }
}
