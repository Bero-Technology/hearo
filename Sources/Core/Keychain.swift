import Foundation
import Security

/// The Soniox key lives in the login keychain, not in a config file.
///
/// A 0600 JSON file is readable by anything running as the user, ends up in Time Machine and
/// in `cat ~/Library/...` screen shares, and is easy to leak when someone zips their app
/// support folder for a bug report. The keychain is encrypted at rest and access-controlled
/// per app.
enum Keychain {
    static let sonioxAccount = "soniox-api-key"

    static func read(_ account: String, service: String = AppInfo.bundleID) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            if status != errSecItemNotFound { L("keychain read failed: \(status)") }
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func write(_ value: String, to account: String) -> Bool {
        let identity: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppInfo.bundleID,
            kSecAttrAccount as String: account,
        ]
        guard !value.isEmpty else { return delete(account) }

        let payload: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            // The app can start at login, before the user unlocks anything by hand.
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let updated = SecItemUpdate(identity as CFDictionary, payload as CFDictionary)
        if updated == errSecSuccess { return true }
        if updated == errSecItemNotFound {
            let added = SecItemAdd(identity.merging(payload) { current, _ in current } as CFDictionary, nil)
            if added != errSecSuccess { L("keychain add failed: \(added)") }
            return added == errSecSuccess
        }
        L("keychain update failed: \(updated)")
        return false
    }

    @discardableResult
    static func delete(_ account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppInfo.bundleID,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
