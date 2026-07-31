import Foundation
import os

/// Everything about the app's identity lives here so renaming is a one-line change
/// (keep in sync with APP_NAME / BUNDLE_ID in build.sh).
enum AppInfo {
    static let name = "Hearo"
    static let bundleID = "com.henryzhang.hearo"
    static let version = "0.1.0"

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
        return dir
    }()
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
