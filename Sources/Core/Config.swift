import AppKit
import Carbon.HIToolbox
import Foundation

// MARK: - Hotkey spec

struct HotkeySpec: Codable, Hashable {
    /// Virtual key code (kVK_*).
    var keyCode: UInt32
    /// Carbon modifier mask (cmdKey | optionKey | ...).
    var modifiers: UInt32
    /// The fn / 🌐 key. Carbon has no modifier bit for it, so a spec with this set is delivered
    /// by the event-tap backend rather than RegisterEventHotKey — see HotkeyManager.
    var usesFn: Bool

    init(keyCode: UInt32, modifiers: UInt32, usesFn: Bool = false) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.usesFn = usesFn
    }

    // Hand-rolled for the same reason AppConfig is: a config.json written before fn support
    // must still load. decodeIfPresent on the outside is not enough — a throw in here would
    // take the whole config down with it and silently reset every setting.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyCode = try c.decode(UInt32.self, forKey: .keyCode)
        modifiers = try c.decode(UInt32.self, forKey: .modifiers)
        usesFn = try c.decodeIfPresent(Bool.self, forKey: .usesFn) ?? false
    }

    /// ⌘` — Grave is kVK_ANSI_Grave (0x32).
    static let fallback = HotkeySpec(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(cmdKey))
    /// fn + Space. Nothing else on the keyboard is this easy to reach without looking, and macOS
    /// ships no default binding for it.
    static let fnSpace = HotkeySpec(keyCode: UInt32(kVK_Space), modifiers: 0, usesFn: true)
    /// fn on its own, held. No key code: fn never arrives as a key, only as a modifier change.
    static let fnAlone = HotkeySpec(keyCode: noKey, modifiers: 0, usesFn: true)
    static let noKey: UInt32 = 0xFFFF

    /// Needs the event tap rather than Carbon.
    var needsEventTap: Bool { usesFn }
    var isFnAlone: Bool { usesFn && keyCode == Self.noKey }
    /// fn plus a key: fn+Space.
    var isFnChord: Bool { usesFn && keyCode != Self.noKey }

    /// A single key with no modifier at all, e.g. `. Held to talk, tapped to type — see
    /// BareKeyHoldTap.
    var isBareKey: Bool { !usesFn && modifiers == 0 }

    var display: String {
        if isFnAlone { return "fn" }
        var s = ""
        // A word rather than a glyph, and spaced, because "fnSpace" is unreadable.
        if usesFn { s += "fn " }
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + KeyNames.label(for: keyCode)
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        return m
    }

    /// The four real modifiers as CGEventFlags, for comparing against a tapped event. Caps lock,
    /// the numeric keypad and fn itself are deliberately not in here: they are either noise or
    /// checked separately.
    var cgModifiers: CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.maskShift) }
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
        return flags
    }

    static let comparedCGModifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskShift, .maskControl]
}

enum KeyNames {
    private static let named: [Int: String] = [
        kVK_ANSI_Grave: "`", kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥",
        kVK_Escape: "⎋", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[",
        kVK_ANSI_RightBracket: "]", kVK_ANSI_Backslash: "\\", kVK_ANSI_Semicolon: ";",
        kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E",
        kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J",
        kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O",
        kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
        kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y",
        kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
        kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8",
        kVK_ANSI_9: "9",
    ]

    static func label(for keyCode: UInt32) -> String {
        named[Int(keyCode)] ?? "key\(keyCode)"
    }

    /// Keys that are *themselves* function keys. NSEvent sets `.function` for all of these even
    /// when fn is not held, so "is fn down?" can only be read off the flag for other keys.
    private static let functionKeys: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
        kVK_PageUp, kVK_PageDown, kVK_Home, kVK_End, kVK_ForwardDelete, kVK_Help,
    ]

    static func isFunctionKey(_ keyCode: UInt32) -> Bool {
        functionKeys.contains(Int(keyCode))
    }
}

// MARK: - Config

