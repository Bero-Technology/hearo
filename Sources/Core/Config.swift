import AppKit
import Carbon.HIToolbox
import Foundation

// MARK: - Hotkey spec

struct HotkeySpec: Codable, Equatable {
    /// Virtual key code (kVK_*).
    var keyCode: UInt32
    /// Carbon modifier mask (cmdKey | optionKey | ...).
    var modifiers: UInt32

    /// ⌘` — chosen by the user. Grave is kVK_ANSI_Grave (0x32).
    static let fallback = HotkeySpec(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(cmdKey))

    var display: String {
        var s = ""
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
}

// MARK: - Config

struct AppConfig: Codable, Equatable {
    var sonioxApiKey = ""
    var model = "stt-rt-v5"
    var languageHints = ["zh", "en"]
    var hotkey = HotkeySpec.fallback
    /// Paste the transcript into whatever app had focus. Falls back to clipboard-only
    /// when Accessibility permission is missing.
    var autoInsert = true
    /// Press shorter than this = "tap" -> hands-free (toggle) mode. Longer = push-to-talk.
    var holdThresholdMs = 350
    var endpointDetection = true
    var launchAtLogin = false

    // Hand-rolled so a config.json written by an older build never fails to load.
    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppConfig()
        sonioxApiKey = try c.decodeIfPresent(String.self, forKey: .sonioxApiKey) ?? d.sonioxApiKey
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        languageHints = try c.decodeIfPresent([String].self, forKey: .languageHints) ?? d.languageHints
        hotkey = try c.decodeIfPresent(HotkeySpec.self, forKey: .hotkey) ?? d.hotkey
        autoInsert = try c.decodeIfPresent(Bool.self, forKey: .autoInsert) ?? d.autoInsert
        holdThresholdMs = try c.decodeIfPresent(Int.self, forKey: .holdThresholdMs) ?? d.holdThresholdMs
        endpointDetection = try c.decodeIfPresent(Bool.self, forKey: .endpointDetection) ?? d.endpointDetection
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
    }
}

@MainActor
final class ConfigStore: ObservableObject {
    static let shared = ConfigStore()

    @Published var config: AppConfig {
        didSet { if config != oldValue { save() } }
    }

    private let url = AppInfo.supportDir.appendingPathComponent("config.json")

    private init() {
        if let data = try? Data(contentsOf: url),
           let loaded = try? JSONDecoder().decode(AppConfig.self, from: data) {
            config = loaded
        } else {
            config = AppConfig()
        }
        if config.sonioxApiKey.isEmpty, let imported = Self.discoverKey() {
            config.sonioxApiKey = imported
            L("imported SONIOX_API_KEY from an existing project .env")
        }
    }

    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(config) else { return }
        try? data.write(to: url, options: .atomic)
        // Config holds a live API key: keep it owner-readable only.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// First run convenience: reuse the Soniox key already sitting in the audio_note projects
    /// instead of making the user paste it again.
    private static func discoverKey() -> String? {
        if let env = ProcessInfo.processInfo.environment["SONIOX_API_KEY"], !env.isEmpty { return env }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            "fork_git/audio_note_root/audio_note/.env",
            "fork_git/audio_note_root/cross-platform/.env",
        ]
        for rel in candidates {
            let path = home.appendingPathComponent(rel)
            guard let text = try? String(contentsOf: path, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("SONIOX_API_KEY=") else { continue }
                let value = String(trimmed.dropFirst("SONIOX_API_KEY=".count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if !value.isEmpty { return value }
            }
        }
        return nil
    }
}
