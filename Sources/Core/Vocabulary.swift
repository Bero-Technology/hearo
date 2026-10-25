import Foundation

/// A word you say every day that the model has never seen is the single biggest source of
/// "accurate transcript, wrong word". Two layers, because they fail differently:
///
///   1. **Terms** are sent to Soniox as `context.terms` before any audio. The model is biased
///      toward them while decoding, so "hero" comes out as "Hearo" in the first place. This is
///      the real fix — it costs nothing at runtime and it also gets casing and spacing right.
///   2. **Corrections** are exact rewrites applied locally to the finished text, for the ones
///      that still slip through. Deterministic, instant, and independent of the model.
///
/// Adding a correction also promotes its target into the term list, so layer 2 teaches layer 1
/// and the mistake stops happening at the source.
struct Correction: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    /// What the model keeps hearing.
    var from = ""
    /// What you actually said.
    var to = ""
}

enum Vocabulary {
    /// Soniox rejects a context over 8,000 tokens. Stay well clear: this is a hint list, and a
    /// huge one dilutes the bias anyway.
    static let termLimit = 400
    static let contextTextLimit = 4_000

    /// Everything worth telling Soniox before it starts decoding.
    ///
    /// Takes the word list as an argument rather than reaching for the store: this decides what
    /// gets sent off the machine, so it should be a pure function you can test.
    nonisolated static func terms(corrections: [Correction], vocabulary: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        // Correction targets first: those are the words demonstrably being misheard.
        for correction in corrections {
            let target = correction.to.trimmed
            guard !target.isEmpty, seen.insert(target.lowercased()).inserted else { continue }
            result.append(target)
        }
        for term in vocabulary {
            let clean = term.trimmed
            guard !clean.isEmpty, seen.insert(clean.lowercased()).inserted else { continue }
            result.append(clean)
        }
        return Array(result.prefix(termLimit))
    }

    /// Applies the correction list to a finished transcript.
    ///
    /// Latin terms match on word boundaries so "cd" cannot rewrite the middle of "record";
    /// CJK has no word boundaries, so those match as plain substrings. Matching is
    /// case-insensitive, and the replacement keeps the casing you typed.
    static func applyCorrections(_ text: String, using corrections: [Correction]) -> String {
        var result = text
        for correction in corrections {
            let from = correction.from.trimmed
            let to = correction.to
            // Compared exactly, not case-insensitively: "claude code" -> "Claude Code" is a
            // correction people actually want, and matching is case-insensitive anyway.
            guard !from.isEmpty, from != to else { continue }
            let escaped = NSRegularExpression.escapedPattern(for: from)
            // Bounded by "not a Latin letter or digit" rather than \b. ICU counts 汉字 as word
            // characters, so \b found no edge in "在Barrel系统里" and the rule silently skipped it —
            // in the history on 2026-10-25, about one hit in five was a term glued to Chinese.
            let pattern = containsCJK(from) ? escaped : "(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            result = regex.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: NSRegularExpression.escapedTemplate(for: to)
            )
        }
        return result
    }

    static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x3040...0x30FF).contains(scalar.value)
                || (0x4E00...0x9FFF).contains(scalar.value)
                || (0xAC00...0xD7AF).contains(scalar.value)
        }
    }

    /// One term per line, which makes the settings field paste-friendly.
    static func parse(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