/// How much of the live transcript the pill shows while you are still talking.
///
/// The finished message ("已插入", or the ⌘V fallback notice) is always shown regardless — that
/// one is feedback the user has to act on, not decoration.
/// What stands in for "I am listening": the bars, or a character that moves with your voice.
///
/// Deliberately a mode rather than a character stacked on top of the waveform. Both at once puts
/// two readouts of the same signal side by side competing for the same glance, and the eye ends up
/// watching neither — so picking one is the feature, not a limitation.
/// Characters that ship in the app, addressed through the same `sidekick` field an installed kit
/// uses. Reserved ids rather than a separate setting: "which character" stays one question with one
/// answer, and a kit can never be shadowed by a built-in because installed kits are matched first.
/// How a character is named in `config.sidekick`.
///
/// There are no drawn-in-code characters any more. Two shipped for a while — a cat and a girl built
/// out of `Canvas` shapes — and they were the wrong kind of thing: a HUD character sits next to real
/// artwork all day, and primitives assembled by a programmer lose that comparison every time. A
/// format with no characters is better than a format with bad ones, because the empty state sends
/// people to `fetch-live2d.sh` while the bad one just looks like the product.
enum Builtin {
    /// A Cubism model, by folder name: `live2d:Hiyori`. Prefixed so "which character" stays one
    /// question with one answer, however the character happens to be drawn.
    static let live2dPrefix = "live2d:"

    static func live2dModel(of id: String) -> String? {
        id.hasPrefix(live2dPrefix) ? String(id.dropFirst(live2dPrefix.count)) : nil
    }
}

/// Where the waveform's colours come from.
///
/// Three, because there are genuinely three answers and collapsing them loses one: the character's
/// own colours, colours you picked, and the ones the app shipped with. An "automatic" switch alone
/// would mean the only way back to amber is to choose a character that happens to be amber.
enum WaveformTint: String, Codable, CaseIterable {
    /// Sampled from the character standing next to the bar.
    case auto
    /// Two colours you chose.
    case custom
    /// The app's own amber-to-coral, from before there were characters at all.
    case classic

    var label: String {
        switch self {
        case .auto: return "跟着角色"
        case .custom: return "自己调"
        case .classic: return "默认"
        }
    }
}

enum PillStyle: String, Codable, CaseIterable {
    /// The default, and the one that needs nothing installed.
    case wave
    /// A character replaces the bars.
    case avatar

    var label: String {
        switch self {
        case .wave: return "波形"
        case .avatar: return "角色"
        }
    }
}

enum PillDetail: String, Codable, CaseIterable {
    /// Waveform only. The pill stays exactly as wide as the bars.
    case hidden
    /// A narrow window onto the last few words. Head-truncated, so what you just said stays
    /// visible while the pill keeps its size.
    case glimpse
    /// Grows with the sentence, up to a readable line length.
    case full

    var label: String {
        switch self {
        case .hidden: return "只有波形"
        case .glimpse: return "露一点"
        case .full: return "完整"
        }
    }

    var textWidth: CGFloat {
        switch self {
        case .hidden: return 0
        case .glimpse: return 150
        case .full: return Design.textMaxWidth
        }
    }
}

/// Who turns the audio into text. Soniox streams words as you talk; ChatGPT (the Codex app's own
/// dictation, see ChatGPTClient) answers once you let go, on the ChatGPT subscription.
enum TranscriberChoice: String, Codable, CaseIterable {
    case soniox
    case chatgpt
}

