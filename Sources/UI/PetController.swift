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
    /// Where the character is drawn inside the window, in unit coordinates with y from the top.
    /// Nil until something measures itself; the default below is a guess that errs narrow.
    private var figureBox = CGRect(x: 0.15, y: 0.08, width: 0.70, height: 0.92)
    private var hoverMonitor: Any?
    private var dragOrigin: CGPoint?
    /// Published so SwiftUI redraws when the pet turns around.
    private let model = PetModel()
    private weak var engine: DictationEngine?

    /// Portrait, because characters are. A square box either letterboxes a standing figure down to
    /// nothing or crops its sides off, and both read as "the picture is broken" rather than as a
    /// framing choice.
    private static let boxSize = NSSize(
        width: Design.characterHeight * 0.92 / Design.characterFill,
        height: Design.characterHeight / Design.characterFill
    )
    private var size: NSSize { Self.boxSize }

    private override init() { super.init() }

    func attach(_ engine: DictationEngine) {
        self.engine = engine
        phaseSubscription = engine.$phase
            .removeDuplicates()
            .sink { [weak self] phase in self?.react(to: phase) }
    }

    /// The play, cued by what the app is actually doing.
    ///
    /// Done and failed are the same exit: the character came out to keep you company while you
    /// spoke, not to report a result — the pill already does that, and doing it twice in two places
    /// is how an interface starts feeling busy.
    private func react(to phase: DictationEngine.Phase) {
        guard mode == .performing else { return }
        switch phase {
        case .connecting, .listening:
            guard ConfigStore.shared.config.showPet else { return }
            // Nothing to show is a reason not to open a window. With the drawn built-ins gone, an
            // empty `sidekick` — or one naming a character that has been deleted — resolves to no
            // character at all, and a transparent 138pt rectangle appearing next to the pill would
            // be the app looking broken rather than the setting looking unset.
            guard CharacterView.exists(ConfigStore.shared.config.sidekick) else {
                L("desktop pet: no character installed, staying down")
                return
            }
            if !isRunning { start() }
            // Re-perched every time, not once when the window was made. Which screen the HUD is on
            // is answered fresh on every dictation — the pointer moves between displays, displays
            // get plugged in, and a character pinned to wherever it first appeared ends up climbing
            // out from behind a bar that is no longer there.
            if mode == .performing, let screen = PillController.hudScreen() {
                behavior.position = Self.perch(on: screen)
                place()
            }
            performance.cue(.begin)
        case .done, .failed:
            performance.cue(.end)
        case .finalizing, .polishing, .idle:
            break
        }
    }

    var isRunning: Bool { panel != nil }

    func start(mode requested: Mode = .performing) {
        mode = requested
        guard panel == nil, let screen = PillController.hudScreen() else { return }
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
        // Starts click-through and is switched on only while the pointer is actually over the
        // character — see `watchPointer`. Leaving it permanently false makes the window's whole
        // rectangle swallow clicks meant for what is behind it, which on a desktop is a dead zone
        // you cannot see and cannot explain.
        panel.ignoresMouseEvents = true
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
        // Left click opens the picker outright; right click still gets the menu. A hover-revealed
        // handle on the pill came first and nobody could find it — a control that has to be
        // discovered by moving the mouse over the right 26 points of a HUD that lives for one second
        // is a control that does not exist. Clicking the character to change the character needs no
        // discovering, and the character is only on screen while you are talking, so there is
        // nothing else there to mis-hit.
        container.onOpen = { [weak self] in
            // Only while the character is actually on screen. During the climb, and after it has
            // gone, the window is still there with nothing drawn in it — a click landing on empty
            // air and opening a window is the definition of a mis-hit.
            guard self?.performance.isVisible == true, self?.model.rise ?? 0 > 0.5 else { return }
            CharacterPicker.shared.show()
        }
        container.onMenu = { [weak container] _ in
            guard let container else { return }
            // Anchored to the character, not to the pointer. The figure is 200pt tall, so popping up
            // wherever the click landed put the same menu in a different place every time — and a
            // menu whose position depends on where your hand happened to be is one you cannot learn
            // to reach.
            menu.popUp(positioning: nil,
                       at: NSPoint(x: container.bounds.width * 0.5, y: container.bounds.height * 0.72),
                       in: container)
        }
        container.onDragBegin = { [weak self] in self?.beginDrag() }
        container.onDragMove = { [weak self] point in self?.drag(to: point) }
        container.onDragEnd = { [weak self] moved in self?.endDrag(moved: moved) }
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
        watchPointer()
        L("desktop pet: on")
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let hoverMonitor { NSEvent.removeMonitor(hoverMonitor) }
        hoverMonitor = nil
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
                case 2: self.performance.cue(.end)
                default: break
                }
                step += 1
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: - Touching it

    /// Make the window reachable only where the character is drawn.
    ///
    /// `hitTest` returning nil is not enough: the click then belongs to nobody — our views ignore it
    /// and it still does not reach the app behind. Only `ignoresMouseEvents` actually passes an
    /// event through, and it is a property of the whole window, so it has to be flipped as the
    /// pointer moves. A global monitor sees the movement without consuming it.
    private func watchPointer() {
        hoverMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.updateReachability() }
        }
    }

    private func updateReachability() {
        guard let panel, dragOrigin == nil else { return }
        panel.ignoresMouseEvents = !characterRect(in: panel).contains(NSEvent.mouseLocation)
    }

    /// The character's rectangle in screen coordinates.
    private func characterRect(in panel: NSPanel) -> CGRect {
        let f = panel.frame
        return CGRect(
            x: f.minX + figureBox.minX * f.width,
            // The page reports y from the top; screen coordinates run the other way.
            y: f.minY + (1 - figureBox.maxY) * f.height,
            width: figureBox.width * f.width,
            height: figureBox.height * f.height
        )
    }

    fileprivate func report(figureBox box: CGRect) {
        // Logged when it moves by more than a hair. The whole click-through depends on this value,
        // and a silhouette that never arrives fails silently: the pet keeps its default box and
        // leaves a dead zone on the desktop that nobody can see and nobody can explain.
        if abs(box.minX - figureBox.minX) > 0.01 || abs(box.width - figureBox.width) > 0.01 {
            L(String(format: "pet silhouette: x=%.2f y=%.2f w=%.2f h=%.2f",
                     box.minX, box.minY, box.width, box.height))
        }
        figureBox = box
        // Plus a little, so the very bottom of the silhouette clears the window edge rather than
        // leaving a sliver of foot showing on the baseline.
        model.travel = box.height * size.height + 12
    }

    fileprivate func beginDrag() {
        dragOrigin = behavior.position
        behavior.isHeld = true
    }

    fileprivate func drag(to screenPoint: CGPoint) {
        guard dragOrigin != nil else { return }
        behavior.position = CGPoint(x: screenPoint.x, y: screenPoint.y - size.height * 0.25)
        place()
    }

    fileprivate func endDrag(moved: Bool) {
        dragOrigin = nil
        behavior.isHeld = false
        // Dropped in mid-air it falls; dropped while performing it simply stays where you put it,
        // because the performance has no floor to fall to and a character that snaps back to its
        // perch the moment you let go is a character you cannot move.
        if mode == .roaming { behavior.startFalling() }
        updateReachability()
        if moved { L("pet moved to \(Int(behavior.position.x)),\(Int(behavior.position.y))") }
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
            // Walked off: shut the whole thing down rather than keep an invisible window spinning.
            //
            // `start()` used to be the only half of this pair. The window, the 60fps timer and —
            // the expensive one — a live WebGL context stayed up from the first dictation until
            // the app quit. Measured on an idle machine with the character enabled: 8–12% CPU
            // forever, 0.0% with it switched off. That is not a pet costing a little; that is
            // every keystroke you type afterwards competing with a renderer drawing a character
            // nobody can see.
            //
            // Cheap to undo: the next dictation calls start() again, and building the window back
            // costs one page load against a character that is walking on from off-screen anyway.
            if !performance.isVisible {
                stop()
                return
            }
            // Turn to face the way it is about to walk, before it starts walking. A character that
            // slides off still facing you is being moved; one that turns first is leaving.
            model.facing = performance.exit > 0 ? -1 : 1
            model.rise = performance.rise
            model.exit = performance.exit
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
            // Clear of the capsule's left end by one gap, rather than an arbitrary offset.
            // Climbing out dead behind it would put the character's head under the waveform,
            // hiding both; parking it far away would make them two unrelated objects.
            x: screen.frame.midX - Design.pillCollapsedWidth / 2
                - Design.characterGap - Self.boxSize.width / 2,
            // Feet exactly on the capsule's own bottom edge, so the two stand on one ground line.
            // Parked partway up the capsule instead, the character was neither aligned with the bar
            // nor clearly behind it — and two objects sharing a surface is the whole reason they
            // read as belonging to the same thing. It still climbs out from under that line, which
            // is what the pet window's lower level buys.
            y: PillController.capsuleBaseline(on: screen)
        )
    }

    /// The screen the pet is currently standing on, so it keeps its footing when displays change.
    private func currentScreen() -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(behavior.position) } ?? PillController.hudScreen()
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

