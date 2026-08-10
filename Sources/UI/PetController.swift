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
final class PetController: NSObject {
    static let shared = PetController()

    private var panel: NSPanel?
    private var timer: Timer?
    private var lastTick = Date()
    private var behavior = PetBehavior(position: .zero)
    /// Published so SwiftUI redraws when the pet turns around.
    private let model = PetModel()
    private weak var engine: DictationEngine?

    /// Portrait, because characters are. A square box either letterboxes a standing figure down to
    /// nothing or crops its sides off, and both read as "the picture is broken" rather than as a
    /// framing choice.
    private let size = NSSize(width: 168, height: 232)

    private override init() { super.init() }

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
        // The pet is a thing you touch: right-click switches character, and picking it up (A5)
        // needs this too. The cost is honest and worth naming — the window's rectangle now swallows
        // clicks meant for whatever is behind it. Shimeji solves this with per-pixel hit testing;
        // until we do, the box is kept as tight around the character as the art allows.
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]

        let host = NSHostingView(rootView: PetView(model: model, engine: engine))
        host.frame = NSRect(origin: .zero, size: size)
        let menu = NSMenu()
        menu.delegate = self
        host.menu = menu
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

// MARK: - Right-click menu

extension PetController: NSMenuDelegate {
    /// Rebuilt every time it opens rather than once at startup: a character installed while the pet
    /// is walking around should be in the list without restarting anything.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let current = ConfigStore.shared.config.sidekick

        menu.addItem(withTitle: "切换角色", action: nil, keyEquivalent: "")
        for (title, id) in characters() {
            let item = NSMenuItem(title: "  \(title)", action: #selector(chooseCharacter(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.state = (id == current) ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        add(menu, "设置…", #selector(openSettings))
        add(menu, "关闭桌宠", #selector(turnOff))
    }

    private func characters() -> [(String, String)] {
        [("猫（内置）", Builtin.cat), ("女孩（内置）", Builtin.girl)]
            + SidekickStore.shared.kits.map { ($0.manifest.name, $0.id) }
    }

    private func add(_ menu: NSMenu, _ title: String, _ action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    @objc private func chooseCharacter(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        ConfigStore.shared.config.sidekick = id
        L("pet character: \(id.isEmpty ? "内置猫" : id)")
    }

    @objc private func openSettings() {
        NotificationCenter.default.post(name: .hearoOpenSettings, object: nil)
    }

    @objc private func turnOff() {
        stop()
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
        let height: CGFloat = 216
        if let kit = installed.kits.first(where: { $0.id == store.config.sidekick }) {
            // Uncropped: on the desk there is room for the whole character.
            SidekickView(kit: kit, levels: levels, height: height, width: 168, cropped: false)
        } else if store.config.sidekick == Builtin.girl {
            DrawnSidekick(levels: levels, height: height)
        } else {
            DrawnCat(levels: levels, height: height)
        }
    }
}
