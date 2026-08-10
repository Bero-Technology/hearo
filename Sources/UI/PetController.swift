import AppKit
import Combine
import SwiftUI

/// The desktop pet: a character in its own window, living on the screen rather than inside the HUD.
///
/// Separate from `PillController` on purpose. The pill is a readout — it appears while you dictate
/// and says what happened. The pet is a resident: it is there when nothing is happening, it walks
/// around, and it reacts to your voice when you start talking. Putting both in one window would
/// tie the pet's life to the dictation's, which is the opposite of what a pet is.
///
/// This class owns the window and the clock. Everything about *what the pet does* lives in
/// `PetBehavior`, which knows nothing about AppKit and is tested without a screen.
@MainActor
final class PetController {
    static let shared = PetController()

    private var panel: NSPanel?
    private var timer: Timer?
    private var lastTick = Date()
    private var behavior = PetBehavior(position: .zero)
    /// Published so SwiftUI redraws when the pet turns around.
    private let model = PetModel()
    private weak var engine: DictationEngine?

    /// Big enough to have a face at arm's length. The pill is 30pt; a pet the same size reads as a
    /// decoration on the pill rather than as something living on the desk.
    private let size = NSSize(width: 108, height: 108)

    private init() {}

    func attach(_ engine: DictationEngine) {
        self.engine = engine
    }

    var isRunning: Bool { panel != nil }

    func start() {
        guard panel == nil, let screen = NSScreen.main else { return }
        guard let engine else {
            L("desktop pet asked to start before attach() — nothing to react to")
            return
        }
        let ground = screen.visibleFrame

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        // Above ordinary windows but *below* the dictation HUD: when both are on screen the one
        // carrying information has to win.
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]

        let host = NSHostingView(rootView: PetView(model: model, engine: engine))
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        self.panel = panel

        // Dropped in from above rather than faded in at the bottom: the first thing the pet does is
        // demonstrate that gravity applies to it, which is most of what makes it feel physical.
        behavior = PetBehavior(position: CGPoint(x: ground.midX, y: ground.maxY - 40))
        behavior.startFalling()
        place()
        panel.orderFrontRegardless()

        lastTick = Date()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // .common so the pet keeps walking while a menu is open — a pet that freezes whenever you
        // click something is a screenshot, not a pet.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        L("desktop pet: on")
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
        L("desktop pet: off")
    }

    // MARK: - Clock

    private func tick() {
        let now = Date()
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now
        guard let screen = currentScreen() else { return }
        behavior.advance(dt: dt, in: screen.visibleFrame) { Double.random(in: 0..<1) }
        model.facing = behavior.facing(previous: model.facing)
        model.action = behavior.action
        place()
    }

    /// The screen the pet is currently standing on, so it keeps its footing when displays change.
    private func currentScreen() -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(behavior.position) } ?? NSScreen.main
    }

    private func place() {
        guard let panel else { return }
        // `position` is the pet's feet; the window is a box around it.
        panel.setFrameOrigin(NSPoint(x: behavior.position.x - size.width / 2, y: behavior.position.y))
    }
}

/// The slice of behaviour SwiftUI needs. Kept tiny: the view should not be able to reach in and
/// change where the pet is.
@MainActor
final class PetModel: ObservableObject {
    @Published var facing: Double = 1
    @Published var action: PetBehavior.Action = .falling
}

private struct PetView: View {
    @ObservedObject var model: PetModel
    @ObservedObject var engine: DictationEngine
    @ObservedObject private var store = ConfigStore.shared
    @ObservedObject private var installed = SidekickStore.shared

    var body: some View {
        character
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            // Mirrored rather than a separate set of left-facing art: a kit author should not have
            // to draw everything twice, and a Shimeji set does not contain the other side either.
            .scaleEffect(x: model.facing, y: 1, anchor: .center)
            .animation(.easeInOut(duration: 0.12), value: model.facing)
    }

    /// The pet is idle far more than it talks, so it is driven by the voice when there is one and
    /// by a flat line when there is not — the motion system already breathes and blinks on silence.
    private var levels: [CGFloat] {
        engine.isActive ? engine.levels : []
    }

    @ViewBuilder private var character: some View {
        let height: CGFloat = 96
        if let kit = installed.kits.first(where: { $0.id == store.config.sidekick }) {
            SidekickView(kit: kit, levels: levels, height: height)
        } else if store.config.sidekick == Builtin.girl {
            DrawnSidekick(levels: levels, height: height)
        } else {
            DrawnCat(levels: levels, height: height)
        }
    }
}