/// Takes every click on the pet, whichever button it was.
///
/// Left-click opens the menu too, not just right-click. "点这个人物" is what a person does first,
/// and a pet that answers only a right-click is a pet that appears to do nothing. When picking it
/// up lands (A5) a left *drag* becomes the grab; a left click with no drag can keep opening this.
private final class PetClickView: NSView {
    var onMenu: ((NSPoint) -> Void)?
    var onOpen: (() -> Void)?
    var onDragBegin: (() -> Void)?
    var onDragMove: ((CGPoint) -> Void)?
    var onDragEnd: ((Bool) -> Void)?

    private var pressed = false
    private var moved = false

    // The hosting view would otherwise win the hit test and swallow the event on SwiftUI's behalf.
    // Whether the window gets the event at all is decided before this, by `ignoresMouseEvents`.
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    // Hearo is an accessory app and is almost never frontmost. Without this the first click only
    // activates the app and the second one does the thing, which reads as "it ignored me".
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        moved = false
        onDragBegin?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard pressed else { return }
        // A couple of pixels of slop, so a click with a shaky hand is still a click. Without it the
        // menu becomes unreachable for anyone who does not hold perfectly still.
        if !moved, abs(event.deltaX) + abs(event.deltaY) < 2 { return }
        moved = true
        onDragMove?(NSEvent.mouseLocation)
    }

    override func mouseUp(with event: NSEvent) {
        pressed = false
        onDragEnd?(moved)
        // A click that did not drag is a request to change the character; a drag was a request to
        // move it. The two cannot both be a click.
        if !moved { onOpen?() }
    }

    override func rightMouseDown(with event: NSEvent) { present(event) }

    private func present(_ event: NSEvent) {
        onMenu?(convert(event.locationInWindow, from: nil))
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
    /// How far the character has to move down to be out of sight — its own height, measured.
    @Published var travel: CGFloat = 240
}

