import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Global hotkey. Two backends, because no single macOS API covers both cases:
///
///   * **Carbon `RegisterEventHotKey`** for ⌘/⌥/⌃/⇧ combos. Needs no permission whatsoever, so
///     recording works on a fresh install with zero prompts, and it delivers both
///     `kEventHotKeyPressed` and `kEventHotKeyReleased` — which is what push-to-talk is built on.
///   * **A `CGEventTap`** for anything involving fn / 🌐. Carbon has no modifier bit for fn, so
///     that combo is simply not expressible there. The tap costs an Accessibility grant (already
///     required to paste) and has to *swallow* the keystroke, otherwise holding fn+Space types a
///     line of spaces into whatever you are dictating into.
///
/// The tap sees every key event on the system. It reads the key code and the modifier flags of
/// each one to decide "is this our combo", and nothing else: no key is stored, logged or
/// forwarded anywhere.
@MainActor
final class HotkeyManager {
    static let shared = HotkeyManager()

    enum Problem: Equatable {
        /// Another app (or macOS) already owns this combo.
        case taken
        /// An fn combo without the Accessibility grant the tap needs.
        case needsPermission

        var message: String {
            switch self {
            case .taken: return "这个组合键被占用了，换一个"
            case .needsPermission: return "fn 组合键需要辅助功能权限"
            }
        }
    }

    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    /// fn+Space: "hands free", whatever that means for the session currently running.
    var onToggle: (() -> Void)?

    /// True when the press being reported already survived the tap's own hold threshold, so the
    /// caller must not apply a second one. Without this, a hold is measured from the moment it was
    /// *confirmed* rather than from when it began, and every short utterance gets reclassified.
    private(set) var preQualifiedHold = false

    /// Non-nil when the last register() did not take effect, so the UI can say why.
    private(set) var problem: Problem?
    var isRegistered: Bool { problem == nil }

    private let signature: OSType = 0x48_45_41_52 // 'HEAR'
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    private let tap = FnHotkeyTap()
    private var spec = HotkeySpec.fallback
    /// Retries an fn combo until the Accessibility grant arrives — the user is off in System
    /// Settings when we first fail, and silently staying dead is the worst outcome.
    private var permissionRetry: Timer?

    private init() {
        tap.onPress = { [weak self] in
            self?.preQualifiedHold = true
            self?.onPress?()
        }
        tap.onRelease = { [weak self] in self?.onRelease?() }
        tap.onToggle = { [weak self] in
            self?.preQualifiedHold = false
            self?.onToggle?()
        }
    }

    /// Carbon presses have no threshold of their own, so the caller keeps applying its own.
    func markCarbonPress() { preQualifiedHold = false }

    // MARK: - Registration

    func register(_ spec: HotkeySpec) {
        self.spec = spec
        permissionRetry?.invalidate()
        permissionRetry = nil
        unregister()

        tap.holdToTalk = ConfigStore.shared.config.fnHoldToTalk
        guard spec.needsEventTap else {
            problem = registerCarbon(spec) ? nil : .taken
            return
        }
        if tap.start(spec) {
            problem = nil
        } else {
            problem = .needsPermission
            L("fn hotkey needs Accessibility — will retry once it is granted")
            schedulePermissionRetry()
        }
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        tap.stop()
    }

    private func schedulePermissionRetry() {
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                guard AXIsProcessTrusted(), self.tap.start(self.spec) else { return }
                self.problem = nil
                timer.invalidate()
                self.permissionRetry = nil
                L("fn hotkey is live: \(self.spec.display)")
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionRetry = timer
    }

    // MARK: - Carbon backend

    private func registerCarbon(_ spec: HotkeySpec) -> Bool {
        installHandler()
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            spec.keyCode, spec.modifiers,
            EventHotKeyID(signature: signature, id: 1),
            GetApplicationEventTarget(), 0, &ref
        )
        hotKeyRef = (status == noErr) ? ref : nil
        L(status == noErr
            ? "hotkey registered: \(spec.display)"
            : "hotkey registration FAILED for \(spec.display) (OSStatus \(status))")
        return status == noErr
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
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if pressed { manager.markCarbonPress(); manager.onPress?() } else { manager.onRelease?() }
                }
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

/// The fn-combo backend: a session-level event tap that swallows exactly one chord.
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
    private var spec = HotkeySpec.fnSpace
    /// fn itself is physically down.
    private var fnDown = false
    /// A hold session is running and owes a release.
    private var holdActive = false
    /// We consumed the key-down, so its key-up must be consumed too — otherwise the target app
    /// sees a key-up with no matching key-down.
    private var owesKeyUp = false
    private var holdArm: DispatchWorkItem?

    /// Hold fn on its own to talk.
    var holdToTalk = true
    /// Long enough that a stray tap of fn is not a dictation, short enough to disappear into the
    /// gap between pressing a key and starting to speak. Everything before this point is audio
    /// nobody recorded, which is the reason it is not larger.
    var holdDelay: TimeInterval = 0.25

    var isRunning: Bool { tap != nil }

    @discardableResult
    func start(_ spec: HotkeySpec) -> Bool {
        stop()
        self.spec = spec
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
            L("event tap creation refused for \(spec.display)")
            return false
        }
        tap = port
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        L("hotkey registered via event tap: \(spec.display)")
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
            // Re-enabling is not enough. The key-up that would have ended the chord was delivered
            // while the tap was off, so it is gone for good, and leaving the chord latched is how
            // the hotkey dies silently: the chord stays latched, later presses are swallowed,
            // while the engine sits in .listening waiting for a release that can never arrive.
            // End the chord here — a session cut short is recoverable, a dead hotkey is not.
            disarmHold()
            if holdActive {
                L("tap died mid-chord — ending that session so the hotkey stays alive")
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
            if fnHeld, keyCode != spec.keyCode { disarmHold() }
            guard keyCode == spec.keyCode, fnHeld, modifiersMatch(event) else { return passthrough }
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return nil }
            owesKeyUp = true
            // fn+Space means exactly one thing now: hands free. A hold already running becomes
            // hands free; if none is running, one starts. Either way the pending hold is cancelled
            // and nothing is owed, so fn coming back up afterwards must not end anything.
            disarmHold()
            holdActive = false
            L("hotkey chord: \(spec.display)")
            fire(onToggle)
            return nil

        case .keyUp:
            guard keyCode == spec.keyCode, owesKeyUp else { return passthrough }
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
        guard holdToTalk else { return }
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

    private func modifiersMatch(_ event: CGEvent) -> Bool {
        event.flags.intersection(HotkeySpec.comparedCGModifiers) == spec.cgModifiers
    }

    /// The handlers start the mic and open a socket; do not do that inline in a tap callback.
    private func fire(_ handler: (() -> Void)?) {
        guard let handler else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { handler() } }
    }
}
