import Foundation
import Security

/// API keys live in your login Keychain, one per assistant (account = the
/// assistant's id), never in UserDefaults or on disk in plain text.
/// Keychain Access shows them as "Hark API key".
enum APIKeychain {
    private static let service = "com.atins.hark.api-key"

    enum KeychainError: LocalizedError {
        case failed(OSStatus)

        var errorDescription: String? {
            switch self {
            case .failed(let status):
                "Couldn't save the API key to the Keychain (\(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"))."
            }
        }
    }

    static func save(_ key: String, for assistantID: UUID) throws {
        delete(for: assistantID)
        let item: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: assistantID.uuidString,
            kSecAttrLabel: "Hark API key",
            kSecValueData: Data(key.utf8),
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.failed(status) }
    }

    static func key(for assistantID: UUID) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: assistantID.uuidString,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(for assistantID: UUID) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: assistantID.uuidString,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