struct AppConfig: Codable, Equatable {
    var transcriber = TranscriberChoice.soniox
    /// Optional: point at your own endpoint that mints short-lived Soniox keys (the shape
    /// audio_note's /api/soniox-token already returns: `{"apiKey": "..."}`). When set, no
    /// long-lived key is stored on this machine at all.
    var tokenEndpoint = ""
    var model = "stt-rt-v5"
    var languageHints = ["zh", "en"]
    /// Hold one of these to talk; letting go ends it. Nothing else — a short press is a short
    /// dictation, not a switch into another mode.
    var holdHotkeys = [HotkeySpec.fallback]
    /// Press one of these once to start listening hands free, press again to stop.
    var toggleHotkeys: [HotkeySpec] = []
    /// Paste the transcript into whatever app had focus. Falls back to clipboard-only
    /// when Accessibility permission is missing.
    var autoInsert = true
    var endpointDetection = true
    var launchAtLogin = false
    /// Keep a local record of what you dictated.
    ///
    /// On by default — it is the only place a transcript that failed to insert survives, and the
    /// vocabulary scanner reads it. But it is a plaintext log of everything you have ever said, so
    /// turning it off has to be one click, and it should not grow without limit.
    var keepHistory = true
    /// Older entries are dropped past this. 0 means keep everything.
    var historyLimit = 500
    /// Let `kill -USR1` / `-USR2` drive dictation.
    ///
    /// Off by default, because the whole point of TCC is that permission is granted per app: Hearo
    /// holds the microphone grant, and this hook lends it to *any* process running as you — a cron
    /// job, an npm postinstall — including ones you never granted the mic to. It also pastes the
    /// result into whatever has focus. Handy for Raycast, so it stays available; just not to
    /// everything on the machine by default.
    var allowSignalControl = false
    /// Show a Dock icon and a normal app menu.
    ///
    /// Off by default because a menu-bar-only app is the whole shape of this thing. But a crowded
    /// menu bar makes macOS *silently* drop third-party status items — no warning, no overflow
    /// affordance — and then the app has no reachable UI at all. This is the way back in.
    var showDockIcon = false
    /// Tap the play/pause key when a dictation starts if something is playing, and again when it
    /// ends. Needs Accessibility, same as inserting text does.
    ///
    /// Off by default, and the reason is worth keeping: nothing public can answer "is the user
    /// listening to something". CoreAudio answers "which process has an output stream running",
    /// and a chat app holds one open all day while silent — so on a machine with Discord or Slack
    /// running, every dictation fires. The key is global, so it lands on whatever owns Now
    /// Playing, which is not the process we detected. That combination *starts* the paused video
    /// on the page you were about to record. See MediaPauser.
    var pauseMediaWhileDictating = false

    /// Turn the output device down to 0 while you talk, and put it back when you stop.
    ///
    /// On by default, which the setting above is not, and the difference is the whole point: this
    /// one never has to answer "is something playing" or "who owns Now Playing". It writes a number
    /// and writes it back. Nothing to misfire, nothing to authorise. See VolumeDucker.
    var silenceOutputWhileDictating = true

    /// Legacy plain list, migrated into VocabularyStore on first launch and then left empty.
    var vocabulary: [String] = []
    /// Read the focused window through the Accessibility API and hint Soniox with the names
    /// visible there. Off by default: those words leave the machine.
    var useScreenContext = false
    /// Watch the field after pasting and learn from words you fix by hand.
    var learnFromEdits = true
    /// Free-form background, sent as `context.text`. Weaker than terms, good for "what am I
    /// usually talking about".
    var contextNotes = ""
    /// Exact rewrites applied to the finished transcript.
    var corrections: [Correction] = []

    /// Send the finished transcript to Claude to strip fillers and resolve the corrections you
    /// make mid-sentence. Off by default: this is the only feature that sends what you said to
    /// somewhere other than the transcription service.
    /// A pill that grows while you talk is a lot of movement in the corner of your eye, and the
    /// live transcript is not something you can act on mid-sentence anyway. Default to the
    /// waveform alone — it answers the only question you have while speaking ("is it hearing
    /// me?"). The finished message still shows in every mode.
    var pillDetail = PillDetail.hidden
    var pillStyle = PillStyle.wave
    var waveformTint = WaveformTint.auto
    /// Two hex colours for `.custom`. Empty until somebody picks.
    var waveformColors: [String] = []
    /// Summon the desktop character when you dictate.
    ///
    /// Off by default. A character that appears on someone's desktop without being asked for is a
    /// surprise, and the first reaction to a surprise on your screen is to work out how to remove it.
    var showPet = false
    /// Which character sits on the pill while you talk. Empty means the built-in one.
    var sidekick = ""

    var polish = false
    /// The cheapest and fastest, on purpose. Polishing has a 3.5s budget before the transcript is
    /// inserted unpolished, and it is a mechanical rewrite — dropping 呃, keeping the half of a
    /// self-correction you settled on — not a task that gets better with a bigger model. The
    /// default used to be Opus 5, which is the combination where the feature looks broken rather
    /// than slow: it runs out of budget, the raw transcript goes in, and nothing says why.
    /// The dated id rather than `claude-haiku-4-5`, because that is the identifier Anthropic
    /// documents and a model id that does not resolve fails the same silent way.
    var polishModel = "claude-haiku-4-5-20251001"
    /// Below this, a transcript is too short to contain a false start and too easy to "helpfully"
    /// expand into a sentence.
    var polishMinChars = 12

    private enum LegacyKeys: String, CodingKey { case hotkey, fnHoldToTalk }

