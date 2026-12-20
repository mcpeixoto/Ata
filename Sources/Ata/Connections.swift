import Foundation

/// The AI apps connected to the Ata account. Asked for again while the screen is open,
/// because the last step of connecting one happens in a browser.
@MainActor
final class ConnectionsModel: ObservableObject {
    @Published private(set) var connections: [CloudConnection] = []
    /// The last try got no answer. What was known before is still shown.
    @Published private(set) var unreachable = false
    @Published private(set) var disconnecting: String?

    private let api: CloudConnectionsAPI
    private let account: AtaAccount
    /// Goes up when an answer already on its way would be out of date.
    private var generation = 0
    private var user: String?
    private let defaults: UserDefaults

    init(api: CloudConnectionsAPI = AtaCloudHTTP(), account: AtaAccount? = nil, defaults: UserDefaults = Pref.d) {
        self.api = api
        self.account = account ?? .shared
        self.defaults = defaults
    }

    func refresh() async {
        if user != account.user?.id {
            // Another person's connections are not this one's.
            user = account.user?.id
            generation += 1
            connections = []
            unreachable = false
        }
        guard user != nil, disconnecting == nil, let token = account.token() else { return }
        let asked = generation
        do {
            let found = try await api.connections(token: token)
            guard asked == generation else { return }
            unreachable = false
            if found != connections { connections = found }
            for connection in found { Funnel.countOnce(.aiConnected(Self.kind(connection.clientName)), defaults: defaults) }
        } catch CloudError.refused(401, _, _) {
            account.sessionExpired(token: token)
        } catch is CancellationError {
            // The screen closed.
        } catch {
            guard asked == generation else { return }
            unreachable = true
        }
    }

    func disconnect(_ id: String) async {
        guard disconnecting == nil, let token = account.token() else { return }
        generation += 1
        disconnecting = id
        defer { disconnecting = nil }
        do {
            try await api.deleteConnection(id: id, token: token)
            connections.removeAll { $0.id == id }
            unreachable = false
        } catch CloudError.refused(401, _, _) {
            account.sessionExpired(token: token)
        } catch {
            unreachable = true
        }
    }

    /// Which kind of app, for the usage count. The name is the app's own and never sent.
    nonisolated static func kind(_ name: String) -> Funnel.AIClient {
        let name = name.lowercased()
        if name.contains("claude") { return .remoteClaude }
        if name.contains("chatgpt") || name.contains("openai") { return .remoteChatGPT }
        return .other
    }

    /// Seconds until the next look. Quick while someone is likely to be in the middle of
    /// connecting, then slow: a settings window can stay open for days.
    nonisolated static func interval(connected: Bool, waited: TimeInterval) -> TimeInterval {
        connected ? 30 : waited < 600 ? 5 : 60
    }

    /// Runs until the screen closes.
    func watch() async {
        let opened = Date()
        while !Task.isCancelled {
            await refresh()
            let pause = Self.interval(connected: !connections.isEmpty, waited: Date().timeIntervalSince(opened))
            try? await Task.sleep(for: .seconds(pause))
        }
    }
}

/// An AI app the screen knows the steps for.
enum RemoteAI: String, CaseIterable, Identifiable {
    case claude, chatGPT, other

    var id: String { rawValue }

    /// Claude opens on its own "add this?" question with Ata filled in
    /// (claude.com/docs/connectors/building/directory-vs-custom). ChatGPT has no such link.
    func page(connector: URL) -> URL? {
        switch self {
        case .claude:
            var parts = URLComponents(string: "https://claude.ai/customize/connectors")
            // Percent-encoded in full, as Anthropic's own example is.
            let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            let address = connector.absoluteString.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
            parts?.percentEncodedQuery = "modal=add-custom-connector&connectorName=Ata&connectorUrl=" + address
            return parts?.url
        case .chatGPT: return URL(string: "https://chatgpt.com/plugins")
        case .other: return nil
        }
    }
}
