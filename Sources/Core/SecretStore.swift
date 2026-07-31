import Foundation
import Security

/// Where the Soniox key lives — decided by whether this build has a stable code signature.
///
/// The keychain is the right home for a secret, but its access control is bound to the app's
/// code identity. An ad-hoc signature (`codesign -s -`, the default here) has no certificate,
/// so its identity is the code hash, which changes on every single build. macOS then treats
/// each build as a stranger and puts up an approval dialog — and `SecItemCopyMatching` blocks
/// until that dialog is answered. Measured on this machine: a rebuilt app sat wedged in
/// `ClientSession::decrypt` indefinitely, with dictation silently dead the whole time.
///
/// So: a real signing identity (Developer ID, or a free self-signed certificate — see
/// CODESIGN_IDENTITY in build.sh) gets the keychain, because its ACL survives rebuilds and it
/// never prompts. Everything else gets a 0600 file, which is no worse than what most
/// single-user Mac tools do and never blocks on a dialog that nobody can see.
enum SecretStore {
    private static let account = "soniox-api-key"
    private static var fileURL: URL {
        AppInfo.supportDir.appendingPathComponent("credentials.json")
    }

    /// True when this binary is signed with an actual certificate rather than ad-hoc.
    static let usesKeychain: Bool = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var info: CFDictionary?
        let status = SecCodeCopySigningInformation(
            unsafeBitCast(code, to: SecStaticCode.self),
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &info
        )
        guard status == errSecSuccess,
              let dictionary = info as? [String: Any] else { return false }
        // Ad-hoc signatures carry no certificate chain; a real identity always does.
        let certificates = dictionary[kSecCodeInfoCertificates as String] as? [Any] ?? []
        return !certificates.isEmpty
    }()

    static var backendDescription: String {
        usesKeychain ? "登录钥匙串" : "本地文件（0600）"
    }

    // MARK: - Access

    /// May block if the keychain decides to ask the user. Always call off the main thread.
    static func read() -> String? {
        usesKeychain ? readKeychain() : readFile()
    }

    static func write(_ value: String) {
        if usesKeychain {
            writeKeychain(value)
        } else {
            writeFile(value)
        }
    }

    /// A key stored by an earlier build that used a different backend or a different bundle ID.
    /// Best effort, off the main thread, and never required for the app to work.
    static func adoptLegacy() -> String? {
        if let fromFile = readFile(), !fromFile.isEmpty { return fromFile }
        // Only probe the keychain when this build can read it without an approval dialog.
        // Probing from an ad-hoc build is how you get a modal nobody asked for, blocking a
        // background thread forever. Those users paste the key once instead.
        guard usesKeychain else { return nil }
        for service in [AppInfo.bundleID] + AppInfo.previousBundleIDs {
            if let key = readKeychain(service: service), !key.isEmpty {
                L("adopted the API key from the \(service) keychain item")
                return key
            }
        }
        return nil
    }

    // MARK: - File backend

    private static func readFile() -> String? {
        guard let data = try? Data(contentsOf: fileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return nil }
        return object[account]
    }

    private static func writeFile(_ value: String) {
        guard !value.isEmpty else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        guard let data = try? JSONSerialization.data(withJSONObject: [account: value]) else { return }
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: fileURL.path
        )
    }

    // MARK: - Keychain backend

    private static func readKeychain(service: String = AppInfo.bundleID) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func writeKeychain(_ value: String) {
        let identity: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppInfo.bundleID,
            kSecAttrAccount as String: account,
        ]
        guard !value.isEmpty else {
            SecItemDelete(identity as CFDictionary)
            return
        }
        let payload: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        if SecItemUpdate(identity as CFDictionary, payload as CFDictionary) == errSecItemNotFound {
            SecItemAdd(identity.merging(payload) { current, _ in current } as CFDictionary, nil)
        }
    }
}
