import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Gets the transcript into whatever you were typing in.
///
/// Three routes, best first:
///
///   1. **Straight into the focused field** via the Accessibility API. Replaces the selection
///      exactly like typing would, and never touches your clipboard — whatever you had copied
///      stays copied.
///   2. **⌘V**, for apps that expose no writable text element *and* for apps where we cannot
///      identify the field at all. The clipboard is borrowed and put back afterwards.
///   3. **Clipboard only**, and only when Accessibility permission is missing outright — that is
///      the one case where there is genuinely nothing else we are allowed to do.
///
/// Route 2 used to be reserved for elements that existed but refused a direct write, with
/// "could not identify a text field" falling through to route 3. That was wrong: the words end
/// up sitting on the clipboard while you stare at a cursor, and "go paste it yourself" is not a
/// feature. If the hotkey was pressed at all, something was being typed into; ⌘V lands there.
enum TextInjector {
    enum Result: Equatable {
        /// Written directly into the focused field.
        case inserted
        /// Pasted with a synthetic ⌘V.
        case pasted
        case clipboardOnly(Reason)

        enum Reason: Equatable {
            case noPermission
            case noTextField
        }

        var reachedTheApp: Bool { self == .inserted || self == .pasted }
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Only ask once per launch — the right moment is the first insert that couldn't happen,
    /// not every startup.
    nonisolated(unsafe) private static var promptedForTrust = false

    static func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    @discardableResult
    static func insert(_ text: String) -> Result {
        guard !text.isEmpty else { return .clipboardOnly(.noTextField) }

        guard isTrusted else {
            copyToClipboard(text)
            L("no Accessibility permission — left text on the clipboard")
            requestTrustOnce()
            return .clipboardOnly(.noPermission)
        }

        // Preferred: write into the field itself. No clipboard involved, nothing to restore,
        // no synthetic keystroke that another app might interpret differently.
        if let field = focusedEditableElement(), setSelectedText(field, to: text) {
            return .inserted
        }

        // Either the element refuses a direct write (terminals, some web views) or we could not
        // identify one at all. Both end here: ⌘V lands in the overwhelming majority of apps, and
        // the alternative is leaving the words on the clipboard for the user to paste by hand.
        pasteViaClipboard(text)
        return .pasted
    }

    /// Called when a dictation *starts*, so the work of waking up a target app's accessibility
    /// tree overlaps with the talking instead of delaying the insert.
    ///
    /// Chromium — and therefore every Electron app, including some of the ones people dictate
    /// into most — ships with its accessibility tree switched off, and builds it only once an
    /// assistive client asks. Until then the focused "element" is not the text field, so route 1
    /// silently degrades to a ⌘V for the entire app. Asking costs one AX write per process.
    static func prepareTarget() {
        guard isTrusted, let app = NSWorkspace.shared.frontmostApplication else { return }
        let pid = app.processIdentifier
        guard !preparedApps.contains(pid) else { return }
        let element = AXUIElementCreateApplication(pid)
        // A hung target must not hold up the hotkey.
        AXUIElementSetMessagingTimeout(element, 0.25)
        // Chromium's own opt-in. AXEnhancedUserInterface is the older AppKit-side equivalent and
        // is deliberately not set: several apps rearrange their windows when it flips.
        let status = AXUIElementSetAttributeValue(
            element, "AXManualAccessibility" as CFString, kCFBooleanTrue
        )
        preparedApps.insert(pid)
        if status == .success {
            L("asked \(app.localizedName ?? "the target app") to build its accessibility tree")
        }
    }

    /// Processes already asked. Keyed by pid, so a relaunched app is asked again.
    nonisolated(unsafe) private static var preparedApps = Set<pid_t>()

    // MARK: - Direct insertion

    /// The focused element, if it is something you can type into.
    private static func focusedEditableElement() -> AXUIElement? {
        if let element = editableFocus(of: AXUIElementCreateSystemWide()) { return element }
        // The system-wide element reports nothing focused in some apps even when their own app
        // element knows perfectly well — asking the frontmost app directly is a second,
        // independent route to the same field.
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        return editableFocus(of: AXUIElementCreateApplication(pid))
    }

    private static func editableFocus(of root: AXUIElement) -> AXUIElement? {
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused as CFTypeRef) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement

        // Settable selected text is the real test: it is exactly the capability we need, and it
        // holds for native fields, web inputs and most editors alike.
        var settable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
           settable.boolValue {
            return element
        }

        // Some elements under-report settability but still behave; fall back to the role.
        var role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
              let name = role as? String else { return nil }
        let editableRoles: Set<String> = [
            kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField",
        ]
        return editableRoles.contains(name) ? element : nil
    }

    private static func setSelectedText(_ element: AXUIElement, to text: String) -> Bool {
        let status = AXUIElementSetAttributeValue(
            element, kAXSelectedTextAttribute as CFString, text as CFTypeRef
        )
        if status != .success {
            L("direct insert refused (AXError \(status.rawValue)) — falling back to ⌘V")
        }
        return status == .success
    }

    // MARK: - Clipboard routes

    private static func copyToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private static func pasteViaClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        let snapshot = archive(pasteboard)
        copyToClipboard(text)

        // Let the physical modifiers from the hotkey settle before synthesizing our own chord,
        // otherwise a still-held ⌘ can turn ⌘V into something else in the target app.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            postCommandV()
            // Restore only after the target app has had time to read the pasteboard.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                restore(snapshot, to: pasteboard)
            }
        }
    }

    /// Ask at launch when auto-insert is on but the permission is missing — without it the app
    /// silently degrades to "everything lands on your clipboard", which is not obviously a
    /// permissions problem from the outside.
    static func promptForTrustIfNeeded() {
        guard !isTrusted else { return }
        requestTrustOnce()
    }

    private static func requestTrustOnce() {
        guard !promptedForTrust else { return }
        promptedForTrust = true
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    // MARK: - Keystroke

    private static func postCommandV() {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return }
        source.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalKeyboardEvents, .permitLocalMouseEvents, .permitSystemDefinedEvents],
            state: .eventSuppressionStateSuppressionInterval
        )
        let vKey = CGKeyCode(kVK_ANSI_V)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false) else { return }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cgAnnotatedSessionEventTap)
        up.post(tap: .cgAnnotatedSessionEventTap)
    }

    // MARK: - Pasteboard round-trip

    private typealias Snapshot = [[NSPasteboard.PasteboardType: Data]]

    private static func archive(_ pasteboard: NSPasteboard) -> Snapshot {
        var snapshot: Snapshot = []
        for item in pasteboard.pasteboardItems ?? [] {
            var payload: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { payload[type] = data }
            }
            if !payload.isEmpty { snapshot.append(payload) }
        }
        return snapshot
    }

    private static func restore(_ snapshot: Snapshot, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !snapshot.isEmpty else { return }
        let items: [NSPasteboardItem] = snapshot.map { payload in
            let item = NSPasteboardItem()
            for (type, data) in payload { item.setData(data, forType: type) }
            return item
        }
        pasteboard.writeObjects(items)
    }
}
