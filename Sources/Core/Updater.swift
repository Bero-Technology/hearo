import AppKit
import CryptoKit
import Foundation

/// Keeps an installed Hearo on the latest release without anyone doing anything.
///
/// The feed is `latest.json`, attached to every GitHub release by CI:
///
///     {"version": "0.2.0", "zip": "https://…/Hearo-0.2.0-macos.zip", "sha256": "…"}
///
/// `releases/latest/download/latest.json` always resolves to the newest release, so there is no
/// server of our own and no API rate limit. On launch and every six hours: read the feed; if it
/// names a newer version, download the zip, check its hash, its bundle ID, its version and its
/// signature, and stage it. The swap happens when no dictation is running: a small script waits
/// for this process to exit, moves the new bundle into place and opens it. A menu-bar app with no
/// window restarts in well under a second, and the permissions carry over because every release is
/// signed with the same designated requirement (see build.sh).
///
/// Only an installed copy updates itself (one in /Applications or ~/Applications). A build run
/// from `build/` is somebody's working tree, and replacing it would be vandalism.
@MainActor
final class Updater {
    static let shared = Updater()

    /// HEARO_UPDATE_FEED overrides it, for testing an update against a local file:// feed.
    static let feed = URL(string: ProcessInfo.processInfo.environment["HEARO_UPDATE_FEED"]
        ?? "https://github.com/Bero-Technology/hearo/releases/latest/download/latest.json")!

    struct Release: Decodable, Equatable {
        let version: String
        let zip: URL
        let sha256: String
    }

    enum State: Equatable {
        case idle
        case checking
        case downloading(String)
        /// A verified bundle waiting for a quiet moment.
        case ready(String)
        case upToDate
        case failed(String)
    }

    private(set) var state: State = .idle
    /// Asked before swapping, so an update never lands in the middle of a sentence.
    var isBusy: () -> Bool = { false }

    private var staged: URL?
    private var timer: Timer?
    private var installPoll: Timer?

    private init() {}

    /// The bundle this process runs from, if it is an installed copy we may replace.
    static var installedBundle: URL? {
        let bundle = Bundle.main.bundleURL.standardizedFileURL
        let parent = bundle.deletingLastPathComponent().path
        let apps = ["/Applications", (NSHomeDirectory() as NSString).appendingPathComponent("Applications")]
        guard bundle.pathExtension == "app", apps.contains(parent) else { return nil }
        return bundle
    }

    func start() {
        guard ConfigStore.shared.config.autoUpdate, Self.installedBundle != nil else {
            L("auto-update off (\(Self.installedBundle == nil ? "not an installed copy" : "turned off in settings"))")
            return
        }
        // Not on the launch path: the first check waits until the app has settled.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.check() }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            MainActor.assumeIsolated { Updater.shared.check() }
        }
    }

    /// `manual` is the menu item: it installs right away instead of waiting, and says what happened.
    func check(manual: Bool = false) {
        switch state {
        case .checking, .downloading: return
        case .ready:
            if manual { installNow() }
            return
        default: break
        }
        guard Self.installedBundle != nil else {
            state = .failed("只有装在「应用程序」里的 Hearo 会自动更新")
            return
        }
        state = .checking
        Task {
            do {
                let release = try await Self.fetchFeed()
                guard Self.isNewer(release.version, than: AppInfo.version) else {
                    L("update: \(AppInfo.version) is current (feed says \(release.version))")
                    state = .upToDate
                    return
                }
                L("update: \(release.version) available, downloading")
                state = .downloading(release.version)
                let bundle = try await Self.download(release)
                staged = bundle
                state = .ready(release.version)
                L("update: \(release.version) verified and staged")
                if manual { installNow() } else { installWhenQuiet() }
            } catch {
                L("update failed: \(error.localizedDescription)")
                state = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Install

    private func installWhenQuiet() {
        installPoll?.invalidate()
        installPoll = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            MainActor.assumeIsolated {
                let updater = Updater.shared
                guard !updater.isBusy() else { return }
                updater.installPoll?.invalidate()
                updater.installNow()
            }
        }
    }

    private func installNow() {
        guard let staged, let destination = Self.installedBundle else { return }
        guard !isBusy() else { installWhenQuiet(); return }
        // Moves only, so the bundle is never half-copied: the old one is kept aside until the new
        // one is in place, and put back if anything fails.
        let script = """
        pid="$1"; new="$2"; dest="$3"
        for _ in $(seq 1 100); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
        rm -rf "$dest.old"
        if mv "$dest" "$dest.old" && mv "$new" "$dest"; then
          rm -rf "$dest.old"
        else
          [ -d "$dest.old" ] && [ ! -d "$dest" ] && mv "$dest.old" "$dest"
        fi
        xattr -dr com.apple.quarantine "$dest" 2>/dev/null
        open "$dest"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", script, "hearo-update",
                             "\(ProcessInfo.processInfo.processIdentifier)", staged.path, destination.path]
        do {
            try process.run()
        } catch {
            state = .failed("启动更新失败：\(error.localizedDescription)")
            return
        }
        L("update: restarting into the new version")
        ConfigStore.shared.flushPendingSave()
        NSApp.terminate(nil)
    }

    // MARK: - Steps (static, so they can be tested without the app)

    nonisolated static func fetchFeed() async throws -> Release {
        var request = URLRequest(url: feed, timeoutInterval: 30)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard feed.isFileURL || (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure("读不到更新信息（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        return try JSONDecoder().decode(Release.self, from: data)
    }

    nonisolated static func download(_ release: Release) async throws -> URL {
        let (file, response) = try await URLSession.shared.download(from: release.zip)
        guard release.zip.isFileURL || (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure("下载更新失败")
        }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == release.sha256.lowercased() else { throw Failure("更新包校验不对，没装") }

        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("hearo-update-\(release.version)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try run("/usr/bin/ditto", ["-x", "-k", file.path, work.path])
        let app = work.appendingPathComponent("\(AppInfo.name).app")

        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == AppInfo.bundleID else { throw Failure("更新包不是 Hearo") }
        guard info?["CFBundleShortVersionString"] as? String == release.version else {
            throw Failure("更新包的版本号对不上")
        }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        return app
    }

    /// Dotted numeric comparison: 0.10.0 is newer than 0.9.3. Anything unparseable is not newer.
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ v: String) -> [Int]? {
            let trimmed = v.hasPrefix("v") ? String(v.dropFirst()) : v
            let p = trimmed.split(separator: ".").map { Int($0) }
            return p.contains(nil) || p.isEmpty ? nil : p.compactMap { $0 }
        }
        guard let a = parts(candidate), let b = parts(current) else { return false }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    nonisolated private static func run(_ tool: String, _ args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure("\((tool as NSString).lastPathComponent) 失败（\(process.terminationStatus)）")
        }
    }
}
