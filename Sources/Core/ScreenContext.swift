import AppKit
import ApplicationServices

/// Reads the text of the window you are dictating into, so names that are *on screen* come out
/// spelled right.
///
/// Wispr Flow does this by screenshotting your active window every few seconds and uploading
/// the image. This reads the same information straight out of the accessibility tree instead:
/// no screenshot, no image ever leaves the machine, ~10ms instead of a network round trip, and
/// it needs no permission beyond the Accessibility access already required to paste.
///
/// Only the extracted *terms* are sent anywhere, and only to Soniox as decoding hints.
enum ScreenContext {
    /// Cap the walk. A big Electron window can have tens of thousands of nodes and we are on a
    /// deadline measured in milliseconds.
    private static let nodeBudget = 1_500
    private static let deadline: TimeInterval = 0.20

    static var isAvailable: Bool { AXIsProcessTrusted() }

    /// Candidate terms from the frontmost window. Safe to call off the main thread — and it
    /// should be, because an unresponsive target app can make AX calls block.
    static func terms(limit: Int) -> [String] {
        let text = harvest()
        guard !text.isEmpty else { return [] }
        return TermExtractor.candidates(in: text, limit: limit).map(\.term)
    }

    static func harvest() -> String {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication else { return "" }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        // Without this, a hung app can stall us for the default six seconds.
        AXUIElementSetMessagingTimeout(axApp, Float(deadline))

        guard let window = copy(axApp, kAXFocusedWindowAttribute) else { return "" }
        var pieces: [String] = []
        var budget = nodeBudget
        let stopAt = Date().addingTimeInterval(deadline)
        walk(window, into: &pieces, budget: &budget, depth: 0, stopAt: stopAt)
        return pieces.joined(separator: " ")
    }

    // MARK: - Tree walk

    private static func walk(
        _ element: AXUIElement, into pieces: inout [String],
        budget: inout Int, depth: Int, stopAt: Date
    ) {
        guard budget > 0, depth < 14, Date() < stopAt else { return }
        budget -= 1

        for attribute in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
            guard let value = copyString(element, attribute) else { continue }
            // Skip empties and anything so large it is a whole document rather than a label.
            if value.count > 1, value.count < 4_000 { pieces.append(value) }
        }

        guard let children = copyValue(element, kAXChildrenAttribute) as? [AXUIElement] else { return }
        for child in children {
            walk(child, into: &pieces, budget: &budget, depth: depth + 1, stopAt: stopAt)
        }
    }

    // MARK: - AX helpers

    private static func copyValue(_ element: AXUIElement, _ attribute: String) -> Any? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private static func copyString(_ element: AXUIElement, _ attribute: String) -> String? {
        copyValue(element, attribute) as? String
    }

    private static func copy(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copyValue(element, attribute) else { return nil }
        // CFTypeRef bridging: only force through when it really is an element.
        guard CFGetTypeID(value as CFTypeRef) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}
