import Foundation

struct HistoryEntry: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var date = Date()
    var durationMs = 0
    var text = ""
    /// The app that had focus when the session started (i.e. where the text went).
    var app: String?
    var inserted = false
}

/// Append-only JSONL in Application Support. Plain text on purpose: `grep` should just work.
@MainActor
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

    /// Newest first.
    @Published private(set) var entries: [HistoryEntry] = []

    private let url = AppInfo.supportDir.appendingPathComponent("history.jsonl")
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private init() { load() }

    func load() {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        var loaded: [HistoryEntry] = []
        for line in text.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let entry = try? decoder.decode(HistoryEntry.self, from: data) else { continue }
            loaded.append(entry)
        }
        entries = loaded.reversed()
    }

    func add(_ entry: HistoryEntry) {
        let config = ConfigStore.shared.config
        guard config.keepHistory else { return }

        entries.insert(entry, at: 0)

        // Trimming rewrites the file, so only do it when the limit is actually crossed; the common
        // path stays a single append.
        let limit = config.historyLimit
        if limit > 0, entries.count > limit {
            entries = Array(entries.prefix(limit))
            rewrite()
            return
        }

        guard var line = try? encoder.encode(entry) else { return }
        line.append(0x0A)
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            // First write. Create it 0600 before anything goes in — this file is a plaintext record
            // of every sentence the user has spoken, and the default 0644 makes it readable by any
            // other account and any process on the machine.
            writePrivately(line, to: url)
        }
    }

    /// Delete the file and forget everything. Used by the "don't keep history" switch, because
    /// turning the setting off while leaving the existing log on disk would be a lie.
    func purge() {
        entries = []
        try? FileManager.default.removeItem(at: url)
        L("history purged")
    }

    func delete(_ entry: HistoryEntry) {
        entries.removeAll { $0.id == entry.id }
        rewrite()
    }

    func clearAll() {
        entries = []
        writePrivately(Data(), to: url)
    }

    private func rewrite() {
        var blob = Data()
        for entry in entries.reversed() {
            guard var line = try? encoder.encode(entry) else { continue }
            line.append(0x0A)
            blob.append(line)
        }
        writePrivately(blob, to: url)
    }

    /// Rough "words dictated" counter — CJK has no spaces, so count runs of CJK as characters.
    var totalWords: Int {
        entries.reduce(0) { $0 + HistoryStore.wordCount($1.text) }
    }

    static func wordCount(_ text: String) -> Int {
        var count = 0
        var inLatinRun = false
        for scalar in text.unicodeScalars {
            let isCJK = (0x3040...0x30FF).contains(scalar.value)
                || (0x4E00...0x9FFF).contains(scalar.value)
                || (0xAC00...0xD7AF).contains(scalar.value)
            if isCJK {
                count += 1
                inLatinRun = false
            } else if CharacterSet.alphanumerics.contains(scalar) {
                if !inLatinRun { count += 1 }
                inLatinRun = true
            } else {
                inLatinRun = false
            }
        }
        return count
    }
}
