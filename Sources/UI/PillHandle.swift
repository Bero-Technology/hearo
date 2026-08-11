import AppKit
import SwiftUI

/// The small handle at the capsule's left end that opens the character list.
///
/// Where it is, is the design decision. The obvious place looks like the gap between the character
/// and the bar — that is where the relationship *lives*, since the handle controls which character
/// stands there. But the gap is 14pt, well under the ~28pt a pointer target wants, so a control
/// there reads as debris rather than as something to click; and the gap is the negative space that
/// makes the two objects read as related in the first place, so filling it collapses the pair into
/// one crowded row. It also does not exist at all when the desktop character is off, which is the
/// default.
///
/// So: on the capsule, at the end facing the character. It has a home, it has room, and it is still
/// adjacent to the thing it is about.
///
/// Hidden until the pointer is near it. A permanently visible control on a HUD is a permanently
/// visible piece of chrome on top of whatever you are working in, to be used a handful of times.
@MainActor
final class PillHandle: NSView {
    var onOpen: (() -> Void)?
    /// True while the pointer is over the handle. The pill uses this to stay up: the HUD lives for
    /// about a second, which is not long enough to notice a control, decide to use it, and arrive.
    private(set) var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            needsDisplay = true
            onHoverChange?(isHovered)
        }
    }
    var onHoverChange: ((Bool) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Called from the controller's pointer watch rather than from a tracking area: the panel
    /// ignores mouse events except while the pointer is inside this rectangle, and a view that is
    /// unreachable most of the time never receives mouseEntered.
    func pointerMoved(inside: Bool) {
        isHovered = inside
    }

    override func mouseDown(with event: NSEvent) {
        onOpen?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered else { return }
        let inset = bounds.insetBy(dx: 3, dy: 3)
        NSColor.white.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: inset, xRadius: inset.height / 2, yRadius: inset.height / 2).fill()

        // A chevron pointing up: the panel opens upward, and an arrow that points where the thing
        // will appear is the whole of what this control has to say.
        let path = NSBezierPath()
        let c = NSPoint(x: bounds.midX, y: bounds.midY)
        let w: CGFloat = 4.5, h: CGFloat = 2.8
        path.move(to: NSPoint(x: c.x - w, y: c.y - h))
        path.line(to: NSPoint(x: c.x, y: c.y + h))
        path.line(to: NSPoint(x: c.x + w, y: c.y - h))
        path.lineWidth = 1.6
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        NSColor.white.withAlphaComponent(0.85).setStroke()
        path.stroke()
    }
}

/// The list that opens from the handle: characters, with pictures, and a way to add more.
///
/// Only characters. The settings window already holds every other switch, and a second place to
/// change the same things is two places to keep in step — and the one someone finds first is the
/// one they will believe.
struct QuickCharacterList: View {
    @ObservedObject private var store = ConfigStore.shared
    @ObservedObject private var thumbs = Live2DThumbnails.shared
    var onImport: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(CharacterCatalog.all()) { entry in
                        row(entry)
                    }
                }
                .padding(6)
            }
            .frame(width: 240, height: 280)
            Divider()
            Button(action: onImport) {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                    Text("导入角色…").font(.system(size: 12))
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func row(_ entry: CharacterCatalog.Entry) -> some View {
        let chosen = entry.id == store.config.sidekick
        return Button {
            store.config.sidekick = entry.id
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color(red: 0.13, green: 0.13, blue: 0.15))
                    thumbnail(entry)
                }
                .frame(width: 34, height: 40)

                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.name).font(.system(size: 12))
                    Text(entry.kind).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer()
                if chosen {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(chosen ? Color.accentColor.opacity(0.16) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Stills only, at this size. A 34pt cell is too small for motion to tell you anything, and the
    /// list can be twenty rows long — twenty WebGL contexts to choose a character is not a trade
    /// anybody would make knowingly.
    @ViewBuilder
    private func thumbnail(_ entry: CharacterCatalog.Entry) -> some View {
        if let model = Builtin.live2dModel(of: entry.id), let image = thumbs.image(for: model) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).padding(2)
        } else if Builtin.live2dModel(of: entry.id) != nil {
            Image(systemName: "person.crop.rectangle")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        } else {
            CharacterView(id: entry.id, levels: [], height: 34, width: 30, cropped: false)
        }
    }
}
