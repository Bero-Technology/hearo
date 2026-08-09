import AppKit
import ApplicationServices

/// Learns from the words you fix by hand.
///
/// This is the mechanism that makes dictation get better without anyone maintaining a word
/// list — it is what Wispr Flow's "auto-add to dictionary" does, and the reason a manual
/// vocabulary always loses to a learned one: you only ever curate the list once, but you
/// correct words forever.
///
/// After Hearo pastes, it snapshots the focused text field and re-reads it a few times over
/// the next several seconds. If a word from the transcript turned into a different word, that
/// pair is proposed: the right spelling goes into the vocabulary so Soniox stops mishearing it,
/// and the wrong→right pair is offered as a correction rule.
@MainActor
final class EditWatcher {
    static let shared = EditWatcher()

    /// When to look again after pasting. Long enough to catch "oh, that's wrong" but not so
    /// long that unrelated typing gets mistaken for a correction.
    private let checkpoints: [TimeInterval] = [1.5, 3.5, 6.5]
    private var pending: [DispatchWorkItem] = []

    private init() {}

    func watch(inserted: String) {
        cancel()
        guard AXIsProcessTrusted(), !inserted.trimmed.isEmpty else { return }
        // Give the paste time to land before reading the baseline.
        schedule(after: 0.5) { [weak self] in
            guard let self, let element = Self.focusedElement(),
                  let baseline = Self.value(of: element) else { return }
            for checkpoint in self.checkpoints {
                self.schedule(after: checkpoint) {
                    Self.compare(element: element, baseline: baseline, inserted: inserted)
                }
            }
        }
    }

    func cancel() {
        pending.forEach { $0.cancel() }
        pending.removeAll()
    }

    private func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) {
        let work = DispatchWorkItem(block: block)
        pending.append(work)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Diff

    private static func compare(element: AXUIElement, baseline: String, inserted: String) {
        guard let current = value(of: element), current != baseline else { return }
        for (wrong, right) in learned(from: baseline, to: current) {
            // Only learn from words we actually put there — otherwise ordinary typing
            // elsewhere in the field would teach nonsense.
            guard inserted.localizedCaseInsensitiveContains(wrong) else { continue }
            guard VocabularyStore.shared.add(right, source: .learned) else { continue }
            LPrivate("learned from an edit", "\"\(wrong)\" -> \"\(right)\"")
            VocabularyStore.shared.propose(
                TermSuggestion(text: right, replaces: wrong, source: .learned, count: 1)
            )
        }
    }

    /// The wrong -> right pairs implied by an edit. Split out from the AX plumbing so the
    /// logic that decides what enters your vocabulary can be tested directly.
    nonisolated static func learned(from baseline: String, to current: String) -> [(String, String)] {
        guard baseline != current else { return [] }
        let (before, after) = changedRegion(from: baseline, to: current)
        guard !before.isEmpty, !after.isEmpty else { return [] }
        return substitutions(from: before, to: after)
    }

    /// Strips the untouched head and tail so a one-word fix in a long document stays a one-word
    /// diff.
    nonisolated private static func changedRegion(from old: String, to new: String) -> (String, String) {
        let oldChars = Array(old)
        let newChars = Array(new)
        var head = 0
        while head < oldChars.count, head < newChars.count, oldChars[head] == newChars[head] {
            head += 1
        }
        var tail = 0
        while tail < oldChars.count - head, tail < newChars.count - head,
              oldChars[oldChars.count - 1 - tail] == newChars[newChars.count - 1 - tail] {
            tail += 1
        }
        // Widen to word boundaries so we compare whole words, not fragments.
        let oldRegion = String(oldChars[head..<(oldChars.count - tail)])
        let newRegion = String(newChars[head..<(newChars.count - tail)])
        let prefixWord = String(oldChars[..<head].reversed().prefix { !$0.isWhitespace }.reversed())
        let suffixWord = String(oldChars[(oldChars.count - tail)...].prefix { !$0.isWhitespace })
        return (prefixWord + oldRegion + suffixWord, prefixWord + newRegion + suffixWord)
    }

    /// Word-for-word substitutions between two short spans of text.
    nonisolated private static func substitutions(from before: String, to after: String) -> [(String, String)] {
        let old = before.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let new = after.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        // A same-length span is a clean word-for-word replacement. Anything else is rewriting,
        // not correcting, and guessing at it produces garbage terms.
        guard old.count == new.count, old.count <= 4 else { return [] }

        var result: [(String, String)] = []
        for (wrong, right) in zip(old, new) {
            let cleanWrong = wrong.trimmingCharacters(in: .punctuationCharacters)
            let cleanRight = right.trimmingCharacters(in: .punctuationCharacters)
            guard cleanWrong.lowercased() != cleanRight.lowercased() || cleanWrong != cleanRight else { continue }
            guard TermExtractor.isPlausible(cleanRight) else { continue }
            // A wholesale swap ("cat" -> "elephant") is a rewrite; a mishearing keeps roughly
            // the same shape.
            guard abs(cleanWrong.count - cleanRight.count) <= max(4, cleanRight.count / 2) else { continue }
            result.append((cleanWrong, cleanRight))
        }
        return result
    }

    // MARK: - AX helpers

    private static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value as CFTypeRef) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func value(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
