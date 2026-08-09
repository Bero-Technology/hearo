import Foundation

/// Builds a starting vocabulary out of material you have already written.
///
/// An empty term list is the reason personal dictionaries never get used: the words you need
/// are exactly the ones you never think to type in. Your own repos, notes and past transcripts
/// already contain them, hundreds of times over, with the right spelling and capitalisation.
enum Seeder {
    /// Text-ish files worth reading. Deliberately narrow — no point scanning binaries.
    private static let extensions: Set<String> = [
        "md", "markdown", "txt", "swift", "ts", "tsx", "js", "jsx", "py", "rb", "go", "rs",
        "java", "kt", "c", "h", "cpp", "sh", "yml", "yaml", "toml", "json",
    ]
    private static let fileLimit = 400
    private static let byteBudget = 6 * 1024 * 1024
    /// Appearing once is noise; appearing repeatedly is vocabulary.
    private static let minimumOccurrences = 3

    struct Result {
        var suggestions: [TermSuggestion]
        var filesScanned: Int
    }

    /// Walks a folder and proposes the recurring identifiers and proper nouns it contains.
    /// Runs off the main thread.
    static func scanFolder(_ root: URL, limit: Int = 250) -> Result {
        var corpus = ""
        var scanned = 0
        var bytes = 0

        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return Result(suggestions: [], filesScanned: 0)
        }

        for case let url as URL in walker {
            guard scanned < fileLimit, bytes < byteBudget else { break }
            // Dependency and build directories are somebody else's vocabulary.
            let path = url.path
            if path.contains("/node_modules/") || path.contains("/.git/")
                || path.contains("/build/") || path.contains("/target/") || path.contains("/dist/") {
                walker.skipDescendants()
                continue
            }
            // Files whose whole job is to hold credentials. TermExtractor rejects things that
            // *look* like keys, but not reading the file at all is the cheaper guarantee.
            let name = url.lastPathComponent.lowercased()
            if name.hasPrefix(".env") || name.contains("secret") || name.contains("credential")
                || name.contains("password") || name.hasSuffix(".pem") || name.hasSuffix(".key") {
                continue
            }
            guard extensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  (values.fileSize ?? 0) < 512 * 1024,
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            corpus += text + "\n"
            bytes += text.utf8.count
            scanned += 1
        }

        return Result(suggestions: suggest(from: corpus, limit: limit, source: .seeded), filesScanned: scanned)
    }

    /// Your own past transcripts: whatever you dictate often is by definition your vocabulary.
    static func scanTranscripts(_ entries: [HistoryEntry], limit: Int = 120) -> Result {
        let corpus = entries.map(\.text).joined(separator: "\n")
        return Result(suggestions: suggest(from: corpus, limit: limit, source: .seeded),
                      filesScanned: entries.count)
    }

    private static func suggest(from corpus: String, limit: Int, source: Term.Source) -> [TermSuggestion] {
        TermExtractor.candidates(in: corpus, limit: limit * 3)
            .filter { $0.count >= minimumOccurrences }
            .prefix(limit)
            .map { TermSuggestion(text: $0.term, replaces: nil, source: source, count: $0.count) }
    }
}
