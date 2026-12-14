import Foundation
import Security

public enum KeychainError: Error {
    case saveFailed(OSStatus)
}

public enum KeychainStore {
    private static var baseQuery: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.toby.roast",
        kSecAttrAccount as String: "github-token",
    ] }

    public static func saveToken(_ token: String) throws {
        SecItemDelete(baseQuery as CFDictionary)
        let attributes = baseQuery.merging([kSecValueData as String: Data(token.utf8)]) { $1 }
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeychainError.saveFailed(status)
        }
    }

    public static func loadToken() -> String? {
        let query = baseQuery.merging([
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]) { $1 }
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
