import AppKit
import Carbon.HIToolbox

/// Global hotkey via Carbon's RegisterEventHotKey.
///
/// Deliberately *not* a CGEventTap: RegisterEventHotKey needs no Accessibility permission
/// (so recording works on a fresh install with zero prompts) and it delivers both
/// `kEventHotKeyPressed` and `kEventHotKeyReleased`, which is what makes
/// push-to-talk possible.
@MainActor
final class HotkeyManager {
    static let shared = HotkeyManager()

    /// Set after a register() attempt so the UI can tell the user the combo was rejected.
    private(set) var lastStatus: OSStatus = noErr
    var isRegistered: Bool { hotKeyRef != nil && lastStatus == noErr }

    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?

    private let signature: OSType = 0x48_45_41_52 // 'HEAR'
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    private init() {}

    func installHandler() {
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
    nonisolated var signatureForCallback: OSType { 0x48_45_41_52 }

    @discardableResult
    func register(_ spec: HotkeySpec) -> OSStatus {
        installHandler()
        unregister()
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            spec.keyCode, spec.modifiers,
            EventHotKeyID(signature: signature, id: 1),
            GetApplicationEventTarget(), 0, &ref
        )
        hotKeyRef = (status == noErr) ? ref : nil
        lastStatus = status
        L(status == noErr
            ? "hotkey registered: \(spec.display)"
            : "hotkey registration FAILED for \(spec.display) (OSStatus \(status))")
        return status
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
    }
}
