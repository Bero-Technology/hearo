import AppKit
import SwiftUI

/// A window for choosing a character by looking at it.
///
/// The setting was a dropdown of names. Names are exactly the wrong affordance here: "Natori" and
/// "Rice" tell you nothing about which one you want on your desk, and the only way to find out was
/// to pick one, close the window, dictate, and look. Six times.
///
/// One live preview rather than a grid of thumbnails, deliberately. A Live2D character is a running
/// WebGL context; seven of them side by side is seven contexts to keep alive for a window that is
/// open for twenty seconds. And a still thumbnail would misrepresent the thing being chosen —
/// whether a character is *pleasant to have around* is a question about how it moves.
@MainActor
final class CharacterPicker: NSObject, NSWindowDelegate {
    static let shared = CharacterPicker()

    private var window: NSWindow?

    private override init() { super.init() }

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 460),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "选一个角色"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: CharacterPickerView())
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }

    func windowWillClose(_ notification: Notification) {
        // Dropped rather than hidden: the preview holds a WebGL context, and a picker nobody has
        // open should not still be rendering a character into an off-screen buffer.
        window = nil
    }
}

private struct CharacterPickerView: View {
    @ObservedObject private var store = ConfigStore.shared
    @ObservedObject private var installed = SidekickStore.shared
    @State private var previewing: String = ConfigStore.shared.config.sidekick

    var body: some View {
        HStack(spacing: 0) {
            list
            Divider()
            preview
        }
        .frame(minWidth: 700, minHeight: 460)
    }

    private var entries: [CharacterCatalog.Entry] { CharacterCatalog.all() }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(entries) { entry in
                        row(entry)
                    }
                }
                .padding(8)
            }
            Divider()
            if !Live2DView.isAvailable {
                // Said here rather than left as an empty list. "There are no Live2D characters" and
                // "you have not downloaded them yet" look identical from the outside.
                Text("跑一次 ./Tools/fetch-live2d.sh 可以装上 Live2D 角色")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(10)
            }
        }
        .frame(width: 230)
    }

    private func row(_ entry: CharacterCatalog.Entry) -> some View {
        let isPreviewing = entry.id == previewing
        let isChosen = entry.id == store.config.sidekick
        return Button {
            previewing = entry.id
        } label: {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.name).font(.system(size: 13))
                    Text(entry.kind).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer()
                if isChosen {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.tint)
                        .help("正在使用")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isPreviewing ? Color.primary.opacity(0.09) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var preview: some View {
        VStack(spacing: 12) {
            // A dark backdrop, because that is what the character sits on in the HUD. A white one
            // flatters light art and hides the edges on dark art, which is the wrong way round for
            // a decision being made here.
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(red: 0.13, green: 0.13, blue: 0.15))
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    CharacterView(
                        id: previewing,
                        levels: Self.levels(at: context.date),
                        height: 300, width: 240, cropped: false
                    )
                    .id(previewing)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                Text(previewing == store.config.sidekick ? "正在使用这个" : " ")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("用这个") { store.config.sidekick = previewing }
                    .keyboardShortcut(.defaultAction)
                    .disabled(previewing == store.config.sidekick)
            }
        }
        .padding(14)
    }

    /// The same synthetic sentence the HUD preview uses: syllables inside an arc, then silence.
    /// A pure function of time, because mutating state from inside a `TimelineView` body is
    /// discarded and the character sits frozen at zero — which looks like a broken renderer.
    private static func levels(at date: Date) -> [CGFloat] {
        let now = date.timeIntervalSinceReferenceDate
        return (0..<Design.barCount).map { index in
            let age = Double(Design.barCount - 1 - index) * 0.05
            return sample(at: now - age)
        }
    }

    private static func sample(at time: TimeInterval) -> CGFloat {
        let cycle = time.truncatingRemainder(dividingBy: 5.2)
        guard cycle < 4 else { return 0 }
        let p = cycle / 4
        let syllables = abs(sin(p * .pi * 9)) * abs(sin(p * .pi * 2.3))
        return CGFloat(min(1, syllables * (0.55 + 0.45 * sin(p * .pi))))
    }
}