    /// Before there were two lists there was one shortcut doing both jobs, told apart by how long
    /// it was held — plus, for fn+Space, a switch for "holding fn alone also talks". Split it the
    /// way it was being used: fn+Space was always the hands-free key, fn alone the held one; a
    /// ⌘/⌥ combo was mostly held.
    private static func migrateHotkeys(from decoder: Decoder) throws -> ([HotkeySpec], [HotkeySpec]) {
        let c = try decoder.container(keyedBy: LegacyKeys.self)
        let old = try c.decodeIfPresent(HotkeySpec.self, forKey: .hotkey) ?? .fallback
        guard old.usesFn else { return ([old], []) }
        let fnHold = try c.decodeIfPresent(Bool.self, forKey: .fnHoldToTalk) ?? true
        return (fnHold ? [.fnAlone] : [], [old])
    }

    /// Every shortcut, for the places that name one: the hold keys first.
    var allHotkeys: [HotkeySpec] { holdHotkeys + toggleHotkeys }

    // Hand-rolled so a config.json written by an older build never fails to load.
    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppConfig()
        // An unknown value (a newer build's choice) falls back rather than failing the whole file.
        transcriber = (try? c.decodeIfPresent(TranscriberChoice.self, forKey: .transcriber)) ?? d.transcriber
        tokenEndpoint = try c.decodeIfPresent(String.self, forKey: .tokenEndpoint) ?? d.tokenEndpoint
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        languageHints = try c.decodeIfPresent([String].self, forKey: .languageHints) ?? d.languageHints
        if let hold = try c.decodeIfPresent([HotkeySpec].self, forKey: .holdHotkeys) {
            holdHotkeys = hold
            toggleHotkeys = try c.decodeIfPresent([HotkeySpec].self, forKey: .toggleHotkeys) ?? []
        } else {
            (holdHotkeys, toggleHotkeys) = try Self.migrateHotkeys(from: decoder)
        }
        autoInsert = try c.decodeIfPresent(Bool.self, forKey: .autoInsert) ?? d.autoInsert
        endpointDetection = try c.decodeIfPresent(Bool.self, forKey: .endpointDetection) ?? d.endpointDetection
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        showDockIcon = try c.decodeIfPresent(Bool.self, forKey: .showDockIcon) ?? d.showDockIcon
        allowSignalControl = try c.decodeIfPresent(Bool.self, forKey: .allowSignalControl) ?? d.allowSignalControl
        keepHistory = try c.decodeIfPresent(Bool.self, forKey: .keepHistory) ?? d.keepHistory
        historyLimit = try c.decodeIfPresent(Int.self, forKey: .historyLimit) ?? d.historyLimit
        pauseMediaWhileDictating = try c.decodeIfPresent(Bool.self, forKey: .pauseMediaWhileDictating) ?? d.pauseMediaWhileDictating
        silenceOutputWhileDictating = try c.decodeIfPresent(Bool.self, forKey: .silenceOutputWhileDictating) ?? d.silenceOutputWhileDictating
        vocabulary = try c.decodeIfPresent([String].self, forKey: .vocabulary) ?? d.vocabulary
        contextNotes = try c.decodeIfPresent(String.self, forKey: .contextNotes) ?? d.contextNotes
        corrections = try c.decodeIfPresent([Correction].self, forKey: .corrections) ?? d.corrections
        useScreenContext = try c.decodeIfPresent(Bool.self, forKey: .useScreenContext) ?? d.useScreenContext
        learnFromEdits = try c.decodeIfPresent(Bool.self, forKey: .learnFromEdits) ?? d.learnFromEdits
        pillDetail = try c.decodeIfPresent(PillDetail.self, forKey: .pillDetail) ?? d.pillDetail
        pillStyle = try c.decodeIfPresent(PillStyle.self, forKey: .pillStyle) ?? d.pillStyle
        showPet = try c.decodeIfPresent(Bool.self, forKey: .showPet) ?? d.showPet
        waveformTint = try c.decodeIfPresent(WaveformTint.self, forKey: .waveformTint) ?? d.waveformTint
        waveformColors = try c.decodeIfPresent([String].self, forKey: .waveformColors) ?? d.waveformColors
        sidekick = try c.decodeIfPresent(String.self, forKey: .sidekick) ?? d.sidekick
        polish = try c.decodeIfPresent(Bool.self, forKey: .polish) ?? d.polish
        polishModel = try c.decodeIfPresent(String.self, forKey: .polishModel) ?? d.polishModel
        // An earlier build wrote the undated alias. Left alone it is not just a different string:
        // it matches no entry in the picker, so the segmented control comes up with nothing
        // selected and the setting looks lost.
        if polishModel == "claude-haiku-4-5" { polishModel = d.polishModel }
        polishMinChars = try c.decodeIfPresent(Int.self, forKey: .polishMinChars) ?? d.polishMinChars
    }
}

