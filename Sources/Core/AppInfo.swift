import Foundation
import os

/// Everything about the app's identity lives here so renaming is a one-line change
/// (keep in sync with APP_NAME / BUNDLE_ID in build.sh).
enum AppInfo {
    static let name = "Hearo"
    static let bundleID = "com.henryzhang.hearo"
    /// From the bundle, which build.sh stamps (CI stamps it from the release tag). A bare binary —
    /// the self-test — has no bundle version and reports 0.0.0, which never looks newer than anything.
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"

    /// Names and identifiers this app has shipped under, newest first. A rename should never
    /// cost the user their key, their settings or their history, so both the keychain lookup
    /// and the support directory fall back through these.
    static let previousNames = ["Blurt", "Quill"]
    static let previousBundleIDs = ["com.henryzhang.blurt", "com.henryzhang.quill"]

    /// ~/Library/Application Support/Hearo — created on first access, adopting a previous
    /// install's files if this is the first run under a new name.
    static let supportDir: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent(name, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // Everything in here is what you said, what you told it to expect, and (on ad-hoc builds)
        // the API key. None of it is any other account's business.
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        // Runs before any reader touches these files, because everything goes through here.
        for file in ["config.json", "history.jsonl"] {
            let destination = dir.appendingPathComponent(file)
            guard !fm.fileExists(atPath: destination.path) else { continue }
            for previous in previousNames {
                let source = base.appendingPathComponent(previous).appendingPathComponent(file)
                guard fm.fileExists(atPath: source.path) else { continue }
                try? fm.copyItem(at: source, to: destination)
                break
            }
        }
        // Tighten anything an older build already created at 0644. Without this pass those files
        // stay world-readable indefinitely — history.jsonl in particular is only ever *appended*
        // to through a file handle, which never revisits permissions.
        for file in ["config.json", "history.jsonl", "vocabulary.json", "credentials.json"] {
            let path = dir.appendingPathComponent(file).path
            guard fm.fileExists(atPath: path),
                  let mode = (try? fm.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber,
                  mode.intValue & 0o077 != 0 else { continue }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            L("tightened \(file) to 0600")
        }
        return dir
    }()
}

/// Writes `data` to `url` such that it is never, even briefly, readable by anyone else.
///
/// `Data.write(options: .atomic)` lands at 0644 and a `chmod` afterwards leaves a window where the
/// file is world-readable — measured, not assumed. Creating the file with 0600 *first* closes it.
/// Atomicity is given up in exchange, which is the right trade for these files: a torn write costs
/// one file of settings or history, a leaked one costs the contents.
func writePrivately(_ data: Data, to url: URL) {
    let fm = FileManager.default
    if !fm.fileExists(atPath: url.path) {
        fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
    }
    do {
        try data.write(to: url)
    } catch {
        L("failed to write \(url.lastPathComponent): \(error.localizedDescription)")
        return
    }
    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

private let osLog = Logger(subsystem: AppInfo.bundleID, category: "app")

/// Logs to both unified logging (Console.app) and stderr, so `./build/Hearo.app/Contents/MacOS/Hearo`
/// from a terminal is a usable debug loop.
///
/// `.notice` rather than `.info` on purpose: info-level messages are not persisted, so they are
/// invisible to `log show` after the fact — which is exactly when you need them.
func L(_ message: String) {
    osLog.notice("\(message, privacy: .public)")
    FileHandle.standardError.write(Data("[\(AppInfo.name)] \(message)\n".utf8))
}

/// For log lines that contain what the user said or typed.
///
/// `L` marks everything `.public`, which is what makes it useful — the messages survive in the
/// unified log and `log show` can find them after the fact. That is exactly wrong for user content:
/// `.public` text is persisted system-wide, readable by anything with log access, and swept up in a
/// sysdiagnose. Here the content is redacted in the unified log and printed only to stderr, where
/// it is visible when you are watching a foreground run and nowhere else.
func LPrivate(_ label: String, _ content: String) {
    osLog.notice("\(label, privacy: .public): \(content, privacy: .private)")
    FileHandle.standardError.write(Data("[\(AppInfo.name)] \(label): \(content)\n".utf8))
}
