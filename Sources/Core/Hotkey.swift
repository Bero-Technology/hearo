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

    /// Non-nil when the last register() did not take effect, so the UI can say why.
    private(set) var problem: Problem?
    var isRegistered: Bool { problem == nil }

    private let signature: OSType = 0x51_55_4C_4C // 'QULL'
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    private let tap = FnHotkeyTap()
    private var spec = HotkeySpec.fallback
    /// Retries an fn combo until the Accessibility grant arrives — the user is off in System
    /// Settings when we first fail, and silently staying dead is the worst outcome.
    private var permissionRetry: Timer?

    private init() {
        tap.onPress = { [weak self] in self?.onPress?() }
        tap.onRelease = { [weak self] in self?.onRelease?() }
    }

    // MARK: - Registration

    func register(_ spec: HotkeySpec) {
        self.spec = spec
        permissionRetry?.invalidate()
        permissionRetry = nil
        unregister()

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
                    if pressed { manager.onPress?() } else { manager.onRelease?() }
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
    nonisolated var signatureForCallback: OSType { 0x51_55_4C_4C }
}

/// The fn-combo backend: a session-level event tap that swallows exactly one chord.
///
/// Everything here runs on the main run loop (that is where the tap's source is installed), so
/// the C callback can hop straight onto the main actor without a queue.
@MainActor
final class FnHotkeyTap {
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var spec = HotkeySpec.fnSpace
    /// The chord is down and a release is still owed.
    private var isDown = false
    /// We consumed the key-down, so its key-up must be consumed too — otherwise the target app
    /// sees a key-up with no matching key-down.
    private var owesKeyUp = false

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
        isDown = false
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
            // the hotkey dies silently: every later press hits `guard !isDown` and is swallowed,
            // while the engine sits in .listening waiting for a release that can never arrive.
            // End the chord here — a session cut short is recoverable, a dead hotkey is not.
            if isDown {
                L("tap died mid-chord — ending that session so the hotkey stays alive")
                isDown = false
                fire(onRelease)
            }
            owesKeyUp = false
            return passthrough
        }

        let keyCode = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
        let fnHeld = event.flags.contains(.maskSecondaryFn)

        switch type {
        case .keyDown:
            guard keyCode == spec.keyCode, fnHeld, modifiersMatch(event) else { return passthrough }
            // Auto-repeat while you hold the key is not a second press.
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return nil }
            owesKeyUp = true
            guard !isDown else { return nil }
            isDown = true
            // The one line that separates "the tap never saw the key" from "the engine refused
            // it". Without it, both look identical from the outside: nothing happens.
            L("hotkey down (tap)")
            fire(onPress)
            return nil

        case .keyUp:
            guard keyCode == spec.keyCode, owesKeyUp else { return passthrough }
            owesKeyUp = false
            if isDown {
                isDown = false
                fire(onRelease)
            }
            return nil

        case .flagsChanged:
            // Letting go of fn first ends the chord. Never swallow a modifier event: eating fn
            // would desynchronise the modifier state of every other app.
            if isDown, !fnHeld {
                isDown = false
                fire(onRelease)
            }
            return passthrough

        default:
            return passthrough
        }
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
