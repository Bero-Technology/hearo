import AppKit
import SwiftUI

/// `Hearo --preview`: the HUD with a synthetic voice, no microphone and no permissions.
///
/// Tuning motion means looking at the same thing thirty times in a row. Without this, each look
/// costs a rebuild and a reinstall — and because an ad-hoc signature makes every build a new app
/// as far as TCC is concerned, also re-granting Accessibility and the microphone. This turns that
/// loop into `./build.sh && ./build/Hearo.app/Contents/MacOS/Hearo --preview`.
@MainActor
final class SidekickPreview {
    private var panel: NSPanel?

    func show(kitNamed name: String? = nil) {
        let size = NSSize(width: 420, height: 220)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Sidekick 预览"
        let kit = name.flatMap { wanted in SidekickStore.shared.kits.first { $0.id == wanted || $0.manifest.name == wanted } }
        if name != nil, kit == nil {
            L("no sidekick named \(name ?? "") — showing the built-in one")
        }
        panel.contentViewController = NSHostingController(rootView: PreviewContent(kit: kit))
        // Follows you into whatever space you are in, including another app's full screen. A dev
        // preview that opens on the desktop while you are working full-screen is a preview of
        // nothing — and the same flag is what the real HUD needs, so this exercises it too.
        panel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        panel.level = .floating
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.panel = panel
    }
}

private struct PreviewContent: View {
    let kit: Sidekick?

    /// A plausible sentence: syllables inside an overall arc, then silence. Driving the preview
    /// with noise would make the motion look better than it is — real speech has gaps, and the
    /// gaps are where a character either stays alive or turns back into a picture.
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let levels = Self.levels(at: context.date)
            VStack(spacing: 14) {
                ZStack(alignment: .bottomLeading) {
                    pill(levels)
                    // A real kit when one is installed; the drawn one is only the fallback.
                    Group {
                        if let kit {
                            SidekickView(kit: kit, levels: levels, height: 52)
                        } else {
                            DrawnSidekick(levels: levels, height: 52)
                        }
                    }
                    .offset(x: 10, y: -14)
                }
                Text(String(format: "音量 %.2f", levels.last ?? 0))
                    .font(Design.metaFont)
                    .foregroundStyle(.secondary)
            }
            // An explicit size: NSHostingController shrinks the window to the content's ideal
            // size, and a preview you have to squint at defeats the point of having one.
            .frame(width: 400, height: 210)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    /// A pure function of time, deliberately: the first version advanced a `@State` array from
    /// inside the body, SwiftUI discarded every write, and the whole preview sat frozen at zero —
    /// which looks exactly like a broken renderer rather than a broken driver.
    private static func levels(at date: Date) -> [CGFloat] {
        let now = date.timeIntervalSinceReferenceDate
        return (0..<Design.barCount).map { index in
            // Each bar is an older sample, so the row scrolls the way the real one does.
            let age = Double(Design.barCount - 1 - index) * 0.05
            return sample(at: now - age)
        }
    }

    /// Roughly four seconds of speech and a beat of silence, on a loop. Syllables inside an overall
    /// arc rather than noise: real speech has gaps, and the gaps are where a character either stays
    /// alive or turns back into a picture.
    private static func sample(at time: TimeInterval) -> CGFloat {
        let cycle = time.truncatingRemainder(dividingBy: 5.2)
        guard cycle < 4 else { return 0 }
        let p = cycle / 4
        let syllables = abs(sin(p * .pi * 9)) * abs(sin(p * .pi * 2.3))
        return CGFloat(min(1, syllables * (0.55 + 0.45 * sin(p * .pi))))
    }

    private func pill(_ levels: [CGFloat]) -> some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 52)
            Waveform(levels: levels, state: .live)
        }
        .padding(.horizontal, Design.pillPadding)
        .frame(height: Design.pillHeight)
        .background(Color.black.opacity(0.78))
        .clipShape(Capsule(style: .continuous))
        .overlay { Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.8) }
    }

}
