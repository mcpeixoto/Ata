import Foundation
import Security

/// Minimal Keychain wrapper. What it holds never goes to `UserDefaults` or to
/// any file inside the meeting folders.
enum Keychain {
    private static let service = "ai.interactive.ata"

    /// `accessible` is the item's protection class. Only items that must never leave this
    /// device ask for a `ThisDeviceOnly` one; the rest keep the default.
    static func set(_ value: String?, for account: String, accessible: CFString = kSecAttrAccessibleAfterFirstUnlock) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)

        guard let add = addQuery(value, for: account, accessible: accessible) else { return }
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess { NSLog("Ata: keychain write failed (\(status))") }
    }

    /// What `set` adds. Nil when there is nothing to store.
    static func addQuery(_ value: String?, for account: String, accessible: CFString) -> [String: Any]? {
        guard let value, !value.isEmpty, let data = value.data(using: .utf8) else { return nil }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessible,
        ]
    }

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Whether a key is stored — from its attributes only. Reading the secret
    /// itself can make macOS show a keychain access prompt (any build signed
    /// differently from the one that saved it), and this runs at launch and
    /// every time the setup state is refreshed.
    static func has(_ account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
    }

    /// Where older versions kept an OpenAI API key. Only ever deleted now.
    static let retiredOpenAIKey = "openai-api-key"
}
