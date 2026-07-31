// Exercises the pure logic that rewrites your text, built from the same sources as the app.
//   ./test.sh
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

var config = AppConfig()
config.vocabulary = ["Convex", "soniox", "Cloudflare Workers"]
config.corrections = [Correction(from: "sonics", to: "Soniox"), Correction(from: "hero", to: "Hearo")]

// Correction targets lead, because those are the words demonstrably being misheard, and the
// duplicate "soniox" from the vocabulary must not be sent twice.
check("targets are promoted and deduped",
      Vocabulary.terms(for: config),
      ["Soniox", "Hearo", "Convex", "Cloudflare Workers"])

config.vocabulary = (0..<600).map { "term\($0)" }
config.corrections = []
check("term list is capped", "\(Vocabulary.terms(for: config).count)", "\(Vocabulary.termLimit)")

print(failures == 0 ? "\nall good" : "\n\(failures) failing")
exit(failures == 0 ? 0 : 1)
