import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Global hotkeys, in two roles: **hold** (held down = talking, let go = done) and **hands free**
/// (press once to start, again to stop). Three backends, because no single macOS API covers
/// every key a person might pick:
///
///   * **Carbon `RegisterEventHotKey`** for ⌘/⌥/⌃/⇧ combos. Needs no permission whatsoever, so
///     it works on a fresh install with zero prompts, and it delivers both
///     `kEventHotKeyPressed` and `kEventHotKeyReleased` — which is what holding is built on.
///   * **A `CGEventTap` for fn / 🌐** — held alone, or fn+Space. Carbon has no modifier bit for
///     fn, so neither is expressible there. The tap costs an Accessibility grant (already required
///     to paste) and has to *swallow* the chord, otherwise fn+Space types a space into whatever
///     you are dictating into.
///   * **A second tap for a bare key** such as `, held to talk while a quick tap still types it.
///
/// The taps see every key event on the system. They read the key code and the modifier flags of
/// each one to decide "is this ours", and nothing else: no key is stored, logged or forwarded
/// anywhere.
@MainActor
final class HotkeyManager {
    static let shared = HotkeyManager()

    enum Role { case hold, toggle }

    enum Problem: Equatable {
        /// Another app (or macOS) already owns this combo.
        case taken
        /// fn or a bare key, without the Accessibility grant the taps need.
        case needsPermission
        /// There is one fn tap; it can hold fn and watch one fn chord, no more.
        case secondFn
        /// Not something this role can do: a bare key cannot be tapped (the tap types it), and
        /// fn+key is a chord with no "held" to speak of.
        case wrongRole

        var message: String {
            switch self {
            case .taken: return "被占用了，换一个"
            case .needsPermission: return "需要辅助功能权限"
            case .secondFn: return "只能有一个 fn 组合"
            case .wrongRole: return "这里用不了这个键"
            }
        }
    }

    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    /// A hands-free shortcut was pressed.
    var onToggle: (() -> Void)?

    /// What went wrong with each shortcut that did not take effect, so the UI can say it on the
    /// right row. A shortcut with no entry here is live.
    private(set) var problems: [HotkeySpec: Problem] = [:]
    /// At least one shortcut works. The menu only raises the alarm when none does — one dead row
    /// out of two is a settings-window message, not a broken app.
    var isRegistered: Bool {
        let all = hold + toggle
        return all.isEmpty || all.contains { problems[$0] == nil }
    }
    var needsPermission: Bool { problems.values.contains(.needsPermission) }

    private let signature: OSType = 0x48_45_41_52 // 'HEAR'
    private var hotKeyRefs: [EventHotKeyRef] = []
    /// Carbon hotkey id → what it does.
    private var carbonRoles: [UInt32: Role] = [:]
    private var handlerRef: EventHandlerRef?

    private let fnTap = FnHotkeyTap()
    private let bareTap = BareKeyHoldTap()
    private var hold: [HotkeySpec] = []
    private var toggle: [HotkeySpec] = []
    /// Retries the taps until the Accessibility grant arrives — the user is off in System
    /// Settings when we first fail, and silently staying dead is the worst outcome.
    private var permissionRetry: Timer?

    private init() {
        fnTap.onPress = { [weak self] in self?.onPress?() }
        fnTap.onRelease = { [weak self] in self?.onRelease?() }
        fnTap.onToggle = { [weak self] in self?.onToggle?() }
        bareTap.onPress = { [weak self] in self?.onPress?() }
        bareTap.onRelease = { [weak self] in self?.onRelease?() }
    }

    /// Whether a shortcut can serve a role at all, before anything is registered. The recorder
    /// asks this so it can refuse on the spot instead of saving a row that will never work.
    nonisolated static func accepts(_ spec: HotkeySpec, as role: Role) -> Bool {
        switch role {
        case .hold: return !spec.isFnChord
        case .toggle: return !spec.isBareKey && !spec.isFnAlone
        }
    }

