import AuthenticationServices
import CryptoKit
import Foundation

/// What the sign-in shows when something didn't work.
enum AccountNotice: Equatable {
    case badEmail
    case wrongCode
    case tooManyCodes
    case addressLocked
    case emailUnavailable
    case slowDown
    case appleFailed
    case unreachable
    case sessionEnded

    var message: String {
        switch self {
        case .badEmail: return L("That doesn't look like an email address.")
        case .wrongCode: return L("That code is wrong or has expired. Ask for a new one.")
        case .tooManyCodes: return L("Too many wrong codes. Ask for a new one.")
        case .addressLocked: return L("Too many wrong codes for this address. Try again tomorrow.")
        case .emailUnavailable: return L("Signing in by email isn't available right now. Try again later.")
        case .slowDown: return L("Too many tries in a row. Wait a few minutes and try again.")
        case .appleFailed: return L("Apple could not sign you in. Try again, or use your email.")
        case .unreachable: return L("Ata could not reach its server. Check your connection and try again.")
        case .sessionEnded: return L("Your session ended. Sign in again to keep syncing.")
        }
    }

    init(_ error: Error) {
        guard case CloudError.refused(_, let code, _) = error else { self = .unreachable; return }
        switch code {
        case "invalid_code", "code_expired": self = .wrongCode
        case "too_many_attempts": self = .tooManyCodes
        case "rate_limited": self = .slowDown
        case "email_unavailable": self = .emailUnavailable
        case "invalid_token", "apple_unavailable": self = .appleFailed
        default: self = .unreachable
        }
    }
}

protocol TokenStore: AnyObject {
    func save(_ token: String)
    func read() -> String?
    /// Without reading the token, which can raise a keychain prompt on a Mac.
    var exists: Bool { get }
    func clear()
}

final class KeychainTokenStore: TokenStore {
    static let account = "ata-cloud-token"
    /// The token is the key to the account. Never in a backup that could be restored onto
    /// another device: each device signs in for itself.
    static let accessible = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    private var account: String { Self.account }

    func save(_ token: String) { Keychain.set(token, for: account, accessible: Self.accessible) }
    func read() -> String? { Keychain.get(account) }
    var exists: Bool { Keychain.has(account) }
    func clear() { Keychain.set(nil, for: account) }
}

/// The optional Ata account on this device: who is signed in, and the token that proves
/// it. Recording and transcribing never need one.
@MainActor
final class AtaAccount: ObservableObject {
    static let shared = AtaAccount()

    enum Change { case signedIn, signedOut, expired, deleted }

    @Published private(set) var user: CloudUser?
    @Published private(set) var busy = false
    /// The address a code was sent to, while the code is waited for.
    @Published private(set) var pendingEmail: String?
    @Published var notice: AccountNotice?

    /// `CloudUpload` listens here.
    var onChange: ((Change) -> Void)?
    /// Given the token just before signing out, while it still works. `CloudUpload` sends the
    /// deletions it holds, so they don't wait for this person to sign in again.
    var beforeSignOut: ((String) async -> Void)?

    private let api: AtaCloudAPI
    private let tokens: TokenStore
    private let fileURL: URL
    private let device: CloudDevice
    private let metrics: UserDefaults
    private var cachedToken: String?
    private var nonce: String?

    init(api: AtaCloudAPI = AtaCloudHTTP(), tokens: TokenStore = KeychainTokenStore(),
         fileURL: URL = Paths.supportDir.appendingPathComponent("account.json"), device: CloudDevice? = nil,
         metrics: UserDefaults = Pref.d) {
        self.api = api
        self.tokens = tokens
        self.fileURL = fileURL
        self.device = device ?? .current
        self.metrics = metrics
    }

    /// Who was signed in, at launch. Never reads the token: on a Mac that can raise a
    /// prompt. An iPhone's keychain outlives the app, so the file has to be there too.
    func applySaved() {
        guard let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(CloudUser.self, from: data) else {
            user = nil
            return
        }
        guard tokens.exists else {
            // account.json came back from a backup or a restore, and the token didn't: it is
            // kept on the device it was made on. Signed out, and asked to sign in again.
            try? FileManager.default.removeItem(at: fileURL)
            cachedToken = nil
            user = nil
            notice = .sessionEnded
            return
        }
        user = saved
    }

    /// Nil when nobody is signed in, or the keychain won't give the token now.
    func token() -> String? {
        guard user != nil else { return nil }
        if cachedToken == nil { cachedToken = tokens.read() }
        return cachedToken
    }

    // MARK: Apple

