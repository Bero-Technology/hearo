import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Drops text into whatever app had focus.
///
/// Same mechanism Wispr Flow / Typeless use: put the text on the pasteboard, synthesize ⌘V,
/// then put the pasteboard back. It works in every app that supports paste, which is the
/// point — AXSelectedText assignment only works in a minority of apps.
///
/// Requires Accessibility permission to post the keystroke. Without it we still leave the
/// text on the clipboard, so the feature degrades to "press ⌘V yourself".
enum TextInjector {
    enum Result {
        case pasted
        case clipboardOnly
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
        guard !text.isEmpty else { return .clipboardOnly }
        let pasteboard = NSPasteboard.general
        let snapshot = archive(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        guard isTrusted else {
            L("no Accessibility permission — left text on the clipboard")
            if !promptedForTrust {
                promptedForTrust = true
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
            }
            return .clipboardOnly
        }

        // Let the physical modifiers from the hotkey settle before synthesizing our own chord,
        // otherwise a still-held ⌘ can turn ⌘V into something else in the target app.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            postCommandV()
            // Restore only after the target app has had time to read the pasteboard.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                restore(snapshot, to: pasteboard)
            }
        }
        return .pasted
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
