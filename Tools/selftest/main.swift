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

// Soniox does not always put a space between a Latin word and the Chinese around it, and \b
// sees no boundary between "Barrel" and "系".
check("latin rules apply when glued to chinese",
      Vocabulary.applyCorrections("我们在Barrel系统里", using: [Correction(from: "barrel", to: "Bero")]),
      "我们在Bero系统里")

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
check("a one-hotkey ⌘` config becomes a hold key",
      {
          guard let c = try? JSONDecoder().decode(AppConfig.self, from: Data(legacyConfig.utf8)) else { return "threw" }
          return "\(c.holdHotkeys.map(\.display))/\(c.toggleHotkeys.map(\.display))"
      }(),
      #"["⌘`"]/[]"#)

// fn+Space used to be both: hold fn to talk, fn+Space for hands free. Split along those lines.
let legacyFn = #"{"hotkey":{"keyCode":49,"modifiers":0,"usesFn":true},"fnHoldToTalk":true}"#
check("a one-hotkey fn config splits into hold fn + fn Space",
      {
          guard let c = try? JSONDecoder().decode(AppConfig.self, from: Data(legacyFn.utf8)) else { return "threw" }
          return "\(c.holdHotkeys.map(\.display))/\(c.toggleHotkeys.map(\.display))"
      }(),
      #"["fn"]/["fn Space"]"#)

check("hold fn switched off stays off",
      {
          let json = #"{"hotkey":{"keyCode":49,"modifiers":0,"usesFn":true},"fnHoldToTalk":false}"#
          guard let c = try? JSONDecoder().decode(AppConfig.self, from: Data(json.utf8)) else { return "threw" }
          return "\(c.holdHotkeys.count)/\(c.toggleHotkeys.count)"
      }(),
      "0/1")

check("both lists survive a round trip",
      {
          var config = AppConfig()
          config.holdHotkeys = [HotkeySpec(keyCode: 50, modifiers: 0), .fnAlone]
          config.toggleHotkeys = [.fallback]
          guard let data = try? JSONEncoder().encode(config),
                let back = try? JSONDecoder().decode(AppConfig.self, from: data) else { return "threw" }
          return back.allHotkeys.map(\.display).joined(separator: ",")
      }(),
      "`,fn,⌘`")

// A bare key cannot be a hands-free key — tapping it types it. fn+Space has no "held".
check("each role refuses what it cannot deliver",
      [
          HotkeyManager.accepts(HotkeySpec(keyCode: 50, modifiers: 0), as: .hold),
          HotkeyManager.accepts(HotkeySpec(keyCode: 50, modifiers: 0), as: .toggle),
          HotkeyManager.accepts(.fnAlone, as: .hold),
          HotkeyManager.accepts(.fnAlone, as: .toggle),
          HotkeyManager.accepts(.fnSpace, as: .hold),
          HotkeyManager.accepts(.fnSpace, as: .toggle),
          HotkeyManager.accepts(.fallback, as: .hold),
          HotkeyManager.accepts(.fallback, as: .toggle),
      ].map { $0 ? "y" : "n" }.joined(),
      "ynynnyyy")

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

check("a bare ` is a bare key, ⌘` is not",
      "\(HotkeySpec(keyCode: 50, modifiers: 0).isBareKey)/\(HotkeySpec.fallback.isBareKey)/\(HotkeySpec.fnSpace.isBareKey)",
      "true/false/false")

// NSEvent sets .function for arrows and F-keys whether or not fn is held, so the recorder can
// only read "fn is down" off that flag for other keys.
check("function keys are recognised",
      "\(KeyNames.isFunctionKey(UInt32(kVK_LeftArrow)))/\(KeyNames.isFunctionKey(UInt32(kVK_F5)))/\(KeyNames.isFunctionKey(UInt32(kVK_Space)))",
      "true/true/false")

print("reconnect keeps words without duplicating them")

// A socket that drops mid-sentence gets reconnected, and the new Soniox session starts with an
// empty transcript — so whatever the dead one had confirmed must be carried across. The partial
// tail must NOT be, because the audio behind it is still buffered and about to be transcribed
// again. Getting this backwards inserts the middle of the sentence twice.
check("finalised text carries across a drop",
      SonioxClient.carryOver(carried: "", final: "我需要两个", partial: "啊不"),
      "我需要两个")

check("the unfinalised tail is dropped, not duplicated",
      SonioxClient.carryOver(carried: "其次是", final: "我觉得", partial: "我觉"),
      "其次是我觉得")

check("a second drop accumulates rather than replaces",
      SonioxClient.carryOver(
        carried: SonioxClient.carryOver(carried: "", final: "第一段", partial: "第"),
        final: "第二段", partial: ""),
      "第一段第二段")

check("a drop before anything was confirmed carries nothing",
      SonioxClient.carryOver(carried: "", final: "", partial: "半个字"),
      "")

print("sidekick format")

// A kit written against a different version of the format must still load. Somebody else's file
// failing to parse over one unfamiliar field is the worst possible first experience of a workshop.
let futureKit = #"""
{"schema": 7, "name": "小铃", "author": "someone", "layers": [
  {"file": "hair.png", "role": "hair", "motion": "sway", "stiffness": 120},
  {"file": "head.png", "role": "head", "motion": "bob"},
  {"file": "wings.png", "role": "aura", "motion": "orbit", "amount": 3}
], "mood": "cheerful"}
"""#
check("a newer kit still loads",
      {
          guard let m = try? JSONDecoder().decode(
            Sidekick.Manifest.self, from: Data(futureKit.utf8)) else { return "threw" }
          return "\(m.name)/\(m.layers.count)"
      }(),
      "小铃/3")

// An unknown role or motion becomes an inert layer — the character still draws, it just moves less.
check("unknown role and motion degrade rather than fail",
      {
          guard let m = try? JSONDecoder().decode(
            Sidekick.Manifest.self, from: Data(futureKit.utf8)),
                let wings = m.layers.last else { return "threw" }
          return "\(wings.role.rawValue)/\(wings.motion.rawValue)/\(wings.amount)"
      }(),
      "decoration/none/3.0")

check("defaults fill in for a minimal manifest",
      {
          let minimal = #"{"name": "一张图", "layers": [{"file": "art.png"}]}"#
          guard let m = try? JSONDecoder().decode(
            Sidekick.Manifest.self, from: Data(minimal.utf8)) else { return "threw" }
          return "\(m.schema)/\(m.scale)/\(m.liveliness)/\(m.layers[0].role.rawValue)"
      }(),
      "1/1.0/1.0/decoration")

check("the one-PNG floor produces a usable kit",
      {
          let kit = Sidekick.singleImage(
            named: "猫", file: "cat.png", directory: URL(fileURLWithPath: "/tmp/猫"))
          return "\(kit.manifest.name)/\(kit.manifest.layers.count)/\(kit.id)"
      }(),
      "猫/1/猫")

print("secrets never become terms")

// Everything the extractor accepts is sent to Soniox as context.terms. These are the exact
// strings that got through before looksLikeSecret existed, taken from a real terminal screen.
// Shape-preserving but unmistakably synthetic. Realistic-looking token literals in source are
// scanner bait and set the wrong example in the repo that owns the secret filter — the rules
// under test only look at prefix, length, case mix and digit count, none of which need a
// convincing value.
for secret in [
    "ghp_FAKEfake0123456789",       // vendor prefix
    "sk_test_FAKEfake0123",
    "sk-ant-FAKEfake0123",
    "xoxb-FAKEfake0123",
    "AKIAFAKEFAKEFAKE",
    "eyJFAKEfake0123",              // base64url '{"' — a JWT head
    "glpat-FAKEfake012",
    "Zz9Qw8Er7Ty6Ui5",             // no known prefix: caught by the random-string rule
    "ghp_FAKEfake0123456789012345678901234567",  // and over the length cap besides
] {
    check("rejects \(secret.prefix(14))…", "\(TermExtractor.isPlausible(secret))", "false")
}

// A known gap, pinned deliberately. A human-chosen password made of real words has the same shape
// as a compound identifier — "Hunter2Password9xK" is indistinguishable from "PostgreSQL14Server"
// or "MacBookPro16" by length, case mix and digit count. Tightening the thresholds until this
// fails would start rejecting the exact identifiers this feature exists to capture. Passwords on
// screen need a different defence (skipping secure fields), not a looser shape rule — do not
// "fix" this by loosening looksLikeSecret.
check("a word-shaped password is NOT caught by shape alone (known gap)",
      "\(TermExtractor.isPlausible("Hunter2Password9xK"))",
      "true")

// …while the words this feature exists to catch still get through.
for word in ["Soniox", "SonioxClient", "audio_note", "stt-rt-v5", "Convex", "Hearo",
             "TCC", "PCM", "Cloudflare", "claude-opus-5", "NSPasteboard", "Henry"] {
    check("keeps \(word)", "\(TermExtractor.isPlausible(word))", "true")
}

// The extractor is what the screen reader and the repo scanner both feed into, so the guard has
// to hold on a whole screenful, not just on isolated strings.
let screen = """
export GITHUB_TOKEN=ghp_FAKEfake0123456789
Stripe: sk_test_FAKEfake0123   AWS: AKIAFAKEFAKEFAKE   token: Zz9Qw8Er7Ty6Ui5
We deploy SonioxClient to Convex; stt-rt-v5 handles the audio_note transcripts.
"""
let harvested = TermExtractor.candidates(in: screen, limit: 40).map(\.term)
check("no secret survives a screen harvest",
      harvested.contains { TermExtractor.looksLikeSecret($0) } ? "leaked: \(harvested)" : "clean",
      "clean")
check("the real terms still survive it",
      harvested.contains("SonioxClient") && harvested.contains("Convex")
        && harvested.contains("stt-rt-v5") && harvested.contains("audio_note") ? "yes" : "no: \(harvested)",
      "yes")

print("polish guards")

// The polished text goes straight into the user's document, so every one of these is a case
// where inserting the model's reply would be worse than inserting the raw transcript.

check("a leaked thinking tag is stripped",
      Polisher.sanitize("<thinking>hmm</thinking>我需要一个"),
      "hmm我需要一个")

check("quoted-back text is unwrapped",
      Polisher.sanitize("\"我需要一个\""),
      "我需要一个")

check("a quote inside the text is left alone",
      Polisher.sanitize("他说\"好\"然后走了"),
      "他说\"好\"然后走了")

let original = "其次是我觉得。 呃，我觉得我需要两个，啊不对，其实一个就够了。"

check("a real cleanup passes",
      "\(Polisher.isPlausible("其次，我觉得我需要一个就够了。", from: original))",
      "true")

// The failure that matters most: the transcript reads like a question, so the model answers it.
check("an answer instead of a cleanup is rejected",
      "\(Polisher.isPlausible("你需要一个还是两个取决于你的用途。如果只是本地测试，一个就够了；如果要做高可用，那就至少两个。", from: original))",
      "false")

check("an empty reply is rejected",
      "\(Polisher.isPlausible("", from: original))",
      "false")

check("a reply that ate the sentence is rejected",
      "\(Polisher.isPlausible("一个。", from: original))",
      "false")

// Punctuation and inter-script spacing can legitimately make a cleanup slightly longer.
check("slightly longer is still a cleanup",
      "\(Polisher.isPlausible("我用 Convex。", from: "我用Convex"))",
      "true")

// A refusal is an HTTP 200 with an empty content array — reading content[0] would crash, and
// treating it as text would paste nothing.
check("a refusal yields no text",
      Polisher.extractText(from: Data(#"{"stop_reason":"refusal","content":[]}"#.utf8)) ?? "nil",
      "nil")

check("a truncated reply yields no text",
      Polisher.extractText(from: Data(#"{"stop_reason":"max_tokens","content":[{"type":"text","text":"我需要一"}]}"#.utf8)) ?? "nil",
      "nil")

// Thinking blocks come first in the content array, so the text block has to be found by type.
check("text is found past a leading thinking block",
      Polisher.extractText(from: Data(#"{"stop_reason":"end_turn","content":[{"type":"thinking","thinking":""},{"type":"text","text":"我需要一个"}]}"#.utf8)) ?? "nil",
      "我需要一个")

print(failures == 0 ? "\nall good" : "\n\(failures) failing")
print("insert routes")

// A verdict that never expires keeps punishing an app that has since been fixed; one that expires
// too eagerly makes every session pay the ~90ms probe again. Both edges are worth pinning.
let caught = Date(timeIntervalSince1970: 1_000_000)
func stale(_ days: Double) -> String {
    InsertRoute.isStale(caught: caught, now: caught.addingTimeInterval(days * 24 * 3600))
        ? "stale" : "fresh"
}
check("a verdict from an hour ago still stands", stale(1.0 / 24), "fresh")
check("still standing the next working day", stale(1), "fresh")
check("still standing after a week", stale(7), "fresh")
check("retested after a fortnight", stale(14), "stale")
check("retested well after", stale(30), "stale")

print("shimeji import")

// Shimeji art is a full-length figure adrift in a large transparent canvas, and every set puts it
// somewhere different. The framing has to come from where the pixels are, not from a constant.
func fmt(_ v: [Double]?) -> String {
    guard let v else { return "nil" }
    return v.map { String(format: "%.3f", $0) }.joined(separator: ",")
}
// A figure filling a 100x100 image exactly: keep the top 62%, pad the sides by 8% but clamp to
// the image.
check("a figure filling the canvas",
      fmt(ShimejiImport.cropRect(around: CGRect(x: 0, y: 0, width: 100, height: 100),
                                 imageWidth: 100, imageHeight: 100)),
      "0.000,0.000,1.000,0.620")
// Off-centre and small — the case a fixed guess always gets wrong.
check("a small off-centre figure",
      fmt(ShimejiImport.cropRect(around: CGRect(x: 40, y: 20, width: 20, height: 60),
                                 imageWidth: 100, imageHeight: 100)),
      "0.384,0.200,0.232,0.372")
// Degenerate input must not produce a crop that divides by zero downstream.
check("an empty box has no crop",
      fmt(ShimejiImport.cropRect(around: .zero, imageWidth: 100, imageHeight: 100)), "nil")

print("desktop pet behaviour")

// A fixed sequence of rolls must produce a fixed pet. Randomness is injected precisely so that
// "gravity works" is a claim a test can make rather than something you decide by watching.
let world = CGRect(x: 0, y: 100, width: 1000, height: 800)
func rolls(_ values: [Double]) -> () -> Double {
    var i = 0
    return { defer { i += 1 }; return values[i % values.count] }
}

// Falls from mid-air, lands exactly on the floor, and stops.
var pet = PetBehavior(position: CGPoint(x: 500, y: 600))
pet.startFalling()
for _ in 0..<600 { pet.advance(dt: 1.0 / 60, in: world, roll: rolls([0.5])) }
check("lands on the floor", String(format: "%.1f", pet.position.y), "100.0")
check("stops falling once landed", pet.fallSpeed == 0 ? "stopped" : "still falling", "stopped")

// A big dt — the machine slept — must not teleport it through the floor.
var slept = PetBehavior(position: CGPoint(x: 500, y: 300))
slept.startFalling()
slept.advance(dt: 3600, in: world, roll: rolls([0.5]))
check("a slept-through frame does not fall out of the world",
      slept.position.y >= world.minY ? "inside" : "escaped", "inside")

// Walking into the right wall turns it around instead of piling it up there.
var walker = PetBehavior(position: CGPoint(x: 995, y: 100))
walker.action = .walking(dx: 1)
walker.timeLeft = 100
// Real frames, not one big step: advance() clamps dt to 50ms so a slept-through frame cannot
// teleport the pet, which means a single large dt moves it barely at all. The first version of this
// test passed dt: 0.5, watched it travel 2pt, and concluded the turn was broken.
for _ in 0..<20 { walker.advance(dt: 1.0 / 60, in: world, roll: rolls([0.5])) }
check("turns at the right wall", walker.action == .walking(dx: -1) ? "turned" : "stuck", "turned")
check("stays inside the right wall", walker.position.x <= world.maxX ? "inside" : "outside", "inside")

// Held by the mouse: gravity waits.
var held = PetBehavior(position: CGPoint(x: 500, y: 600))
held.startFalling()
held.isHeld = true
held.advance(dt: 1.0, in: world, roll: rolls([0.5]))
check("gravity waits while held", String(format: "%.0f", held.position.y), "600")

// Facing is remembered when it stops, rather than snapping back to the right.
var turner = PetBehavior(position: CGPoint(x: 500, y: 100))
turner.action = .standing
check("standing keeps the direction it was facing", String(turner.facing(previous: -1)), "-1.0")

print("pet performance")

func runPlay(_ perf: inout PetPerformance, seconds: Double) {
    let step = 1.0 / 60
    var elapsed = 0.0
    while elapsed < seconds { perf.advance(dt: step); elapsed += step }
}

// The whole play, in the three states a person would name. There are only three beats now: the
// letter it used to set down on the way out was one beat too many — everything after the thing you
// were waiting for is something still happening when you have already moved on.
var play = PetPerformance()
check("nothing is happening", String(describing: play.stage), "idle")
check("buried when idle", String(format: "%.2f", play.rise), "0.00")

play.cue(.begin)
check("pressing the key starts recording", String(describing: play.stage), "recording")
runPlay(&play, seconds: PetPerformance.emergeTime + 0.1)
check("fully out from under the bar once it has climbed", String(format: "%.2f", play.rise), "1.00")
check("still recording while you talk", String(describing: play.stage), "recording")

play.cue(.end)
check("stopping sends it away", String(describing: play.stage), "finished")
runPlay(&play, seconds: PetPerformance.leaveTime + 0.2)
check("then it is gone again", String(describing: play.stage), "idle")

// Resting in view: no climbing out, because it never went under.
var resident = PetPerformance()
resident.restsInView = true
check("a resident pet is visible while idle", resident.isVisible ? "visible" : "hidden", "visible")
resident.cue(.begin)
check("and does not duck under the bar to re-emerge", String(format: "%.2f", resident.rise), "1.00")

// A cue while nothing is on screen must not start an exit from nowhere.
var quiet = PetPerformance()
quiet.cue(.end)
check("ending a play that never began does nothing", String(describing: quiet.stage), "idle")

// A slept-through frame must not fast-forward the play past its own beat.
var stalled = PetPerformance()
stalled.cue(.begin)
stalled.advance(dt: 3600)
check("one huge frame does not skip ahead", String(describing: stalled.stage), "recording")

print("live2d catalogue")

// A parser for somebody else's published file is exactly the thing that breaks quietly when they
// reformat it, so the shape it expects is pinned here against a captured sample.
let catalogueSample = """
    const fileDataArray = {
        // ハル
        haru: {
            models: [
                { lang: "ja", url: "haru/haru_ja.zip" },
            ]
        },
        // 桃瀬ひより
        hiyori: {
            models: [
                { lang: "ja", url: "hiyori/hiyori_ja.zip" },
                { lang: "en", url: "hiyori/hiyori_en.zip" },
            ]
        },
    };
"""
let catalogue = Live2DCatalog.parse(catalogueSample)
check("both entries are found", String(catalogue.count), "2")
check("sorted by id", catalogue.map(\.id).joined(separator: ","), "haru,hiyori")
// English where there is one — the difference is the bundled documentation, not the model.
check("prefers the English archive",
      catalogue.first { $0.id == "hiyori" }?.url.lastPathComponent ?? "nil", "hiyori_en.zip")
check("falls back to Japanese",
      catalogue.first { $0.id == "haru" }?.url.lastPathComponent ?? "nil", "haru_ja.zip")
check("built against their CDN",
      catalogue.first?.url.absoluteString.hasPrefix("https://cubism.live2d.com/sample-data/bin/") == true
        ? "yes" : "no", "yes")
// Garbage in must not produce half-formed entries.
check("nonsense yields nothing", String(Live2DCatalog.parse("not javascript at all").count), "0")
// A name a person would read, not the raw key.
check("titles are readable",
      Live2DCatalog.Entry(id: "koharu_haruto", url: URL(string: "https://x/y.zip")!).title,
      "Koharu Haruto")

// The two lists do not share names, and a wrong picture is worse than none: it makes a claim about
// what you are about to download. "Longest match" hands haru the greeter's portrait, so the rule is
// closest length, exact first.
let art: [String: URL] = [
    "haru": URL(string: "https://x/haru.jpg")!,
    "haru-greeter": URL(string: "https://x/greeter.jpg")!,
    "momose-hiyori": URL(string: "https://x/hiyori.jpg")!,
    "niziiro-mao": URL(string: "https://x/mao.jpg")!,
]
check("exact name wins", Live2DCatalog.match("haru", in: art)?.lastPathComponent ?? "nil", "haru.jpg")
check("the greeter keeps its own", Live2DCatalog.match("haru_greeter", in: art)?.lastPathComponent ?? "nil", "greeter.jpg")
check("a longer page slug still matches", Live2DCatalog.match("hiyori", in: art)?.lastPathComponent ?? "nil", "hiyori.jpg")
check("underscores and hyphens are the same thing",
      Live2DCatalog.match("mao", in: art)?.lastPathComponent ?? "nil", "mao.jpg")
check("no match means no picture", Live2DCatalog.match("zundamon", in: art)?.lastPathComponent ?? "nil", "nil")

print("菜单栏图标有没有拿到位置")

// The status layer number and our own pid are just numbers here; the app passes the real ones.
let bar = 25
func window(pid: Int32, layer: Int, width: CGFloat = 32) -> [String: Any] {
    [kCGWindowOwnerPID as String: pid,
     kCGWindowLayer as String: layer,
     kCGWindowBounds as String: ["Width": width, "Height": CGFloat(24)]]
}
func placed(_ windows: [[String: Any]]) -> String {
    switch AppDelegate.placement(in: windows, mine: 100, statusLayer: bar) {
    case .placed: return "placed"
    case .dropped: return "dropped"
    case .unknown: return "unknown"
    }
}

check("我们的图标在菜单栏上", placed([window(pid: 200, layer: bar), window(pid: 100, layer: bar)]), "placed")
// The case this whole thing exists for: other apps got a slot, we did not.
check("别人有位置而我们没有 = 被丢掉了", placed([window(pid: 200, layer: bar), window(pid: 300, layer: bar)]), "dropped")
// Inside a full-screen app the menu bar is hidden and nobody is on it. Calling that "dropped"
// would hand a Dock icon to people whose menu bar is perfectly fine.
check("菜单栏整个没显示 = 说明不了", placed([]), "unknown")
check("屏上只有普通窗口 = 说明不了", placed([window(pid: 200, layer: 0), window(pid: 100, layer: 0)]), "unknown")
// A zero-width window on the status layer is not a placed icon.
check("宽度为 0 不算拿到位置",
      placed([window(pid: 200, layer: bar), window(pid: 100, layer: bar, width: 0)]), "dropped")

// MARK: - ChatGPT transcriber

do {
    let pcm = Data(repeating: 7, count: 32_000)  // one second of 16 kHz mono s16le
    let wav = ChatGPTClient.wav(pcm)
    func u32(_ at: Int) -> UInt32 { wav.subdata(in: at..<at + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) } }
    check("wav: RIFF/WAVE header", String(decoding: wav.prefix(4), as: UTF8.self) + String(decoding: wav[8..<12], as: UTF8.self), "RIFFWAVE")
    check("wav: 44-byte header + samples", "\(wav.count)", "\(44 + pcm.count)")
    check("wav: 16 kHz", "\(u32(24))", "16000")
    check("wav: data size", "\(u32(40))", "\(pcm.count)")
}
do {
    let old = try! JSONDecoder().decode(AppConfig.self, from: Data(#"{"model":"stt-rt-v4"}"#.utf8))
    check("config without transcriber stays on Soniox", old.transcriber.rawValue, "soniox")
    let unknown = try! JSONDecoder().decode(AppConfig.self, from: Data(#"{"transcriber":"whisper9"}"#.utf8))
    check("unknown transcriber falls back instead of failing the file", unknown.transcriber.rawValue, "soniox")
    let chosen = try! JSONDecoder().decode(AppConfig.self, from: Data(#"{"transcriber":"chatgpt"}"#.utf8))
    check("chatgpt choice is kept", chosen.transcriber.rawValue, "chatgpt")
}

exit(failures == 0 ? 0 : 1)