    /// Whether this build may use Sign in with Apple. Without the entitlement the button
    /// only ever fails, so it is hidden and email is the way in.
    static var appleSignInEntitled: Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "com.apple.developer.applesignin" as CFString, nil) != nil
        #else
        // iOS has no way to ask. `AtaAccountTests` keeps this in step with Ata.entitlements.
        return Bundle.main.object(forInfoDictionaryKey: "AtaAppleSignIn") as? Bool ?? false
        #endif
    }

    /// Apple signs the hash and the server gets the nonce itself, so a token seen on its
    /// way can't be used by anyone else.
    func prepare(_ request: ASAuthorizationAppleIDRequest) {
        request.requestedScopes = [.email]
        request.nonce = newNonce()
    }

    /// Makes a nonce and returns what Apple is given.
    func newNonce() -> String {
        func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
            bytes.map { String(format: "%02x", $0) }.joined()
        }
        let raw = SymmetricKey(size: .bits256).withUnsafeBytes { hex($0) }
        nonce = raw
        return hex(SHA256.hash(data: Data(raw.utf8)))
    }

    func finishApple(_ result: Result<ASAuthorization, Error>) async {
        switch result {
        case .failure(let error):
            // Closing Apple's sheet is an answer, not a failure.
            if (error as? ASAuthorizationError)?.code != .canceled { notice = .appleFailed }
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let token = credential.identityToken.flatMap({ String(data: $0, encoding: .utf8) }) else {
                notice = .appleFailed
                return
            }
            await signInWithApple(identityToken: token,
                                  authorizationCode: credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) })
        }
    }

    func signInWithApple(identityToken: String, authorizationCode: String?) async {
        guard let nonce else { notice = .appleFailed; return }
        self.nonce = nil
        await signIn { [api, device] in
            try await api.signInApple(identityToken: identityToken, nonce: nonce,
                                      authorizationCode: authorizationCode, device: device)
        }
    }

    // MARK: Email

    func startEmail(_ raw: String) async {
        let email = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // The server's own check.
        guard email.range(of: #"^[^\s@<>]{1,64}@[^\s@<>]{1,190}\.[^\s@<>]{2,63}$"#, options: .regularExpression) != nil else {
            notice = .badEmail
            return
        }
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await api.startEmail(email)
            notice = nil
            pendingEmail = email
        } catch {
            // Asking for a code, this means the address is closed for a day, not "ask again".
            let notice = AccountNotice(error)
            self.notice = notice == .tooManyCodes ? .addressLocked : notice
        }
    }

    func verify(code raw: String) async {
        guard let email = pendingEmail else { return }
        // Only five tries: a code that can't be right is not worth one.
        let code = raw.filter { !$0.isWhitespace }
        guard code.count == 6, code.allSatisfy({ $0.isASCII && $0.isNumber }) else { notice = .wrongCode; return }
        await signIn { [api, device] in try await api.verifyEmail(email, code: code, device: device) }
    }

    /// From the code back to the address.
    func cancelEmail() {
        pendingEmail = nil
        notice = nil
    }

    // MARK: Session

    private func signIn(_ call: () async throws -> CloudSession) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let session = try await call()
            try save(session.user)
            tokens.save(session.token)
            cachedToken = session.token
            user = session.user
            pendingEmail = nil
            notice = nil
            // A sign-in that just happened, never a session restored at launch.
            Funnel.countOnce(.accountCreated, defaults: metrics)
            onChange?(.signedIn)
        } catch {
            notice = AccountNotice(error)
        }
    }

    /// Signed out here, even offline, after a few seconds at most for the deletions still
    /// queued. The server is told if it can be.
    func signOut() async {
        guard !busy else { return }
        if let token = token(), let beforeSignOut {
            busy = true
            await beforeSignOut(token)
            busy = false
        }
        // The session may have ended while the deletions were sent.
        let token = token()
        end(.signedOut)
        if let token { try? await api.logout(token: token) }
    }

    /// False when the server didn't confirm it, and then nothing changes here: the
    /// account is still there, and the person has to be able to try again.
    func deleteAccount() async -> Bool {
        guard !busy else { return false }
        guard let token = token() else { notice = .unreachable; return false }
        busy = true
        defer { busy = false }
        do {
            try await api.deleteAccount(token: token)
            end(.deleted)
            return true
        } catch CloudError.refused(401, _, _) {
            sessionExpired(token: token)
        } catch {
            notice = AccountNotice(error)
        }
        return false
    }

    /// The server no longer takes `token`. Ignored when it isn't the current one: the
    /// answer to an old request must not end a new session.
    func sessionExpired(token: String) {
        guard user != nil, token == cachedToken else { return }
        end(.expired)
        notice = .sessionEnded
    }

    private func end(_ change: Change) {
        try? FileManager.default.removeItem(at: fileURL)
        tokens.clear()
        cachedToken = nil
        pendingEmail = nil
        notice = nil
        guard user != nil else { return }
        user = nil
        onChange?(change)
    }

    private func save(_ user: CloudUser) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: fileURL.path, contents: try JSONEncoder().encode(user),
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