    // MARK: - Registration

    func register(hold: [HotkeySpec], toggle: [HotkeySpec]) {
        self.hold = hold
        self.toggle = toggle
        permissionRetry?.invalidate()
        permissionRetry = nil
        unregister()
        problems = [:]

        for (spec, role) in hold.map({ ($0, Role.hold) }) + toggle.map({ ($0, Role.toggle) }) {
            if !Self.accepts(spec, as: role) {
                problems[spec] = .wrongRole
            } else if !spec.usesFn, !spec.isBareKey, !registerCarbon(spec, role: role) {
                problems[spec] = .taken
            }
        }
        let chords = toggle.filter(\.isFnChord)
        for extra in chords.dropFirst() { problems[extra] = .secondFn }
        fnPlan = (holdAlone: hold.contains(.fnAlone), chord: chords.first)
        startTaps()
        if needsPermission {
            L("hotkey needs Accessibility — will retry once it is granted")
            schedulePermissionRetry()
        }
    }

    func unregister() {
        for ref in hotKeyRefs { UnregisterEventHotKey(ref) }
        hotKeyRefs = []
        carbonRoles = [:]
        fnTap.stop()
        bareTap.stop()
    }

    private var fnPlan: (holdAlone: Bool, chord: HotkeySpec?) = (false, nil)
    private var bareKeys: [HotkeySpec] { hold.filter(\.isBareKey) }
    private var fnSpecs: [HotkeySpec] {
        (fnPlan.holdAlone ? [HotkeySpec.fnAlone] : []) + (fnPlan.chord.map { [$0] } ?? [])
    }

    /// Starts whichever taps are wanted and not yet running; marks what could not start.
    @discardableResult
    private func startTaps() -> Bool {
        var ok = true
        if !fnSpecs.isEmpty, !fnTap.isRunning {
            let started = fnTap.start(holdAlone: fnPlan.holdAlone, chord: fnPlan.chord)
            for spec in fnSpecs { problems[spec] = started ? nil : .needsPermission }
            ok = ok && started
        }
        if !bareKeys.isEmpty, !bareTap.isRunning {
            let started = bareTap.start(keyCodes: Set(bareKeys.map(\.keyCode)))
            for spec in bareKeys { problems[spec] = started ? nil : .needsPermission }
            ok = ok && started
        }
        return ok
    }

    private func schedulePermissionRetry() {
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                guard AXIsProcessTrusted(), self.startTaps() else { return }
                L("hotkey taps are live")
                timer.invalidate()
                self.permissionRetry = nil
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionRetry = timer
    }

    // MARK: - Carbon backend

    private func registerCarbon(_ spec: HotkeySpec, role: Role) -> Bool {
        installHandler()
        let id = UInt32(hotKeyRefs.count + 1)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            spec.keyCode, spec.modifiers,
            EventHotKeyID(signature: signature, id: id),
            GetApplicationEventTarget(), 0, &ref
        )
        if status == noErr, let ref {
            hotKeyRefs.append(ref)
            carbonRoles[id] = role
        }
        L(status == noErr
            ? "hotkey registered: \(spec.display) (\(role == .hold ? "hold" : "hands free"))"
            : "hotkey registration FAILED for \(spec.display) (OSStatus \(status))")
        return status == noErr
    }

    private func carbonEvent(id: UInt32, pressed: Bool) {
        switch carbonRoles[id] {
        case .hold: pressed ? onPress?() : onRelease?()
        case .toggle: if pressed { onToggle?() }
        case nil: break
        }
    }

    private func installHandler() {
        guard handlerRef == nil else { return }
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let callback: EventHandlerUPP = { _, eventRef, userData in
            guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            var hotKeyID = EventHotKeyID()
            let err = GetEventParameter(
                eventRef, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
            )
            guard err == noErr, hotKeyID.signature == manager.signatureForCallback else {
                return OSStatus(eventNotHandledErr)
            }
            let pressed = GetEventKind(eventRef) == UInt32(kEventHotKeyPressed)
            let id = hotKeyID.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated { manager.carbonEvent(id: id, pressed: pressed) }
            }
            return noErr
        }
        InstallEventHandler(
            GetApplicationEventTarget(), callback, numericCast(specs.count), &specs,
            Unmanaged.passUnretained(self).toOpaque(), &handlerRef
        )
    }

    /// Readable from the C callback (which is not main-actor isolated).
    nonisolated var signatureForCallback: OSType { 0x48_45_41_52 }
}

