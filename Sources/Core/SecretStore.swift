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
    /// Which secret. Both backends key on this, so a second secret costs no extra plumbing.
    enum Account: String {
        case soniox = "soniox-api-key"
        case anthropic = "anthropic-api-key"
    }

    private static let account = Account.soniox.rawValue
    private static var fileURL: URL {
        AppInfo.supportDir.appendingPathComponent("credentials.json")
    }

    /// True when this binary is signed with an actual certificate rather than ad-hoc.
    static let isSigned: Bool = {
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

    /// Deliberately false, and not because the keychain is the wrong place for a secret.
    ///
    /// A stable signing certificate fixes TCC — Accessibility and microphone grants now survive
    /// every rebuild, which was the whole point of getting one. It does **not** fix the login
    /// keychain's access control: that ACL trusts a snapshot of the *code*, not the certificate.
    /// Evidence rather than theory — after nine reinstalls the item had accumulated five ACL
    /// entries, one per build, and still prompted. Every 始终允许 adds an entry for an identity
    /// that the next build invalidates, so the dialog can never be answered for good, and until it
    /// is answered the key cannot be read and dictation is dead.
    ///
    /// A 0600 file in the user's own home directory is a smaller thing than the keychain, and it
    /// is what this tool actually needs: single user, single machine, no sync. Revisit if this
    /// ever ships under a Developer ID, where the ACL can be bound to something that outlives a
    /// compile.
    static var usesKeychain: Bool { false }

    static var backendDescription: String {
        usesKeychain ? "登录钥匙串" : "本地文件（0600）"
    }

    /// Remove the keychain item once its contents are safely in the file. Best effort: a leftover
    /// item is only clutter, but a prompt for one nobody reads any more is not.
    static func releaseKeychainItem(_ account: Account = .soniox) {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppInfo.bundleID,
            kSecAttrAccount as String: account.rawValue,
        ] as CFDictionary)
        L("removed the keychain item — the key lives in the 0600 file now")
    }

    // MARK: - Access

    /// May block if the keychain decides to ask the user. Always call off the main thread.
    static func read(_ account: Account = .soniox) -> String? {
        usesKeychain ? readKeychain(account: account.rawValue) : readFile(account.rawValue)
    }

    @discardableResult
    static func write(_ value: String, account: Account = .soniox) -> Bool {
        if usesKeychain {
            return writeKeychain(value, account: account.rawValue)
        }
        writeFile(value, account: account.rawValue)
        return true
    }

    /// Store a secret and take ownership of the keychain item outright.
    ///
    /// Updating an item some *earlier* build created leaves that build's access control in place,
    /// and that is exactly how "Hearo wants to access your keychain" comes back on every single
    /// launch: the ACL names a code identity that no longer exists, so nobody is ever on the list
    /// and no amount of clicking 始终允许 can put them there. Deleting first and adding fresh makes
    /// the item belong to whoever is running now — for a signed build, to the certificate, which is
    /// the thing that survives the next rebuild.
    @discardableResult
    static func reclaim(_ value: String, account: Account = .soniox) -> Bool {
        guard usesKeychain else {
            writeFile(value, account: account.rawValue)
            return true
        }
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppInfo.bundleID,
            kSecAttrAccount as String: account.rawValue,
        ] as CFDictionary)
        return writeKeychain(value, account: account.rawValue)
    }

    /// Drop the plaintext copy once the secret is provably somewhere better.
    ///
    /// Only ever called with a keychain write that has already reported success — deleting on the
    /// assumption that it worked is how you lose someone's API key. Removes just this account's
    /// entry, and the file itself only when nothing is left in it.
    static func discardLegacyFile(account: Account = .soniox) {
        guard usesKeychain,
              let data = try? Data(contentsOf: fileURL),
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: String]
        else { return }
        guard object.removeValue(forKey: account.rawValue) != nil else { return }
        if object.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
            L("removed the plaintext credentials file — the key lives in the keychain now")
        } else if let rest = try? JSONSerialization.data(withJSONObject: object) {
            writePrivately(rest, to: fileURL)
        }
    }

    /// A key stored by an earlier build that used a different backend or a different bundle ID.
    /// Best effort, off the main thread, and never required for the app to work.
    static func adoptLegacy() -> String? {
        if let fromFile = readFile(), !fromFile.isEmpty { return fromFile }
        // One probe, to carry a key left in the keychain by an earlier build over to the file.
        // Only from a signed build: an ad-hoc one blocks on a modal nobody asked for, forever.
        guard isSigned else { return nil }
        for service in [AppInfo.bundleID] + AppInfo.previousBundleIDs {
            if case .value(let key) = readKeychainDetailed(service: service), !key.isEmpty {
                L("adopted the API key from the \(service) keychain item")
                return key
            }
        }
        return nil
    }

    // MARK: - File backend

    private static func readFile(_ account: String = Account.soniox.rawValue) -> String? {
        guard let data = try? Data(contentsOf: fileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return nil }
        return object[account]
    }

    private static func writeFile(_ value: String, account: String = Account.soniox.rawValue) {
        // Merge: the file holds every secret, so writing one must not drop the others.
        var stored = (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]
        if value.isEmpty {
            stored.removeValue(forKey: account)
        } else {
            stored[account] = value
        }
        guard !stored.isEmpty else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        guard let data = try? JSONSerialization.data(withJSONObject: stored) else { return }
        // Create with 0600 *before* writing rather than tightening afterwards: an atomic write
        // lands at 0644 and a chmod after the fact leaves a window where the key is readable.
        let fm = FileManager.default
        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? data.write(to: fileURL)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    // MARK: - Keychain backend

    /// What the keychain actually said.
    ///
    /// "Not stored" and "could not answer" are different facts and need different reactions:
    /// the first means ask the user for a key, the second means try again. Collapsing both into
    /// `nil` is how the app came to tell someone 先配置 Soniox API Key about a key that was sitting
    /// in their keychain the whole time — and it only surfaced once the plaintext file that used to
    /// paper over it was cleaned up.
    enum Outcome {
        case value(String)
        case missing
        case unavailable(OSStatus)
    }

    static func readDetailed(_ account: Account = .soniox) -> Outcome {
        guard usesKeychain else {
            if let value = readFile(account.rawValue), !value.isEmpty { return .value(value) }
            return .missing
        }
        return readKeychainDetailed(account: account.rawValue)
    }

    private static func readKeychainDetailed(
        service: String = AppInfo.bundleID, account: String = Account.soniox.rawValue
    ) -> Outcome {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data, let text = String(data: data, encoding: .utf8) else {
                return .unavailable(status)
            }
            return text.isEmpty ? .missing : .value(text)
        case errSecItemNotFound:
            return .missing
        default:
            // Locked keychain, a denied prompt, a transient failure — all recoverable, none of them
            // "the user never gave us a key".
            L("keychain read failed (OSStatus \(status)) — treating it as unknown, not as empty")
            return .unavailable(status)
        }
    }

    private static func readKeychain(
        service: String = AppInfo.bundleID, account: String = Account.soniox.rawValue
    ) -> String? {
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

    @discardableResult
    private static func writeKeychain(_ value: String, account: String = Account.soniox.rawValue) -> Bool {
        let identity: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppInfo.bundleID,
            kSecAttrAccount as String: account,
        ]
        guard !value.isEmpty else {
            SecItemDelete(identity as CFDictionary)
            return true
        }
        let payload: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let updated = SecItemUpdate(identity as CFDictionary, payload as CFDictionary)
        if updated == errSecItemNotFound {
            return SecItemAdd(identity.merging(payload) { current, _ in current } as CFDictionary, nil)
                == errSecSuccess
        }
        return updated == errSecSuccess
    }
}
