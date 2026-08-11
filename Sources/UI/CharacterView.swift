import SwiftUI

/// Draws whichever character an id names, whatever it happens to be made of.
///
/// One id space, four renderers: a cat drawn in `Canvas`, a girl drawn in `Canvas`, a Cubism model
/// running in a WebView, and a layered `.hearokit`. The pill, the desktop pet and the picker all
/// need exactly this resolution, and until now each of them had its own copy of the if-else — three
/// places to remember when a fifth kind of character shows up, and three places for them to
/// disagree about what an unknown id falls back to.
struct CharacterView: View {
    /// A `config.sidekick` value: a kit id, `live2d:Name`, or one of the `Builtin` constants.
    let id: String
    /// Newest sample last. Empty means silence, which the motion systems already handle.
    let levels: [CGFloat]
    var height: CGFloat = 96
    /// Nil means square. Character art is portrait, so anything with room should say so.
    var width: CGFloat?
    /// Whether to apply a kit's crop. False shows the whole figure — right when there is room,
    /// wrong in a 30pt pill.
    var cropped: Bool = true
    /// Only Live2D can say where its character actually lands — the others fill their frame, so the
    /// caller's own default is already right for them.
    var onFigureBox: ((CGRect) -> Void)?

    @ObservedObject private var installed = SidekickStore.shared

    var body: some View {
        if let model = Builtin.live2dModel(of: id), Live2DView.isAvailable {
            // One number crosses into JavaScript; breath, blink and sway are computed on the far
            // side where they can interpolate per frame rather than per SwiftUI update.
            Live2DView(model: model, level: levels.last ?? 0, onFigureBox: onFigureBox)
        } else if let kit = installed.kits.first(where: { $0.id == id }) {
            SidekickView(kit: kit, levels: levels, height: height, width: width, cropped: cropped)
        }
        // Nothing otherwise, and nothing is the right answer. The id names a character that is not
        // installed — deleted, or never there — and the callers all treat "no character" as "do not
        // show a character", which is honest. Drawing a stand-in would hide the fault and put a
        // shape on someone's desktop that they did not choose.
    }

    /// Whether this id resolves to something drawable. Callers use it to decide whether to put a
    /// window on screen at all.
    @MainActor
    static func exists(_ id: String) -> Bool {
        if let model = Builtin.live2dModel(of: id) {
            return Live2DView.isAvailable && Live2DView.installedModels().contains(model)
        }
        return SidekickStore.shared.kits.contains { $0.id == id }
    }
}

/// Every character this machine can show, in the order a picker should list them.
enum CharacterCatalog {
    struct Entry: Identifiable, Equatable {
        let id: String
        let name: String
        /// What it is made of, said plainly — the difference is visible on screen, so naming it
        /// helps someone understand what they are looking at.
        let kind: String
    }

    @MainActor
    static func all() -> [Entry] {
        var entries = Live2DView.installedModels().map {
            Entry(id: Builtin.live2dPrefix + $0, name: $0, kind: "Live2D")
        }
        entries += SidekickStore.shared.kits.map {
            Entry(id: $0.id, name: $0.manifest.name, kind: "角色包")
        }
        return entries
    }
}
