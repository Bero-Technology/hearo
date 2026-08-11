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
            .map(\.sidekick)
            .removeDuplicates()
            // The id comes from the publisher, not from reading the store back.
            //
            // @Published fires in willSet: inside this closure `ConfigStore.shared.config.sidekick`
            // is still the *previous* character. Re-reading it meant the waveform always wore the
            // colours of the character you had before this one — one selection behind, for ever.
            .sink { [weak self] id in self?.refresh(for: id) }
    }

    func refresh() { refresh(for: ConfigStore.shared.config.sidekick) }

    func refresh(for id: String) {
        accent = CharacterPalette.gradient(for: id)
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

    private static func describe(_ color: Color) -> String {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
        return String(format: "#%02X%02X%02X",
                      Int(ns.redComponent * 255), Int(ns.greenComponent * 255), Int(ns.blueComponent * 255))
    }

}
