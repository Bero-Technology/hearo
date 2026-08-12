import Foundation
import Security

/// One question, asked once: is this build signed with a real certificate, or ad-hoc?
///
/// Two unrelated-looking things hang off the answer, and both bite hard when it is "ad-hoc":
///
///   - **Keychain access control** is bound to the code identity, so an ad-hoc build gets an
///     approval dialog on every rebuild — and `SecItemCopyMatching` blocks until it is answered.
///     See SecretStore.
///   - **TCC grants** (Accessibility, microphone) are bound to the same identity. An ad-hoc
///     signature's designated requirement is literally `cdhash H"…"`, so a rebuild invalidates
///     every grant while System Settings goes on showing the checkbox ticked, because the path
///     and bundle ID did not change. See TextInjector.
enum CodeSignature {
    /// True when this binary carries a certificate chain — Developer ID, or a free self-signed
    /// certificate. False for `codesign -s -`.
    static let hasCertificate: Bool = {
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
        let certificates = dictionary[kSecCodeInfoCertificates as String] as? [Any] ?? []
        return !certificates.isEmpty
    }()

    /// Ad-hoc: permissions granted to this app die on the next `./build.sh`.
    static var grantsDieOnRebuild: Bool { !hasCertificate }

    /// The one command that clears a grant which now points at a dead code hash. Removing the
    /// entry is the part that matters — toggling the stale checkbox off and on does not always
    /// rewrite the requirement.
    static let resetAccessibilityCommand = "tccutil reset Accessibility \(AppInfo.bundleID)"
}