/// The fn backend: a session-level event tap for fn held alone and/or one fn chord.
///
/// Everything here runs on the main run loop (that is where the tap's source is installed), so
/// the C callback can hop straight onto the main actor without a queue.
@MainActor
final class FnHotkeyTap {
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    var onToggle: (() -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// fn+key that means "hands free". nil when only holding fn is wanted.
    private var chord: HotkeySpec?
    /// Hold fn on its own to talk.
    private var holdAlone = false
    /// fn itself is physically down.
    private var fnDown = false
    /// A hold session is running and owes a release.
    private var holdActive = false
    /// We consumed the key-down, so its key-up must be consumed too — otherwise the target app
    /// sees a key-up with no matching key-down.
    private var owesKeyUp = false
    private var holdArm: DispatchWorkItem?

    /// Long enough that a stray tap of fn is not a dictation, short enough to disappear into the
    /// gap between pressing a key and starting to speak. Everything before this point is audio
    /// nobody recorded, which is the reason it is not larger.
    var holdDelay: TimeInterval = 0.25

    var isRunning: Bool { tap != nil }

    @discardableResult
    func start(holdAlone: Bool, chord: HotkeySpec?) -> Bool {
        stop()
        self.holdAlone = holdAlone
        self.chord = chord
        // tapCreate just returns nil without this, and the failure is indistinguishable from
        // any other; check first so the UI can say something true.
        guard AXIsProcessTrusted() else { return false }

        let mask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<FnHotkeyTap>.fromOpaque(userInfo).takeUnretainedValue()
            return MainActor.assumeIsolated { tap.handle(type: type, event: event) }
        }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            L("event tap creation refused for fn")
            return false
        }
        tap = port
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        L("fn tap on: hold fn \(holdAlone ? "yes" : "no"), chord \(chord?.display ?? "none")")
        return true
    }

    func stop() {
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        source = nil
        tap = nil
        disarmHold()
        fnDown = false
        holdActive = false
        owesKeyUp = false
    }

    // MARK: - Event handling

    /// Returns nil to swallow the event. Must stay cheap: this runs inline on every keystroke on
    /// the system, and a slow tap gets disabled by the window server.
    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let passthrough = Unmanaged.passUnretained(event)

        // The window server disables a tap that ever takes too long, or during some secure input
        // sessions. Re-arm rather than going quietly dead.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            L("event tap was DISABLED by the system (\(type.rawValue)) — re-enabled")
            // Re-enabling is not enough. The key-up that would have ended the hold was delivered
            // while the tap was off, so it is gone for good, and leaving the hold latched is how
            // the hotkey dies silently: later presses are swallowed while the engine sits in
            // .listening waiting for a release that can never arrive. End it here — a session
            // cut short is recoverable, a dead hotkey is not.
            disarmHold()
            if holdActive {
                L("tap died mid-hold — ending that session so the hotkey stays alive")
                holdActive = false
                fire(onRelease)
            }
            fnDown = false
            owesKeyUp = false
            return passthrough
        }

        let keyCode = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
        let fnHeld = event.flags.contains(.maskSecondaryFn)

        switch type {
        case .keyDown:
            // Any *other* key arriving while fn is down means fn is being used as the modifier it
            // still is — fn+F3, fn+←, fn+Delete. Cancel the pending hold instead of starting a
            // recording behind the user's back a quarter of a second later. A hold that has already
            // started is left alone: by then they are talking.
            if fnHeld, keyCode != chord?.keyCode { disarmHold() }
            guard let chord, keyCode == chord.keyCode, fnHeld, modifiersMatch(event, chord) else {
                return passthrough
            }
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return nil }
            owesKeyUp = true
            // The chord means exactly one thing: hands free. A hold already running becomes hands
            // free; if none is running, one starts. Either way the pending hold is cancelled and
            // nothing is owed, so fn coming back up afterwards must not end anything.
            disarmHold()
            holdActive = false
            L("hotkey chord: \(chord.display)")
            fire(onToggle)
            return nil

        case .keyUp:
            guard keyCode == chord?.keyCode, owesKeyUp else { return passthrough }
            owesKeyUp = false
            return nil

        case .flagsChanged:
            // Never swallow a modifier event: eating fn would desynchronise the modifier state of
            // every other app on the system.
            if fnHeld, !fnDown {
                fnDown = true
                armHold()
            } else if !fnHeld, fnDown {
                fnDown = false
                disarmHold()
                if holdActive {
                    holdActive = false
                    fire(onRelease)
                }
            }
            return passthrough

        default:
            return passthrough
        }
    }

    /// fn on its own counts only once it has been held past the threshold.
    ///
    /// The alternative — firing on the flagsChanged that reports fn going down — turns every
    /// accidental brush of the key into a dictation session, complete with a pill and a "没听到内容"
    /// a second later. A key you cannot touch without starting a recording is not usable as a
    /// modifier, and fn is still a modifier.
    private func armHold() {
        guard holdAlone else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.fnDown, !self.holdActive else { return }
                self.holdActive = true
                L("hotkey: fn held")
                self.fire(self.onPress)
            }
        }
        holdArm = work
        DispatchQueue.main.asyncAfter(deadline: .now() + holdDelay, execute: work)
    }

    private func disarmHold() {
        holdArm?.cancel()
        holdArm = nil
    }

    private func modifiersMatch(_ event: CGEvent, _ chord: HotkeySpec) -> Bool {
        event.flags.intersection(HotkeySpec.comparedCGModifiers) == chord.cgModifiers
    }

    /// The handlers start the mic and open a socket; do not do that inline in a tap callback.
    private func fire(_ handler: (() -> Void)?) {
        guard let handler else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { handler() } }
    }
}

