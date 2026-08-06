import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Click, then press a combo. Needed because ⌘` is a real conflict risk (macOS uses it for
/// "move focus to next window"), so changing the hotkey has to be trivial.
struct HotkeyRecorder: NSViewRepresentable {
    @Binding var spec: HotkeySpec

    func makeNSView(context: Context) -> RecorderView {
        let view = RecorderView()
        view.onCapture = { spec = $0 }
        view.spec = spec
        return view
    }

    func updateNSView(_ view: RecorderView, context: Context) {
        view.spec = spec
        view.needsDisplay = true
    }

    final class RecorderView: NSView {
        var onCapture: ((HotkeySpec) -> Void)?
        var spec: HotkeySpec = .fallback
        private var recording = false {
            didSet { needsDisplay = true }
        }

        override var acceptsFirstResponder: Bool { true }
        override var intrinsicContentSize: NSSize { NSSize(width: 128, height: 24) }

        override func mouseDown(with event: NSEvent) {
            recording = true
            window?.makeFirstResponder(self)
        }

        override func resignFirstResponder() -> Bool {
            recording = false
            return true
        }

        override func keyDown(with event: NSEvent) {
            guard recording else {
                super.keyDown(with: event)
                return
            }
            capture(event)
        }

        /// ⌘-combos arrive as key equivalents, not keyDown, so both paths are needed.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard recording else { return false }
            capture(event)
            return true
        }

        private func capture(_ event: NSEvent) {
            if event.keyCode == UInt16(kVK_Escape) {
                recording = false
                return
            }
            let modifiers = HotkeySpec.carbonModifiers(from: event.modifierFlags)
            // NSEvent sets .function for arrows and F-keys too, so the flag only means "fn is
            // physically held" for keys that are not themselves function keys.
            let usesFn = event.modifierFlags.contains(.function)
                && !KeyNames.isFunctionKey(UInt32(event.keyCode))
            // A bare key would fire while typing; require at least one modifier.
            guard modifiers != 0 || usesFn else { NSSound.beep(); return }
            let captured = HotkeySpec(
                keyCode: UInt32(event.keyCode), modifiers: modifiers, usesFn: usesFn
            )
            spec = captured
            recording = false
            onCapture?(captured)
        }

        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            (recording ? NSColor.controlAccentColor.withAlphaComponent(0.16)
                       : NSColor.labelColor.withAlphaComponent(0.06)).setFill()
            path.fill()
            (recording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
            path.lineWidth = 1
            path.stroke()

            let label = recording ? "按下组合键…" : spec.display
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: recording ? NSColor.controlAccentColor : NSColor.labelColor,
            ]
            let size = label.size(withAttributes: attributes)
            label.draw(
                at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
                withAttributes: attributes
            )
        }
    }
}
