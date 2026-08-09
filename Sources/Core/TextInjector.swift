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
///   2. **⌘V** for everything else. This is the workhorse, not an edge case: not finding a
///      writable element means the probe could not recognise one, which is common in browsers,
///      Electron apps and editors with custom text views — all of which paste fine. The
///      clipboard is borrowed and put back afterwards.
///   3. **Clipboard only**, when Accessibility permission is missing or no app is frontmost.
///      The pill says which, because "it's on the clipboard" and "it's on the clipboard
///      *because you never granted the permission*" need different reactions.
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
    /// Same, for the one time we take over the screen to explain the problem.
    nonisolated(unsafe) private static var explainedMissingTrust = false

    static func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    @discardableResult
    static func insert(_ text: String) -> Result {
        guard !text.isEmpty else { return .clipboardOnly(.noTextField) }

        guard isTrusted else {
            copyToClipboard(text)
            L("no Accessibility permission — left text on the clipboard"
                + (CodeSignature.grantsDieOnRebuild ? " (ad-hoc build: a rebuild invalidates the grant)" : ""))
            requestTrustOnce()
            explainMissingTrustOnce()
            return .clipboardOnly(.noPermission)
        }

        // Preferred: write into the field itself. No clipboard involved, nothing to restore,
        // no synthetic keystroke that another app might interpret differently.
        if let field = focusedEditableElement(), setSelectedText(field, to: text) {
            return .inserted
        }

        // Everything else goes through ⌘V. Failing to *find* a writable element says very
        // little: plenty of apps that paste perfectly well (Electron, browsers, editors with
        // custom text views) expose nothing the probe above can recognise. Treating that as
        // "nowhere to type" is how this used to land on the clipboard instead of in the app.
        guard NSWorkspace.shared.frontmostApplication != nil else {
            copyToClipboard(text)
            L("no frontmost app — left text on the clipboard")
            return .clipboardOnly(.noTextField)
        }
        pasteViaClipboard(text)
        return .pasted
    }

    // MARK: - Direct insertion

    /// The focused element, if it is something you can type into.
    private static func focusedEditableElement() -> AXUIElement? {
        guard let element = focusedElement() else { return nil }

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

    /// Whatever currently has keyboard focus.
    ///
    /// The system-wide element is asked first but answers `nil` for a lot of apps, so the
    /// frontmost app is asked directly as well — it knows its own focus even when the
    /// system-wide proxy will not say.
    private static func focusedElement() -> AXUIElement? {
        if let element = copyElement(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) {
            return element
        }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        if let element = copyElement(app, kAXFocusedUIElementAttribute) { return element }
        // Last resort: the focused window may still point at the field inside it.
        guard let window = copyElement(app, kAXFocusedWindowAttribute) else { return nil }
        return copyElement(window, kAXFocusedUIElementAttribute)
    }

    private static func copyElement(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value as CFTypeRef) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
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

    /// The system prompt is not enough on its own, for two reasons: it is fired at launch, when
    /// nobody is looking, and for a rebuilt ad-hoc build it sends you to a checkbox that is
    /// *already ticked*. So the first dictation that lands on the clipboard instead of in the
    /// app opens our own settings, which can actually say what happened.
    ///
    /// Once per launch. Stealing focus is a real cost, but it is paid only when the text did not
    /// go where it was supposed to and the pill's two seconds are the only other explanation.
    private static func explainMissingTrustOnce() {
        guard !explainedMissingTrust else { return }
        explainedMissingTrust = true
        NotificationCenter.default.post(name: .hearoAccessibilityBlocked, object: nil)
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
