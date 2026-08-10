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
    private var performance = PetPerformance()
    /// Roaming is Shimeji's world — gravity, walls, random ideas. Performing is scored to one
    /// dictation. They are different characters and must not run at the same time.
    enum Mode { case roaming, performing }
    private var mode: Mode = .performing
    private var phaseSubscription: AnyCancellable?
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
        phaseSubscription = engine.$phase
            .removeDuplicates()
            .sink { [weak self] phase in self?.react(to: phase) }
    }

    /// The play, cued by what the app is actually doing.
    ///
    /// `.done` is the only cue that carries a letter — that is the moment text went into your
    /// field, and the letter is that text. A failed session leaves without miming the delivery of
    /// something that does not exist.
    private func react(to phase: DictationEngine.Phase) {
        guard mode == .performing else { return }
        switch phase {
        case .connecting, .listening:
            guard ConfigStore.shared.config.showPet else { return }
            if !isRunning { start() }
            performance.cue(.begin)
        case .done:
            performance.cue(.deliver)
        case .failed:
            performance.cue(.dismiss)
        case .finalizing, .polishing, .idle:
            break
        }
    }

    var isRunning: Bool { panel != nil }

    func start(mode requested: Mode = .performing) {
        mode = requested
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

        // The SwiftUI view goes *inside* a plain NSView that owns every click. Hanging the menu off
        // the NSHostingView looked right and did nothing: SwiftUI consumes mouse events itself, so
        // AppKit's `menu` property is never consulted and right-clicking the pet was silent.
        let host = NSHostingView(rootView: PetView(model: model, engine: engine))
        host.frame = NSRect(origin: .zero, size: size)
        let container = PetClickView(frame: NSRect(origin: .zero, size: size))
        container.addSubview(host)
        let menu = NSMenu()
        menu.delegate = self
        container.menu = menu
        panel.contentView = container
        self.panel = panel

        switch mode {
        case .roaming:
            // Dropped in from above rather than faded in at the bottom: the first thing the pet
            // does is demonstrate that gravity applies to it, which is most of what makes it feel
            // physical.
            behavior = PetBehavior(position: CGPoint(x: ground.midX, y: ground.maxY - 40))
            behavior.startFalling()
        case .performing:
            // Behind the pill, not on the floor. The pill is the table edge and the cat climbs up
            // from under it — which is also why the pet window sits at `.floating` while the pill is
            // at `.screenSaver`: the capsule has to pass in front, or the cat is climbing up in
            // front of a bar instead of out from behind one.
            behavior = PetBehavior(position: Self.perch(on: screen))
            behavior.action = .standing
            performance = PetPerformance()
        }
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

    /// Plays the whole performance on a loop, so it can be watched without a microphone, a socket
    /// or a permission grant. The point of a scored animation is the timing, and timing is the one
    /// thing you cannot review by reading the code.
    func demoLoop() {
        var step = 0
        let timer = Timer(timeInterval: 1.6, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch step % 4 {
                case 0: self.performance.cue(.begin)
                case 2: self.performance.cue(.deliver)
                default: break
                }
                step += 1
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: - Clock

    private func tick() {
        let now = Date()
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now
        guard let screen = currentScreen() else { return }
        switch mode {
        case .roaming:
            behavior.advance(dt: dt, in: screen.visibleFrame) { Double.random(in: 0..<1) }
            model.facing = behavior.facing(previous: model.facing)
            model.action = behavior.action
        case .performing:
            performance.advance(dt: dt)
            model.rise = performance.rise
            model.exit = performance.exit
            model.letter = performance.letter
        }
        place()
    }

    /// Where the pet climbs out from: just behind the pill, a little to its left.
    ///
    /// Derived from the same two constants the pill positions itself with rather than a number of
    /// its own. Two places computing "where the HUD is" is two places to update, and the day they
    /// disagree the cat climbs out of thin air next to the bar.
    private static func perch(on screen: NSScreen) -> CGPoint {
        CGPoint(
            // Off to the left of the capsule's centre: climbing out dead behind it would put the
            // character's head under the waveform, hiding both.
            x: screen.frame.midX - 210,
            // A third of the way up the capsule, not on top of it. The pet window sits below the
            // pill's level, so anything at or under this line is covered by the capsule — which is
            // what makes it read as coming out from *behind* the bar rather than standing on it.
            y: PillController.capsuleBaseline(on: screen) + Design.pillHeight * 0.35
        )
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
        add(menu, "挑一个角色…", #selector(openPicker))
        add(menu, "设置…", #selector(openSettings))
        add(menu, "关闭桌宠", #selector(turnOff))
    }

    private func characters() -> [(String, String)] {
        CharacterCatalog.all().map { ("\($0.name)（\($0.kind)）", $0.id) }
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

    @objc private func openPicker() {
        CharacterPicker.shared.show()
    }

    @objc private func openSettings() {
        NotificationCenter.default.post(name: .hearoOpenSettings, object: nil)
    }

    @objc private func turnOff() {
        stop()
    }
}

/// The letter the cat leaves behind — the sentence that just went into your input field.
///
/// Drawn rather than an SF Symbol: `envelope.fill` is a UI glyph and reads as a mail app's icon
/// sitting on the desktop. This one is a paper object with a shadow, which is what a cat would
/// plausibly be carrying.
private struct Envelope: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2.5)
                .fill(Color(red: 0.98, green: 0.96, blue: 0.90))
            // The flap: two strokes meeting in the middle, which is all it takes to read as an
            // envelope rather than a card.
            GeometryReader { geo in
                Path { p in
                    p.move(to: CGPoint(x: 0, y: 0))
                    p.addLine(to: CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.55))
                    p.addLine(to: CGPoint(x: geo.size.width, y: 0))
                }
                .stroke(Color(red: 0.78, green: 0.68, blue: 0.55), lineWidth: 1.2)
            }
            RoundedRectangle(cornerRadius: 2.5)
                .strokeBorder(Color(red: 0.72, green: 0.62, blue: 0.50), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.28), radius: 3, y: 2)
    }
}

/// Takes every click on the pet, whichever button it was.
///
/// Left-click opens the menu too, not just right-click. "点这个人物" is what a person does first,
/// and a pet that answers only a right-click is a pet that appears to do nothing. When picking it
/// up lands (A5) a left *drag* becomes the grab; a left click with no drag can keep opening this.
private final class PetClickView: NSView {
    // The hosting view would otherwise win the hit test and swallow the event on SwiftUI's behalf.
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    // Hearo is an accessory app and is almost never frontmost. Without this the first click only
    // activates the app and the second one does the thing, which reads as "it ignored me".
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { present(event) }
    override func rightMouseDown(with event: NSEvent) { present(event) }

    private func present(_ event: NSEvent) {
        guard let menu else { return }
        menu.popUp(positioning: nil, at: convert(event.locationInWindow, from: nil), in: self)
    }
}

/// The slice of behaviour SwiftUI needs. Kept tiny: the view should not be able to reach in and
/// change where the pet is.
@MainActor
final class PetModel: ObservableObject {
    @Published var facing: Double = 1
    @Published var action: PetBehavior.Action = .falling
    /// 0 = still underground, 1 = fully out.
    @Published var rise: Double = 1
    /// 0…1 through the walk-off.
    @Published var exit: Double = 0
    /// The letter's progress, nil when there is none.
    @Published var letter: Double?
}

private struct PetView: View {
    @ObservedObject var model: PetModel
    @ObservedObject var engine: DictationEngine
    @ObservedObject private var store = ConfigStore.shared
    @ObservedObject private var installed = SidekickStore.shared

    var body: some View {
        ZStack(alignment: .bottom) {
            if let letter = model.letter {
                Envelope()
                    .frame(width: 30, height: 21)
                    // Set down at the pet's feet, then left there. It stays put while the cat walks
                    // off, which is the whole gesture: the letter is for you, not for the cat.
                    .offset(x: 34, y: -6 - 26 * (1 - letter))
                    .opacity(letter)
                    .animation(Design.grow, value: letter)
            }
            character
                // Mirrored rather than a separate set of left-facing art: a kit author should not
                // have to draw everything twice, and a Shimeji set does not contain the other side.
                .scaleEffect(x: model.facing, y: 1, anchor: .center)
                .animation(.easeInOut(duration: 0.12), value: model.facing)
                // Below the floor until it has dug its way out. The window's bottom edge sits on
                // the floor line, so anything pushed past it is simply not drawn — which is the
                // entire trick behind "coming up out of the ground".
                // A whole body's worth of travel: at rise 0 the character is entirely below the
                // window's bottom edge, which is parked on the pill's baseline, so nothing of it
                // shows until it starts climbing.
                .offset(x: model.exit * 150, y: (1 - model.rise) * 232)
                .opacity(1 - model.exit)
                // The pill's own arrival spring. Sharing the constant rather than copying its
                // numbers is the point: when the HUD's timing is retuned the pet follows, and the
                // two never drift into looking like separate pieces of software.
                .animation(Design.grow, value: model.rise)
                .animation(Design.grow, value: model.exit)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .clipped()
    }

    /// The pet is idle far more than it talks, so it is driven by the voice when there is one and
    /// by a flat line when there is not — the motion system already breathes and blinks on silence.
    private var levels: [CGFloat] {
        engine.isActive ? engine.levels : []
    }

    private var character: some View {
        CharacterView(id: store.config.sidekick, levels: levels,
                      height: 216, width: 168, cropped: false)
    }
}
