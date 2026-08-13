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
///   3. **Clipboard only**, when Accessibility permission is missing outright or nothing is
///      frontmost — the two cases where there is genuinely nowhere to put the text. The pill
///      says which, because "it's on the clipboard" and "it's on the clipboard *because you
///      never granted the permission*" need different reactions.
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
            /// We tried both routes and neither changed the field. The text is on the clipboard
            /// and the user does have to paste it — saying so is the only honest option.
            case notAccepted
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

    /// Puts `text` into the focused field and reports what actually happened.
    ///
    /// `onSettled` fires later, once the ⌘V route has had time to be honoured, with the final
    /// verdict — the return value is the best guess available synchronously, and for the paste
    /// route that guess cannot be confirmed until the target app has processed the keystroke.
    @discardableResult
    static func insert(_ text: String, onSettled: ((Result) -> Void)? = nil) -> Result {
        guard !text.isEmpty else { return .clipboardOnly(.noTextField) }

        guard isTrusted else {
            copyToClipboard(text)
            L("no Accessibility permission — left text on the clipboard"
                + (CodeSignature.grantsDieOnRebuild ? " (ad-hoc build: a rebuild invalidates the grant)" : ""))
            requestTrustOnce()
            explainMissingTrustOnce()
            return .clipboardOnly(.noPermission)
        }

        let field = focusedEditableElement()
        // Read the field *before* writing, so "did this land" is answerable afterwards.
        let baseline = field.flatMap(value(of:))
        let target = bundleID(of: field)

        // Preferred: write into the field itself. No clipboard involved, nothing to restore,
        // no synthetic keystroke that another app might interpret differently.
        //
        // Skipped entirely for apps already caught lying: proving the write did nothing means
        // polling the value for ~90ms, and that cost was being paid on every single insert because
        // nothing remembered the answer from last time.
        if let target, InsertRoute.lies(target) {
            pasteViaClipboard(text) { pastedOK in
                guard let field, let baseline else { return }
                let landed = pastedOK || valueChanged(field, from: baseline)
                onSettled?(landed ? .pasted : .clipboardOnly(.notAccepted))
            }
            return .pasted
        }

        if let field, setSelectedText(field, to: text) {
            guard let baseline else {
                // The element does not expose its value, so there is nothing to compare against.
                // Trust the success code rather than risk pasting a second copy.
                return .inserted
            }
            if valueChanged(field, from: baseline) {
                // An app that used to lie and now tells the truth gets its route back. Apps do gain
                // a working accessibility tree between versions, and a permanent verdict would keep
                // punishing one that has been fixed.
                if let target { InsertRoute.clear(target) }
                return .inserted
            }
            // Chromium accepts the write, returns success, and does nothing with it. The API told
            // us it worked; the field says otherwise, and the field is the one that matters.
            L("direct write reported success but the field never changed — falling through to ⌘V")
            if let target { InsertRoute.remember(target) }
        }

        // ⌘V needs somewhere to land. With nothing frontmost the keystroke goes to no one, and
        // the text would be reported as delivered while sitting only on the clipboard.
        guard NSWorkspace.shared.frontmostApplication != nil else {
            copyToClipboard(text)
            L("no frontmost app — left text on the clipboard")
            return .clipboardOnly(.noTextField)
        }

        // Either the element refuses a direct write (terminals, some web views), we could not
        // identify one at all, or the write was silently dropped. All three end here: ⌘V lands in
        // the overwhelming majority of apps.
        pasteViaClipboard(text) { pastedOK in
            // Two ways to know it landed, and the field is only one of them.
            //
            // `pastedOK` means the target actually read the pasteboard — which is the *only*
            // evidence available when no editable element could be identified, and that is the
            // common case in browsers and Electron apps. This used to bail out before using it:
            // no field meant no answer, so the optimistic "已插入" stood no matter what happened,
            // and a paste that went nowhere was indistinguishable from one that worked.
            guard let field, let baseline else {
                if !pastedOK {
                    L("⌘V: nobody read the clipboard — the text did not land")
                }
                onSettled?(pastedOK ? .pasted : .clipboardOnly(.notAccepted))
                return
            }
            let landed = pastedOK || valueChanged(field, from: baseline)
            if !landed {
                L("⌘V did not change the field either — the text is on the clipboard")
            }
            onSettled?(landed ? .pasted : .clipboardOnly(.notAccepted))
        }
        return .pasted
    }

    /// Whether the element's value differs from `baseline`, giving the app a moment to apply the
    /// change.
    ///
    /// "The value changed" rather than "the value contains our text" on purpose: apps normalise
    /// what you insert — smart quotes, dashes, whitespace collapsing — so a containment check
    /// reports failure on a perfectly good insert, and a false failure means pasting a *second*
    /// copy. A write that was silently dropped changes nothing at all, which is exactly what this
    /// distinguishes.
    private static func valueChanged(_ element: AXUIElement, from baseline: String) -> Bool {
        // ~90ms, in small steps: an AX write is applied by the target app's next turn of its own
        // run loop, not synchronously with our call.
        for _ in 0..<6 {
            if let current = value(of: element), current != baseline { return true }
            Thread.sleep(forTimeInterval: 0.015)
        }
        return false
    }

    /// Which app owns the field we are about to write into.
    ///
    /// From the element's own pid rather than `frontmostApplication`: by delivery time the front
    /// app is *usually* still the target, and "usually" is how you end up remembering a verdict
    /// against the wrong app.
    private static func bundleID(of element: AXUIElement?) -> String? {
        guard let element else {
            return NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    private static func value(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success
        else { return nil }
        return value as? String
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

    /// Puts `text` on the general pasteboard, marked so clipboard managers do not archive it.
    ///
    /// Everything you dictate passes through here on the ⌘V route. Without a marker, every
    /// clipboard-history tool keeps a permanent copy of every sentence you ever spoke — which is a
    /// far longer-lived record than the transcript file, and one this app never told you about.
    /// `org.nspasteboard.TransientType` is the community convention those tools honour; the
    /// concealed type additionally asks them not to display it.
    static func copyToClipboard(_ text: String, transient: Bool = true) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        guard transient else { return }
        pasteboard.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        pasteboard.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
    }

    private static func pasteViaClipboard(_ text: String, onSettled: @escaping (Bool) -> Void) {
        let pasteboard = NSPasteboard.general
        let snapshot = archive(pasteboard)
        copyToClipboard(text)
        let changeCount = pasteboard.changeCount

        whenModifiersClear {
            postCommandV()
            // Give the target app time to service the keystroke before deciding, and before
            // taking the clipboard back out from under it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                // A target that read the pasteboard is the strongest signal available when there
                // is no field to inspect.
                onSettled(pasteboard.changeCount != changeCount)
                restore(snapshot, to: pasteboard)
            }
        }
    }

    /// Runs `body` once the modifier keys are physically up (or after a short grace period).
    ///
    /// A fixed 80ms delay was enough for ⌘`: you release the whole chord at once. With fn+Space
    /// people routinely keep fn held for a moment after letting go of Space, and a synthetic ⌘V
    /// that arrives while fn is physically down is not read as paste by every app — which looks
    /// exactly like "it said inserted and nothing happened".
    private static func whenModifiersClear(_ body: @escaping () -> Void) {
        let watched: CGEventFlags = [
            .maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn,
        ]
        func attempt(_ remaining: Int) {
            let held = CGEventSource.flagsState(.combinedSessionState).intersection(watched)
            guard !held.isEmpty, remaining > 0 else {
                if !held.isEmpty { L("modifiers still held at paste time — going ahead anyway") }
                body()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { attempt(remaining - 1) }
        }
        // Up to ~400ms of waiting; past that the user is holding a modifier for their own reasons.
        attempt(20)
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
