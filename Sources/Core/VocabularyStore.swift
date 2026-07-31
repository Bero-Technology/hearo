import Foundation

/// Owns the term list and the suggestion queue.
///
/// Kept in its own file rather than config.json: this grows to hundreds of entries and gets
/// rewritten on every session (use counts), and config.json should stay something you can open
/// and read.
@MainActor
final class VocabularyStore: ObservableObject {
    static let shared = VocabularyStore()

    @Published private(set) var terms: [Term] = []
    /// Newest / highest-count first.
    @Published private(set) var suggestions: [TermSuggestion] = []

    private let url = AppInfo.supportDir.appendingPathComponent("vocabulary.json")

    private struct Payload: Codable {
        var terms: [Term] = []
        var suggestions: [TermSuggestion] = []
    }

    private init() {
        load()
    }

    // MARK: - Reading

    /// The enabled terms, most recently added first, for sending to Soniox.
    var activeTerms: [String] {
        terms.filter(\.enabled).map(\.text)
    }

    func contains(_ text: String) -> Bool {
        let key = text.lowercased()
        return terms.contains { $0.id == key }
    }

    // MARK: - Writing

    @discardableResult
    func add(_ text: String, source: Term.Source) -> Bool {
        let clean = text.trimmed
        guard !clean.isEmpty, !contains(clean) else { return false }
        terms.insert(Term(text: clean, source: source), at: 0)
        save()
        return true
    }

    func remove(_ term: Term) {
        terms.removeAll { $0.id == term.id }
        save()
    }

    func setEnabled(_ term: Term, _ enabled: Bool) {
        guard let index = terms.firstIndex(where: { $0.id == term.id }) else { return }
        terms[index].enabled = enabled
        save()
    }

    /// Called once per session with the terms actually sent, so the list can be sorted and
    /// pruned by real usage later.
    func recordUse(of sent: [String]) {
        guard !sent.isEmpty else { return }
        let keys = Set(sent.map { $0.lowercased() })
        for index in terms.indices where keys.contains(terms[index].id) {
            terms[index].uses += 1
        }
        save()
    }

    // MARK: - Suggestions

    func propose(_ suggestion: TermSuggestion) {
        // Already known, or already queued — nothing to ask about.
        guard !contains(suggestion.text) else { return }
        let key = suggestion.text.lowercased()
        if let index = suggestions.firstIndex(where: { $0.text.lowercased() == key }) {
            suggestions[index].count += suggestion.count
            save()
            return
        }
        suggestions.append(suggestion)
        suggestions.sort { $0.count > $1.count }
        save()
    }

    func propose(contentsOf batch: [TermSuggestion]) {
        for suggestion in batch { propose(suggestion) }
    }

    /// Accepting a suggestion that came from an edit also writes the correction rule, since
    /// that is the one case where both spellings are known for certain.
    func accept(_ suggestion: TermSuggestion) {
        add(suggestion.text, source: suggestion.source)
        if let wrong = suggestion.replaces, !wrong.isEmpty {
            var config = ConfigStore.shared.config
            let alreadyThere = config.corrections.contains {
                $0.from.lowercased() == wrong.lowercased() && $0.to == suggestion.text
            }
            if !alreadyThere {
                config.corrections.append(Correction(from: wrong, to: suggestion.text))
                ConfigStore.shared.config = config
            }
        }
        dismiss(suggestion)
    }

    func acceptAll() {
        for suggestion in suggestions { accept(suggestion) }
    }

    func dismiss(_ suggestion: TermSuggestion) {
        suggestions.removeAll { $0.id == suggestion.id }
        save()
    }

    func dismissAll() {
        suggestions.removeAll()
        save()
    }

    // MARK: - Persistence

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: url),
           let payload = try? decoder.decode(Payload.self, from: data) {
            terms = payload.terms
            suggestions = payload.suggestions
        }
        adoptLegacyList()
    }

    /// Earlier builds kept a plain `[String]` in config.json. Move it across once.
    private func adoptLegacyList() {
        let legacy = ConfigStore.shared.config.vocabulary
        guard !legacy.isEmpty else { return }
        for text in legacy where !contains(text) {
            terms.append(Term(text: text, source: .manual))
        }
        ConfigStore.shared.config.vocabulary = []
        save()
        L("migrated \(legacy.count) terms out of config.json")
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(Payload(terms: terms, suggestions: suggestions)) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