@MainActor
final class ConfigStore: ObservableObject {
    static let shared = ConfigStore()

    /// Everything except the secret.
    @Published var config: AppConfig {
        didSet { if config != oldValue { scheduleSave() } }
    }

    /// Backed by the keychain; the published copy exists so SwiftUI can bind to it.
    @Published var apiKey: String {
        didSet {
            guard !suppressPersist, apiKey != oldValue else { return }
            persist(apiKey)
        }
    }

    /// Backed by the same store as `apiKey`, under its own account. Only needed when the cleanup
    /// pass is on, so it is loaded lazily rather than at launch.
    @Published var anthropicKey: String = "" {
        didSet {
            guard !suppressPersist, anthropicKey != oldValue else { return }
            let key = anthropicKey
            DispatchQueue.global(qos: .utility).async { SecretStore.write(key, account: .anthropic) }
        }
    }

    private var anthropicLoaded = false
    private var anthropicWaiters: [CheckedContinuation<String, Never>] = []

    /// False until the keychain has been consulted. Nothing may conclude "no key configured"
    /// before this flips.
    @Published private(set) var credentialReady = false

    /// Ready to transcribe if there is either a key or an endpoint that mints one.
    var isConfigured: Bool { !apiKey.isEmpty || !config.tokenEndpoint.isEmpty }

    private var suppressPersist = false
    private var saveWork: DispatchWorkItem?
    private var keyWaiters: [CheckedContinuation<String, Never>] = []

    private let url = AppInfo.supportDir.appendingPathComponent("config.json")

    private init() {
        if let data = try? Data(contentsOf: url),
           let loaded = try? JSONDecoder().decode(AppConfig.self, from: data) {
            config = loaded
        } else {
            config = AppConfig()
        }
        // Still not on the launch path, even with the file backend: SecretStore may fall back
        // to a keychain read for a legacy key, and that can block on an approval dialog.
        L("secret backend: \(SecretStore.backendDescription)")
        apiKey = ProcessInfo.processInfo.environment["SONIOX_API_KEY"] ?? ""
        if apiKey.isEmpty {
            loadKeyInBackground()
        } else {
            markCredentialReady()
        }
    }

    private func loadKeyInBackground(attempt: Int = 0) {
        DispatchQueue.global(qos: .userInitiated).async {
            var adopted = false
            var key = ""
            switch SecretStore.readDetailed() {
            case .value(let stored):
                key = stored
            case .unavailable(let status) where status == errSecUserCanceled:
                // Re-presenting a dialog somebody just dismissed is harassment, not resilience.
                L("keychain prompt was dismissed — not asking again this launch")
            case .unavailable:
                // Declaring the credential "ready and empty" here is what makes the next press say
                // 先配置 Soniox API Key about a key that is stored — and, having said it, the app
                // stays wrong until something else happens to re-read. Try again instead; only give
                // up out loud.
                guard attempt < 3 else {
                    L("keychain never answered after \(attempt) tries — treating the key as unset")
                    break
                }
                let backoff = pow(2.0, Double(attempt)) * 0.5
                DispatchQueue.main.asyncAfter(deadline: .now() + backoff) {
                    MainActor.assumeIsolated { self.loadKeyInBackground(attempt: attempt + 1) }
                }
                return
            case .missing:
                if let inherited = Self.adoptExistingKey() {
                    key = inherited
                    adopted = true
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Assigning the value we just read back must not write it straight out again.
                    self.suppressPersist = true
                    self.apiKey = key
                    self.suppressPersist = false
                    // A key inherited from a previous release does need storing under this one —
                    // and it must *replace* the old item rather than update it, or the old build's
                    // access control comes along with it and prompts forever.
                    if adopted {
                        self.persist(key, reclaiming: true)
                        // Carried out of the keychain: retire the item so nothing ever prompts for
                        // it again.
                        DispatchQueue.global(qos: .utility).async { SecretStore.releaseKeychainItem() }
                    }
                    // Nothing was adopted, so the keychain already answered. The plaintext copy
                    // left over from the file-backed era is now redundant, and a redundant copy of
                    // an API key sitting in Application Support is just exposure.
                    if !adopted, !key.isEmpty { SecretStore.discardLegacyFile() }
                    self.markCredentialReady()
                }
            }
        }
    }

