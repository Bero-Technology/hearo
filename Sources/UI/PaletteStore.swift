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

    @Published private(set) var accent: (Color, Color)?

    private var subscription: AnyCancellable?

    private init() {
        refresh()
        subscription = ConfigStore.shared.$config
            .map(\.sidekick)
            .removeDuplicates()
            .sink { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        let id = ConfigStore.shared.config.sidekick
        accent = CharacterPalette.gradient(for: id)
        // Logged because "the colour looks about right" is not something anyone can check later, and
        // a sampler that quietly returns grey is indistinguishable from one that is switched off.
        if let accent {
            L("palette for \(id.isEmpty ? "内置猫" : id): \(Self.describe(accent.0)) → \(Self.describe(accent.1))")
        } else {
            L("palette for \(id.isEmpty ? "内置猫" : id): no usable colour, keeping the app's own")
        }
    }

    private static func describe(_ color: Color) -> String {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
        return String(format: "#%02X%02X%02X",
                      Int(ns.redComponent * 255), Int(ns.greenComponent * 255), Int(ns.blueComponent * 255))
    }

    /// What the waveform should actually paint with: the character's colours when there are any,
    /// and the app's own when there are not. Falling back matters — a character with no strong
    /// colour would otherwise leave the bar grey, which reads as disabled rather than as neutral.
    var gradient: LinearGradient {
        guard let accent else { return Design.liveGradient }
        return LinearGradient(colors: [accent.0, accent.1], startPoint: .leading, endPoint: .trailing)
    }
}
