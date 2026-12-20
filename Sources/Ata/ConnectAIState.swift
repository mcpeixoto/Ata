import Foundation

/// Everything the Connect AI screen draws, as one value, so each state can be tested and
/// photographed without an account or a server.
struct ConnectAIState: Equatable {
    /// One thing to do at a time.
    enum Stage: Equatable {
        case signIn
        case code(email: String)
        case choose
        case connect

        /// Nothing is sent before `syncOn`, which is only set by the button on `choose`.
        static func now(user: CloudUser?, pendingEmail: String?, syncOn: Bool, changing: Bool) -> Stage {
            guard user != nil else { return pendingEmail.map { .code(email: $0) } ?? .signIn }
            return syncOn && !changing ? .connect : .choose
        }

        /// 1 to 3, as the person counts them.
        var step: Int {
            switch self {
            case .signIn, .code: return 1
            case .choose: return 2
            case .connect: return 3
            }
        }
    }

    enum Sync: Equatable {
        case sending(done: Int, total: Int)
        case waiting
        case full
        case idle(failed: Int)
    }

    struct Choice: Equatable {
        var scope = CloudScope.all
        /// `MeetingCategory` raw values; "" is no category.
        var categories: [String] = []

        /// Some categories, and none picked, would silently be nothing.
        var isComplete: Bool { scope != CloudScope.categories || !categories.isEmpty }
    }

    var stage: Stage = .signIn
    /// Whether this build can offer Sign in with Apple.
    var apple = false
    var busy = false
    var notice: AccountNotice?
    /// Set right after the account was deleted.
    var deleted = false
    var user: CloudUser?
    /// Choosing again, rather than for the first time.
    var changing = false
    var choice = Choice()
    var sync: Sync = .idle(failed: 0)
    var synced = 0
    var connections: [CloudConnection] = []
    var disconnecting: String?
    var unreachable = false
    var connector: URL?
}

extension ConnectAIState {
    /// The states the screenshots show. Nothing in them is real.
    enum Fixture: String, CaseIterable {
        case signIn = "signin", code, error, choose, syncing, notConnected = "not-connected", chatGPT = "chatgpt",
             other, connected, offline

        /// The AI app whose steps are open.
        var opened: RemoteAI? {
            switch self {
            case .syncing: return nil
            case .notConnected: return .claude
            case .chatGPT: return .chatGPT
            case .other: return .other
            default: return nil
            }
        }

        var state: ConnectAIState {
            var s = ConnectAIState()
            s.connector = URL(string: "https://cloud.example.com/mcp")
            switch self {
            case .signIn:
                s.apple = true
                return s
            case .code:
                s.stage = .code(email: "alex@example.com")
                return s
            case .error:
                s.stage = .code(email: "alex@example.com")
                s.notice = .wrongCode
                return s
            default:
                break
            }
            s.stage = .connect
            s.user = CloudUser(id: "fixture", emailHint: "a***@example.com", hasApple: false)
            s.synced = 42
            switch self {
            case .choose:
                s.stage = .choose
                s.synced = 0
                s.choice = Choice(scope: CloudScope.categories, categories: [MeetingCategory.work.rawValue])
            case .syncing:
                s.synced = 12
                s.sync = .sending(done: 12, total: 42)
            case .connected:
                s.connections = [CloudConnection(id: "1", clientName: "Claude")]
            case .offline:
                s.unreachable = true
                s.sync = .waiting
                s.connections = [CloudConnection(id: "1", clientName: "Claude")]
            default:
                break
            }
            return s
        }
    }
}
