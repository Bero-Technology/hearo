// Exercises the pure logic that rewrites your text, built from the same sources as the app.
//   ./test.sh
import Carbon.HIToolbox
import Foundation

var failures = 0

func check(_ label: String, _ actual: String, _ expected: String) {
    if actual == expected {
        print("  ok   \(label)")
    } else {
        failures += 1
        print("  FAIL \(label)\n       got      \(actual)\n       expected \(expected)")
    }
}

func check(_ label: String, _ actual: [String], _ expected: [String]) {
    check(label, actual.joined(separator: "|"), expected.joined(separator: "|"))
}

print("corrections")

let rules = [
    Correction(from: "sonics", to: "Soniox"),
    Correction(from: "cd", to: "CD"),
    Correction(from: "克劳德", to: "Claude"),
    Correction(from: "hero", to: "Hearo"),
]

check("case-insensitive replace",
      Vocabulary.applyCorrections("we use Sonics for speech", using: rules),
      "we use Soniox for speech")

// The bug this guards against: a short Latin rule eating the middle of a longer word.
check("latin rules respect word boundaries",
      Vocabulary.applyCorrections("record the cd and discard it", using: rules),
      "record the CD and discard it")

// CJK has no word boundaries, so \b would never match — those rules must be substring rules.
check("cjk replaces as a substring",
      Vocabulary.applyCorrections("我在用克劳德写代码", using: rules),
      "我在用Claude写代码")

check("replaces every occurrence",
      Vocabulary.applyCorrections("hero and hero again", using: rules),
      "Hearo and Hearo again")

check("leaves unrelated text alone",
      Vocabulary.applyCorrections("heroic superhero stories", using: rules),
      "heroic superhero stories")

// Regex replacement templates treat $1 and \ specially; a literal target must survive.
check("target with regex metacharacters is literal",
      Vocabulary.applyCorrections("the price is usd5", using: [Correction(from: "usd5", to: "$5 (USD)")]),
      "the price is $5 (USD)")

check("empty rules are skipped",
      Vocabulary.applyCorrections("untouched", using: [Correction(from: "", to: "x")]),
      "untouched")

check("a no-op rule cannot loop",
      Vocabulary.applyCorrections("Hearo", using: [Correction(from: "hearo", to: "Hearo")]),
      "Hearo")

// Fixing capitalisation is one of the most common corrections there is, so a rule whose two
// sides differ only in case must still apply.
check("case-only corrections apply",
      Vocabulary.applyCorrections("i use claude code daily", using: [Correction(from: "claude code", to: "Claude Code")]),
      "i use Claude Code daily")

print("context terms")

let rulePair = [Correction(from: "sonics", to: "Soniox"), Correction(from: "hero", to: "Hearo")]
let words = ["Convex", "soniox", "Cloudflare Workers"]

// Correction targets lead, because those are the words demonstrably being misheard, and the
// duplicate "soniox" from the vocabulary must not be sent twice.
check("targets are promoted and deduped",
      Vocabulary.terms(corrections: rulePair, vocabulary: words),
      ["Soniox", "Hearo", "Convex", "Cloudflare Workers"])

check("term list is capped",
      "\(Vocabulary.terms(corrections: [], vocabulary: (0..<600).map { "term\($0)" }).count)",
      "\(Vocabulary.termLimit)")




print("learning from edits")

func pairs(_ list: [(String, String)]) -> String {
    list.map { "\($0.0)->\($0.1)" }.joined(separator: ",")
}

// The core case: Hearo wrote "hero", you fixed it to "Hearo".
check("single word fix is learned",
      pairs(EditWatcher.learned(from: "push the hero repo today", to: "push the Hearo repo today")),
      "hero->Hearo")

check("fix in the middle of a long field",
      pairs(EditWatcher.learned(
        from: "Some earlier paragraph. push the hero repo today. And more text after it.",
        to:   "Some earlier paragraph. push the Hearo repo today. And more text after it.")),
      "hero->Hearo")

// Continuing to type is not a correction — learning from it would fill the list with junk.
check("appended text teaches nothing",
      pairs(EditWatcher.learned(from: "push the repo", to: "push the repo and then deploy it")),
      "")