/// Hold a key *on its own* — ` rather than ⌘` — to talk, while a quick tap still types the
/// character. One tap serves every bare-key shortcut.
///
/// Carbon cannot do this: registering a bare ` would take the key away from typing altogether.
/// So the key-down is held back until we know which it is. Released inside the threshold, it was
/// typing: the held-back key-down and its key-up are posted again, and the character lands a few
/// milliseconds late but otherwise untouched (the copy carries the original event's layout, so an
/// input method sees exactly what it would have). Still down at the threshold, it was a hold.
///
/// Same shape and the same run-loop rules as `FnHotkeyTap`.
@MainActor
final class BareKeyHoldTap {
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?

    private enum State {
        case idle
        /// Down, not yet long enough to be a hold. Holds the key-down we swallowed.
        case pending(CGEvent)
        /// Crossed the threshold; a session is running and owes a release.
        case holding
        /// Turned out to be typing before key-up; the key-down was already replayed, so the rest
        /// of this press passes through untouched.
        case typing
    }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var keyCodes: Set<UInt32> = []
    /// The key whose press is in flight; the others are ignored until it comes back up.
    private var activeKey: UInt32 = 0
    private var state = State.idle
    private var holdArm: DispatchWorkItem?

    /// A typed ` is a 60–150 ms tap; macOS key repeat does not begin before ~500 ms. This sits
    /// clear of the first and well inside the second.
    var holdDelay: TimeInterval = 0.3

