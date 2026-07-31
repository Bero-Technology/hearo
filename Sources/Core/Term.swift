import Foundation

/// A word Soniox should expect to hear.
///
/// Terms carry where they came from because that is what makes the list maintainable: a list
/// of 300 anonymous strings is unauditable, but "you fixed this by hand 3 weeks ago" and
/// "scraped from your repo" are very different claims about a word.
struct Term: Codable, Equatable, Identifiable {
    enum Source: String, Codable {
        /// Typed in by hand.
        case manual
        /// Learned from an edit you made right after Hearo pasted.
        case learned
        /// Accepted from a scan of your own files or history.
        case seeded

        var label: String {
            switch self {
            case .manual: return "手动"
            case .learned: return "学到的"
            case .seeded: return "扫描"
            }
        }
    }

    var id: String { text.lowercased() }
    var text: String
    var source: Source = .manual
    var addedAt = Date()
    /// How many dictation sessions this term has been sent with.
    var uses = 0
    var enabled = true
}

/// Something Hearo thinks is worth adding, waiting for one click.
///
/// Seeded scans produce hundreds of these, and an edit you made produces one with `replaces`
/// filled in — which is the only case where we know both the wrong and the right spelling.
struct TermSuggestion: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var text: String
    /// The misheard spelling, when we learned this from a correction you made.
    var replaces: String?
    var source: Term.Source = .seeded
    /// Occurrences found while scanning — the ranking signal.
    var count = 1
    var foundAt = Date()
}
