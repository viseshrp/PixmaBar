import Foundation
import Security

/// Lightweight macOS Keychain wrapper storing Canon Remote UI `ADMIN` passwords and OAuth tokens securely.
public enum KeychainStore {
    public static let defaultService = "com.pixmabar.canon-rui-admin"

    public static func savePassword(_ password: String, account: String, service: String = defaultService) -> Bool {
        saveData(Data(password.utf8), account: account, service: service)
    }

    public static func loadPassword(account: String, service: String = defaultService) -> String? {
        guard let data = loadData(account: account, service: service) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func deletePassword(account: String, service: String = defaultService) {
        deleteData(account: account, service: service)
    }

    public static func saveData(_ data: Data, account: String, service: String = defaultService) -> Bool {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData] = data
        addQuery[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlocked
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        return status == errSecSuccess
    }

    public static func loadData(account: String, service: String = defaultService) -> Data? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return data
    }

    public static func deleteData(account: String, service: String = defaultService) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