check("deleting text teaches nothing",
      pairs(EditWatcher.learned(from: "push the hero repo today", to: "push the repo today")),
      "")

// A rewrite is not a mishearing; the shapes are unrelated.
check("wholesale rewrite is rejected",
      pairs(EditWatcher.learned(from: "the cat sat", to: "the elephant sat")),
      "")

check("no change teaches nothing",
      pairs(EditWatcher.learned(from: "identical text", to: "identical text")),
      "")

// Common words are not vocabulary, however often you retype them.
check("stopword targets are rejected",
      pairs(EditWatcher.learned(from: "send this here", to: "send this there")),
      "")

check("capitalisation-only fix is learned",
      pairs(EditWatcher.learned(from: "deploy on convex now", to: "deploy on Convex now")),
      "convex->Convex")

print("term extraction")

let sample = """
We use Soniox for realtime STT. The SonioxClient talks to stt-rt-v5 over a websocket.
Soniox is fast. This audio_note project and the SonioxClient both use Soniox.
The the the and and and this this that.
"""
let found = TermExtractor.candidates(in: sample, limit: 10).map(\.term)
check("finds identifiers, CamelCase and acronyms",
      found.contains("Soniox") && found.contains("SonioxClient")
        && found.contains("stt-rt-v5") && found.contains("audio_note") ? "yes" : "no: \(found)",
      "yes")

check("ranks by frequency",
      TermExtractor.candidates(in: sample, limit: 1).map(\.term),
      ["Soniox"])

check("filters sentence-start stopwords",
      found.contains("The") || found.contains("This") ? "leaked: \(found)" : "clean",
      "clean")

check("rejects short and numeric junk",
      "\(TermExtractor.isPlausible("ab"))/\(TermExtractor.isPlausible("12345"))/\(TermExtractor.isPlausible("Soniox"))",
      "false/false/true")

print("hotkey specs")

// A config.json written before fn support has no `usesFn` key. Throwing here would take the
// whole AppConfig decode down with it and silently reset every setting the user has.
// 2048 is optionKey, 49 is Space.
let legacyHotkey = #"{"keyCode":49,"modifiers":2048}"#
check("a pre-fn config still decodes",
      (try? JSONDecoder().decode(HotkeySpec.self, from: Data(legacyHotkey.utf8)))?.display ?? "threw",
      "⌥Space")

let legacyConfig = #"{"hotkey":{"keyCode":50,"modifiers":256},"model":"stt-rt-v5"}"#
check("a pre-fn AppConfig still decodes",
      (try? JSONDecoder().decode(AppConfig.self, from: Data(legacyConfig.utf8)))?.hotkey.display ?? "threw",
      "⌘`")

check("fn round-trips through JSON",
      {
          guard let data = try? JSONEncoder().encode(HotkeySpec.fnSpace),
                let back = try? JSONDecoder().decode(HotkeySpec.self, from: data) else { return "threw" }
          return "\(back.display)/\(back.usesFn)/\(back.needsEventTap)"
      }(),
      "fn Space/true/true")

check("fn+space needs the tap, ⌘` does not",
      "\(HotkeySpec.fnSpace.needsEventTap)/\(HotkeySpec.fallback.needsEventTap)",
      "true/false")

// The tap compares these against a live event's flags; a mismatch either eats every space on the
// system or never fires at all.
check("carbon modifiers map to cg flags",
      {
          let spec = HotkeySpec(keyCode: 49, modifiers: UInt32(cmdKey | optionKey))
          return "\(spec.cgModifiers.contains(.maskCommand))/\(spec.cgModifiers.contains(.maskAlternate))/\(spec.cgModifiers.contains(.maskShift))"
      }(),
      "true/true/false")

// NSEvent sets .function for arrows and F-keys whether or not fn is held, so the recorder can
// only read "fn is down" off that flag for other keys.
check("function keys are recognised",
      "\(KeyNames.isFunctionKey(UInt32(kVK_LeftArrow)))/\(KeyNames.isFunctionKey(UInt32(kVK_F5)))/\(KeyNames.isFunctionKey(UInt32(kVK_Space)))",
      "true/true/false")

print(failures == 0 ? "\nall good" : "\n\(failures) failing")
exit(failures == 0 ? 0 : 1)