    /// Stamped on the events we post ourselves, so the tap lets its own replays through.
    private static let replayMarker: Int64 = 0x48_45_41_52

    var isRunning: Bool { tap != nil }

    @discardableResult
    func start(keyCodes: Set<UInt32>) -> Bool {
        stop()
        self.keyCodes = keyCodes
        guard AXIsProcessTrusted() else { return false }

        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<BareKeyHoldTap>.fromOpaque(userInfo).takeUnretainedValue()
            return MainActor.assumeIsolated { tap.handle(type: type, event: event) }
        }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            L("event tap creation refused for hold-to-talk keys")
            return false
        }
        tap = port
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        L("hold to talk: \(keyCodes.map { KeyNames.label(for: $0) }.sorted().joined(separator: " "))")
        return true
    }

    func stop() {
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        source = nil
        tap = nil
        disarmHold()
        if case .holding = state { fire(onRelease) }
        state = .idle
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let passthrough = Unmanaged.passUnretained(event)

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            L("hold-key tap was DISABLED by the system (\(type.rawValue)) — re-enabled")
            // The key-up that would have ended this press went by while the tap was off. Same
            // reasoning as the fn tap: end a running session rather than leave it latched.
            disarmHold()
            if case .holding = state { fire(onRelease) }
            state = .idle
            return passthrough
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Self.replayMarker else {
            return passthrough
        }

        let code = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
        let isOurKey: Bool
        if case .idle = state { isOurKey = keyCodes.contains(code) } else { isOurKey = code == activeKey }
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        switch (type, state) {
        case (.keyDown, .idle):
            // ⌘` and friends belong to the combo (Carbon); a repeat with nothing before it is the
            // tail of one whose modifier was let go early. Neither is ours.
            guard isOurKey, !isRepeat, !hasModifiers(event), let copy = event.copy() else {
                return passthrough
            }
            activeKey = code
            state = .pending(copy)
            armHold()
            return nil

        case (.keyDown, .pending(let held)):
            // Another key while ours is still undecided: this is typing, e.g. a fast "`a". Put the
            // held-back key-down back *in order*, ahead of this one — posting ours and returning
            // this one would let this one overtake it.
            disarmHold()
            state = .typing
            replay(held)
            if isOurKey { return nil } // a repeat of ours cannot arrive here before the threshold
            if let copy = event.copy() { replay(copy) }
            return nil

        case (.keyDown, .holding):
            // Our key's auto-repeat must not type a line of backticks while they talk.
            return isOurKey ? nil : passthrough

        case (.keyUp, .pending(let held)):
            guard isOurKey else { return passthrough }
            disarmHold()
            state = .idle
            replay(held)
            if let up = event.copy() { replay(up) }
            return nil

        case (.keyUp, .holding):
            guard isOurKey else { return passthrough }
            state = .idle
            fire(onRelease)
            return nil

        case (.keyUp, .typing):
            if isOurKey { state = .idle }
            return passthrough

        default:
            return passthrough
        }
    }

    private func hasModifiers(_ event: CGEvent) -> Bool {
        !event.flags.intersection(HotkeySpec.comparedCGModifiers.union(.maskSecondaryFn)).isEmpty
    }

    private func replay(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: Self.replayMarker)
        event.post(tap: .cgSessionEventTap)
    }

    private func armHold() {
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, case .pending = self.state else { return }
                self.state = .holding
                L("hotkey: \(KeyNames.label(for: self.activeKey)) held")
                self.fire(self.onPress)
            }
        }
        holdArm = work
        DispatchQueue.main.asyncAfter(deadline: .now() + holdDelay, execute: work)
    }

    private func disarmHold() {
        holdArm?.cancel()
        holdArm = nil
    }

    private func fire(_ handler: (() -> Void)?) {
        guard let handler else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { handler() } }
    }
}
