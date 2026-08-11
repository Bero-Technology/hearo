import AppKit
import Combine
import SwiftUI

/// The accent the HUD is currently wearing.
///
/// Recomputed when the character changes rather than on every frame: sampling a bitmap is cheap but
/// not free, and the answer only changes when the picture does. Published so a pill already on
/// screen repaints the moment someone picks a different character in the grid.
@MainActor
final class PaletteStore: ObservableObject {
    static let shared = PaletteStore()

    /// What the waveform paints with. Stored rather than computed on demand: `Waveform.body` reads
    /// it on every frame, and rebuilding a gradient sixty times a second for a value that changes
    /// only when somebody picks a different character is work done for nobody.
    @Published private(set) var gradient: LinearGradient = Design.liveGradient
    @Published private(set) var accent: (Color, Color)?

    private var subscription: AnyCancellable?

    private init() {
        refresh()
        subscription = ConfigStore.shared.$config
            .map { [$0.sidekick, $0.waveformTint.rawValue, $0.waveformColors.joined(separator: "|")] }
            .removeDuplicates()
            .map { $0[0] }
            // The id comes from the publisher, not from reading the store back.
            //
            // @Published fires in willSet: inside this closure `ConfigStore.shared.config.sidekick`
            // is still the *previous* character. Re-reading it meant the waveform always wore the
            // colours of the character you had before this one — one selection behind, for ever.
            .sink { [weak self] id in self?.refresh(for: id) }
    }

    func refresh() { refresh(for: ConfigStore.shared.config.sidekick) }

    func refresh(for id: String) {
        let config = ConfigStore.shared.config
        switch config.waveformTint {
        case .classic:
            accent = nil
        case .custom:
            accent = Self.pair(from: config.waveformColors)
        case .auto:
            accent = CharacterPalette.gradient(for: id)
        }
        // Falling back matters: a character with no strong colour would otherwise leave the bar
        // grey, and grey reads as disabled rather than as neutral.
        gradient = accent.map {
            LinearGradient(colors: [$0.0, $0.1], startPoint: .leading, endPoint: .trailing)
        } ?? Design.liveGradient
        // Logged because "the colour looks about right" is not something anyone can check later, and
        // a sampler that quietly returns grey is indistinguishable from one that is switched off.
        if let accent {
            L("palette for \(id.isEmpty ? "内置猫" : id): \(Self.describe(accent.0)) → \(Self.describe(accent.1))")
        } else {
            L("palette for \(id.isEmpty ? "内置猫" : id): no usable colour, keeping the app's own")
        }
    }

    /// Hex strings back into a pair, or nil if the setting is half-written.
    static func pair(from hex: [String]) -> (Color, Color)? {
        guard hex.count == 2, let a = color(hex[0]), let b = color(hex[1]) else { return nil }
        return (a, b)
    }

    static func hex(_ color: Color) -> String {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
        return String(format: "#%02X%02X%02X", Int(ns.redComponent * 255),
                      Int(ns.greenComponent * 255), Int(ns.blueComponent * 255))
    }

    private static func color(_ text: String) -> Color? {
        var value: UInt64 = 0
        let cleaned = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard cleaned.count == 6, Scanner(string: cleaned).scanHexInt64(&value) else { return nil }
        return Color(red: Double((value >> 16) & 0xFF) / 255,
                     green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }

    private static func describe(_ color: Color) -> String {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
        return String(format: "#%02X%02X%02X",
                      Int(ns.redComponent * 255), Int(ns.greenComponent * 255), Int(ns.blueComponent * 255))
    }

}