    private func persist(_ key: String, reclaiming: Bool = false) {
        DispatchQueue.global(qos: .utility).async {
            let stored = reclaiming ? SecretStore.reclaim(key) : SecretStore.write(key)
            // Only once the secret is provably somewhere else does the plaintext copy go.
            if stored, reclaiming { SecretStore.discardLegacyFile() }
        }
    }

    private func markCredentialReady() {
        credentialReady = true
        let key = apiKey
        let waiters = keyWaiters
        keyWaiters.removeAll()
        waiters.forEach { $0.resume(returning: key) }
    }

    /// The stored key, waiting for the keychain load if it is still in flight. A dictation
    /// started in that window still records — the mic is already open and audio is buffered —
    /// so waiting here costs latency, never words.
    func apiKeyWhenReady() async -> String {
        if credentialReady { return apiKey }
        return await withCheckedContinuation { keyWaiters.append($0) }
    }

    /// Pull the stored key into the published property so the settings field shows it. Fire and
    /// forget — the read is off the main thread.
    func loadAnthropicKey() {
        Task { _ = await anthropicKeyWhenReady() }
    }

    /// The Anthropic key, reading it from the store on first use. Same reasoning as
    /// `apiKeyWhenReady()`: the read can block on a keychain prompt, so it never happens on the
    /// launch path — and by the time the cleanup pass needs it, the dictation is already recorded.
    func anthropicKeyWhenReady() async -> String {
        if anthropicLoaded { return anthropicKey }
        if !anthropicKey.isEmpty { return anthropicKey }
        if let inherited = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !inherited.isEmpty {
            suppressPersist = true
            anthropicKey = inherited
            suppressPersist = false
            anthropicLoaded = true
            return inherited
        }
        let waiter: String = await withCheckedContinuation { continuation in
            anthropicWaiters.append(continuation)
            guard anthropicWaiters.count == 1 else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let stored = SecretStore.read(.anthropic) ?? ""
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self.suppressPersist = true
                        self.anthropicKey = stored
                        self.suppressPersist = false
                        self.anthropicLoaded = true
                        let waiters = self.anthropicWaiters
                        self.anthropicWaiters.removeAll()
                        waiters.forEach { $0.resume(returning: stored) }
                    }
                }
            }
        }
        return waiter
    }

    /// Coalesce writes. Every keystroke in the background-notes field is a `didSet`, and a full
    /// re-encode plus atomic write per character is a lot of disk for a settings pane.
    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.save() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Called on quit: a debounce that never fires is a setting the user watched themselves change
    /// and then lost.
    func flushPendingSave() {
        guard saveWork != nil else { return }
        saveWork?.cancel()
        saveWork = nil
        save()
    }

    func save() {
        saveWork?.cancel()
        saveWork = nil
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(config) else { return }
        writePrivately(data, to: url)
    }

    /// Pick up a key left behind by a previous release, once, and move it into this app's
    /// keychain item. Called off the main thread because either step can prompt.
    ///   1. the keychain item of a previous release, if the app has been renamed
    ///   2. a `sonioxApiKey` left in an older build's plaintext config.json (scrubbed after)
    nonisolated private static func adoptExistingKey() -> String? {
        if let inherited = SecretStore.adoptLegacy() { return inherited }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        for name in AppInfo.previousNames + [AppInfo.name] {
            let legacy = support.appendingPathComponent(name).appendingPathComponent("config.json")
            guard let data = try? Data(contentsOf: legacy),
                  var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let key = object["sonioxApiKey"] as? String, !key.isEmpty else { continue }
            object.removeValue(forKey: "sonioxApiKey")
            if let scrubbed = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted]) {
                try? scrubbed.write(to: legacy, options: .atomic)
            }
            L("moved the API key out of \(name)/config.json and into the keychain")
            return key
        }
        return nil
    }
}
