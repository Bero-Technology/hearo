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
        entries.insert(entry, at: 0)
        guard var line = try? encoder.encode(entry) else { return }
        line.append(0x0A)
        if FileManager.default.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: url, options: .atomic)
        }
    }

    func delete(_ entry: HistoryEntry) {
        entries.removeAll { $0.id == entry.id }
        rewrite()
    }

    func clearAll() {
        entries = []
        try? Data().write(to: url, options: .atomic)
    }

    private func rewrite() {
        var blob = Data()
        for entry in entries.reversed() {
            guard var line = try? encoder.encode(entry) else { continue }
            line.append(0x0A)
            blob.append(line)
        }
        try? blob.write(to: url, options: .atomic)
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
