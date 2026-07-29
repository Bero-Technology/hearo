import Foundation
import os

/// Everything about the app's identity lives here so renaming is a one-line change
/// (keep in sync with APP_NAME / BUNDLE_ID in build.sh).
enum AppInfo {
    static let name = "Quill"
    static let bundleID = "com.henryzhang.quill"
    static let version = "0.1.0"

    /// ~/Library/Application Support/Quill — created on first access.
    static let supportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
}

private let osLog = Logger(subsystem: AppInfo.bundleID, category: "app")

/// Logs to both unified logging (Console.app) and stderr, so `./build/Quill.app/Contents/MacOS/Quill`
/// from a terminal is a usable debug loop.
///
/// `.notice` rather than `.info` on purpose: info-level messages are not persisted, so they are
/// invisible to `log show` after the fact — which is exactly when you need them.
func L(_ message: String) {
    osLog.notice("\(message, privacy: .public)")
    FileHandle.standardError.write(Data("[\(AppInfo.name)] \(message)\n".utf8))
}
