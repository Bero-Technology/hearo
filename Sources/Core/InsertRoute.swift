import Foundation

/// Which apps lie about accepting a direct accessibility write.
///
/// `AXUIElementSetAttributeValue` returns `.success` and the field never changes. Chromium is the
/// archetype, so this covers every Electron app — which, for a dictation tool, is most of where
/// people actually type. Proving the write did nothing means polling the field's value for ~90ms,
/// and until now that cost was paid on *every single insert*, because nothing remembered the
/// answer. One afternoon on one machine: 83 out of 87 dictations rediscovered the same fact.
///
/// The verdict expires. Apps do gain a working accessibility tree between releases, and a
/// permanent blacklist would keep punishing one that has been fixed — while a verdict that is
/// never written down costs 90ms forever. Two weeks is long enough that nobody pays the probe
/// twice in a working day, and short enough that a fixed app comes back on its own.
enum InsertRoute {
    /// How long a "this app lies" verdict stands before it is retested.
    private static let verdictLifetime: TimeInterval = 14 * 24 * 3600

    private static let url = AppInfo.supportDir.appendingPathComponent("insert-routes.json")

    /// Bundle ID → when we last caught it. Touched only from the insert path, which runs on the
    /// main actor; the annotation matches `promptedForTrust` in TextInjector for the same reason.
    nonisolated(unsafe) private static var verdicts: [String: Date] = load()

    /// Pure, and taking `now` as an argument, so the expiry boundary can be tested without
    /// waiting two weeks or reaching into the real store.
    static func isStale(caught: Date, now: Date) -> Bool {
        now.timeIntervalSince(caught) >= verdictLifetime
    }

    static func lies(_ bundleID: String) -> Bool {
        guard let caught = verdicts[bundleID] else { return false }
        guard !isStale(caught: caught, now: Date()) else {
            // Expired: forget it and let this insert do the probe again.
            verdicts.removeValue(forKey: bundleID)
            save()
            return false
        }
        return true
    }

    static func remember(_ bundleID: String) {
        guard verdicts[bundleID] == nil else { return }
        verdicts[bundleID] = Date()
        L("\(bundleID) drops direct writes — routing it straight to ⌘V from now on")
        save()
    }

    static func clear(_ bundleID: String) {
        guard verdicts.removeValue(forKey: bundleID) != nil else { return }
        L("\(bundleID) accepts direct writes again — dropping the ⌘V shortcut")
        save()
    }

    // MARK: - Storage

    /// Nothing here is a secret and nothing here is required: a corrupt or missing file costs one
    /// probe per app, so it is read best-effort and never allowed to throw on the launch path.
    private static func load() -> [String: Date] {
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONDecoder().decode([String: Double].self, from: data)
        else { return [:] }
        return raw.mapValues { Date(timeIntervalSince1970: $0) }
    }

    private static func save() {
        let raw = verdicts.mapValues { $0.timeIntervalSince1970 }
        guard let data = try? JSONEncoder().encode(raw) else { return }
        writePrivately(data, to: url)
    }
}
