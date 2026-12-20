import Foundation

/// Where the optional Ata account lives. With `AtaCloudURL` empty, as it ships until the
/// Worker in `server/cloud` is deployed, nothing about accounts is shown and nothing runs.
enum AtaCloud {
    static func base(_ raw: String?) -> URL? {
        let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty, let url = URL(string: text), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static var baseURL: URL? { base(Bundle.main.object(forInfoDictionaryKey: "AtaCloudURL") as? String) }
    static var isConfigured: Bool { baseURL != nil }
    /// The address an AI app is given.
    static var connectorURL: URL? { baseURL.flatMap { endpoint($0, "/mcp") } }

    /// `path` is already percent-encoded.
    static func endpoint(_ base: URL, _ path: String) -> URL? {
        var root = base.absoluteString
        while root.hasSuffix("/") { root.removeLast() }
        return URL(string: root + path)
    }

    /// A meeting id is a folder name: spaces, accents, "#" and "?" included.
    static func meetingPath(_ id: String) -> String { path("/v1/meetings/", id) }
    static func connectionPath(_ id: String) -> String { path("/v1/connections/", id) }

    private static func path(_ prefix: String, _ id: String) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return prefix + (id.addingPercentEncoding(withAllowedCharacters: plain) ?? "")
    }
}

struct CloudUser: Codable, Equatable {
    var id: String
    /// `m***@example.com`. The server keeps no more of the address than this.
    var emailHint: String?
    var hasApple: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case emailHint = "email_hint"
        case hasApple = "has_apple"
    }
}

/// An AI app allowed to read this account.
struct CloudConnection: Codable, Equatable, Identifiable {
    var id: String
    /// What the app calls itself. Anyone can write it, so it is only ever shown as text.
    var clientName: String

    enum CodingKeys: String, CodingKey {
        case id
        case clientName = "client_name"
    }
}

struct CloudSession: Codable, Equatable {
    var token: String
    var user: CloudUser
}

/// The device a sign-in is for, as the account's list of devices shows it.
struct CloudDevice: Equatable {
    var name: String
    var platform: String

    static var current: CloudDevice {
        #if os(macOS)
        CloudDevice(name: name(Device.name), platform: "mac")
        #else
        CloudDevice(name: name(Device.name), platform: "ios")
        #endif
    }

    /// The server takes 1 to 100 UTF-16 units, and no NUL.
    static func name(_ raw: String) -> String {
        let name = CloudMeetingPayload.cut(raw.trimmingCharacters(in: .whitespacesAndNewlines), to: 100)
        return name.isEmpty ? Device.kind : name
    }
}

enum CloudError: Error, Equatable {
    /// No answer, or one that isn't Ata's.
    case unreachable
    /// `{"ok": false, "error": code}`. `updatedAt` comes with `stale` and `deleted`.
    case refused(status: Int, code: String, updatedAt: String? = nil)
}

protocol AtaCloudAPI: AnyObject {
    func signInApple(identityToken: String, nonce: String, authorizationCode: String?,
                     device: CloudDevice) async throws -> CloudSession
    func startEmail(_ email: String) async throws
    func verifyEmail(_ email: String, code: String, device: CloudDevice) async throws -> CloudSession
    func logout(token: String) async throws
    func deleteAccount(token: String) async throws
    /// `body` is an encoded `CloudMeeting` with this `id`.
    func putMeeting(_ body: Data, id: String, token: String) async throws
    func deleteMeeting(id: String, token: String) async throws
    /// `body` is an encoded `CloudPeople`.
    func putPeople(_ body: Data, token: String) async throws
}

/// The AI apps connected to the account.
protocol CloudConnectionsAPI: AnyObject {
    func connections(token: String) async throws -> [CloudConnection]
    func deleteConnection(id: String, token: String) async throws
}

/// Talks to `server/cloud`; its README has the calls.
final class AtaCloudHTTP: AtaCloudAPI, CloudConnectionsAPI {
    private let session: URLSession
    private let base: URL?

    /// No cookies and no cache: answers carry tokens.
    init(session: URLSession = URLSession(configuration: .ephemeral), base: URL? = AtaCloud.baseURL) {
        self.session = session
        self.base = base
    }

    func signInApple(identityToken: String, nonce: String, authorizationCode: String?,
                     device: CloudDevice) async throws -> CloudSession {
        var body = ["identity_token": identityToken, "nonce": nonce,
                    "device_name": device.name, "platform": device.platform]
        body["authorization_code"] = authorizationCode
        return try session(from: try await send("POST", "/v1/auth/apple", body: CloudMeetingPayload.encode(body)))
    }

    func startEmail(_ email: String) async throws {
        try await send("POST", "/v1/auth/email/start", body: CloudMeetingPayload.encode(["email": email]))
    }

    func verifyEmail(_ email: String, code: String, device: CloudDevice) async throws -> CloudSession {
        try session(from: try await send("POST", "/v1/auth/email/verify", body: CloudMeetingPayload.encode([
            "email": email, "code": code, "device_name": device.name, "platform": device.platform,
        ])))
    }

    func logout(token: String) async throws {
        try await send("POST", "/v1/auth/logout", token: token)
    }

    func deleteAccount(token: String) async throws {
        try await send("DELETE", "/v1/account", token: token, headers: ["X-Ata-Confirm": "delete"])
    }

    func putMeeting(_ body: Data, id: String, token: String) async throws {
        // Up to 1.5 MB, perhaps over a phone's connection.
        try await send("PUT", AtaCloud.meetingPath(id), token: token, body: body, timeout: 60)
    }

    func deleteMeeting(id: String, token: String) async throws {
        try await send("DELETE", AtaCloud.meetingPath(id), token: token)
    }

    func putPeople(_ body: Data, token: String) async throws {
        try await send("PUT", "/v1/people", token: token, body: body)
    }

    func connections(token: String) async throws -> [CloudConnection] {
        struct Reply: Decodable { var connections: [CloudConnection] }
        let data = try await send("GET", "/v1/connections", token: token)
        do { return try JSONDecoder().decode(Reply.self, from: data).connections } catch { throw CloudError.unreachable }
    }

    func deleteConnection(id: String, token: String) async throws {
        try await send("DELETE", AtaCloud.connectionPath(id), token: token)
    }

    private func session(from data: Data) throws -> CloudSession {
        do { return try JSONDecoder().decode(CloudSession.self, from: data) } catch { throw CloudError.unreachable }
    }

    @discardableResult
    private func send(_ method: String, _ path: String, token: String? = nil, body: Data? = nil,
                      headers: [String: String] = [:], timeout: TimeInterval = 20) async throws -> Data {
        guard let base, let url = AtaCloud.endpoint(base, path) else { throw CloudError.unreachable }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }

        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw CloudError.unreachable
        }
        return try Self.accept(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// Only Ata's own answer counts. A hotel's sign-in page also answers 200, and a
    /// proxy's 401 must not sign anyone out.
    static func accept(_ data: Data, status: Int) throws -> Data {
        struct Reply: Decodable {
            var ok: Bool
            var error: String?
            var updated_at: String?
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw CloudError.unreachable }
        if (200..<300).contains(status), reply.ok { return data }
        throw CloudError.refused(status: status, code: reply.error ?? "", updatedAt: reply.updated_at)
    }
}
