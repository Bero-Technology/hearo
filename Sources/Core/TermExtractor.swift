import Foundation

/// Pulls the words worth telling Soniox about out of a blob of text.
///
/// The goal is *not* "every word" — a diluted context list biases nothing. What matters is the
/// shapes a speech model has never seen: identifiers (`audio_note`, `stt-rt-v5`), CamelCase
/// (`SonioxClient`), acronyms (`TCC`, `PCM`), and capitalised words that are not just the start
/// of a sentence. Those are exactly the words that come back wrong.
enum TermExtractor {
    /// Ordered by how confident we are that a match is a real term.
    private static let patterns = [
        // audio_note, stt-rt-v5, claude-opus-5
        "[A-Za-z][A-Za-z0-9]*(?:[._-][A-Za-z0-9]+)+",
        // SonioxClient, camelCase, NSPasteboard
        "[a-zA-Z]+(?:[A-Z][a-z0-9]+)+",
        // TCC, PCM, API (not "I", not whole shouted sentences)
        "[A-Z]{2,6}",
        // Soniox, Convex, Henry
        "[A-Z][a-z]{2,15}",
    ]

    /// Words that are capitalised constantly because they start sentences, plus the shouty
    /// abbreviations that show up in every UI. Sending these would waste the budget.
    private static let stopwords: Set<String> = [
        "the", "this", "that", "these", "those", "there", "then", "than", "and", "but", "for",
        "with", "from", "into", "your", "you", "our", "not", "are", "was", "were", "have", "has",
        "had", "can", "will", "would", "should", "could", "just", "like", "what", "when", "where",
        "who", "why", "how", "all", "any", "some", "one", "two", "new", "now", "get", "got",
        "make", "made", "use", "used", "see", "saw", "want", "need", "here", "his", "her", "she",
        "him", "they", "them", "their", "its", "about", "after", "before", "over", "under",
        "more", "most", "only", "also", "very", "such", "same", "other", "each", "both", "well",
        "back", "down", "out", "off", "own", "too", "let", "say", "said", "yes", "and", "add",
        "ok", "okay", "id", "ui", "ux", "os", "am", "pm", "http", "https", "www", "com", "org",
        "html", "css", "png", "jpg", "pdf", "url", "api", "app", "apps", "file", "files", "edit",
        "view", "help", "menu", "open", "close", "save", "search", "settings", "cancel", "done",
        "next", "back", "home", "page", "text", "name", "type", "size", "time", "date", "user",
    ]

    /// `limit` caps the result; ranking is by occurrence count, so the words you actually keep
    /// saying win over one-off noise.
    static func candidates(in text: String, limit: Int) -> [(term: String, count: Int)] {
        guard !text.isEmpty else { return [] }
        var counts: [String: (display: String, count: Int)] = [:]

        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            regex.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let match, let found = Range(match.range, in: text) else { return }
                let candidate = String(text[found])
                guard isPlausible(candidate) else { return }
                let key = candidate.lowercased()
                if let existing = counts[key] {
                    counts[key] = (existing.display, existing.count + 1)
                } else {
                    counts[key] = (candidate, 1)
                }
            }
        }

        return counts.values
            .sorted { $0.count == $1.count ? $0.display < $1.display : $0.count > $1.count }
            .prefix(limit)
            .map { (term: $0.display, count: $0.count) }
    }

    static func isPlausible(_ candidate: String) -> Bool {
        guard candidate.count >= 3, candidate.count <= 40 else { return false }
        guard !stopwords.contains(candidate.lowercased()) else { return false }
        // Pure numbers, or anything mostly digits, are not vocabulary.
        let letters = candidate.filter(\.isLetter).count
        return letters >= 2
    }
}