private struct PetView: View {
    @ObservedObject var model: PetModel
    @ObservedObject var engine: DictationEngine
    @ObservedObject private var store = ConfigStore.shared
    @ObservedObject private var installed = SidekickStore.shared

    var body: some View {
        ZStack(alignment: .bottom) {
            character
                // Mirrored rather than a separate set of left-facing art: a kit author should not
                // have to draw everything twice, and a Shimeji set does not contain the other side.
                .scaleEffect(x: model.facing, y: 1, anchor: .center)
                .animation(.easeInOut(duration: 0.12), value: model.facing)
                // Below the floor until it has dug its way out. The window's bottom edge sits on
                // the floor line, so anything pushed past it is simply not drawn — which is the
                // entire trick behind "coming up out of the ground".
                // Travel is the figure's own height, not the window's. The window has margin around
                // the character — it has to, or a wide pose clips — and travelling the full window
                // height means the climb is longer than the thing climbing, which reads as a big
                // gesture for a small character.
                // Leaving is a few steps sideways *and* sinking back where it came from. A purely
                // horizontal slide is what made the exit feel stiff: the character arrived by
                // climbing out of the floor and then left by being dragged off a shelf, two
                // unrelated motions bolted to the same object.
                .offset(x: model.exit * 54,
                        y: (1 - model.rise) * model.travel + model.exit * model.travel)
                // Fades late, so most of the exit is movement rather than a dissolve.
                .opacity(model.exit > 0.6 ? max(0, 1 - (model.exit - 0.6) / 0.4) : 1)
                // Entrances spring, exits ease. The pill's arrival spring is shared deliberately —
                // retuning the HUD retunes the pet — but a spring on the way *out* overshoots, and
                // an overshoot pointing back towards the viewer reads as the character changing its
                // mind rather than leaving.
                .animation(Design.grow, value: model.rise)
                .animation(.easeInOut(duration: PetPerformance.leaveTime * 0.9), value: model.exit)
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
                      height: Design.characterHeight,
                      width: Design.characterHeight * 0.92,
                      cropped: false,
                      onFigureBox: { PetController.shared.report(figureBox: $0) })
    }
}
