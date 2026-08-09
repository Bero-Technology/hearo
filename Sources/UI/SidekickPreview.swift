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
    private var escapeMonitor: Any?

    func show(kitNamed name: String? = nil) {
        // Deliberately the real HUD rather than a window with a picture of it: position, level,
        // transparency and scale are exactly what ships, so what you look at is what you get.
        let size = NSSize(width: 640, height: 260)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.appearance = NSAppearance(named: .vibrantDark)
        let kit = name.flatMap { wanted in SidekickStore.shared.kits.first { $0.id == wanted || $0.manifest.name == wanted } }
        if name != nil, kit == nil {
            L("no sidekick named \(name ?? "") — showing the built-in one")
        }
        panel.contentViewController = NSHostingController(rootView: PreviewContent(kit: kit))
        // Follows you into whatever space you are in, including another app's full screen. A dev
        // preview that opens on the desktop while you are working full-screen is a preview of
        // nothing — and the same flag is what the real HUD needs, so this exercises it too.
        panel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        panel.level = .screenSaver
        // Bottom centre, the same place the real HUD sits.
        if let screen = NSScreen.main {
            panel.setFrameOrigin(NSPoint(
                x: screen.frame.midX - size.width / 2,
                y: screen.visibleFrame.minY + Design.panelBottomMargin - Design.panelInset
            ))
        }
        panel.orderFrontRegardless()
        self.panel = panel

        // A borderless, click-through panel at screenSaver level has no close button, cannot be
        // clicked, and floats above everything — I shipped a thing with no way out of it. Two
        // exits, because a preview you cannot dismiss is worse than no preview.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { NSApp.terminate(nil) }
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        }
        L("preview up for 30s — press Esc to close it sooner")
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
            // Both modes at once, because the only question worth asking of this screen is which
            // of the two you want — and that is a comparison, not an inspection.
            HStack(alignment: .bottom, spacing: 64) {
                labelled("角色") {
                    // Avatar mode shows the character and nothing else: the capsule collapses
                    // while listening, exactly as PillView does.
                    Group {
                        if let kit {
                            SidekickView(kit: kit, levels: levels, height: Design.pillHeight * 2.2)
                        } else {
                            DrawnSidekick(levels: levels, height: Design.pillHeight * 2.2)
                        }
                    }
                }
                labelled("波形") {
                    pill(levels)
                }
            }
            .frame(width: 640, height: 260, alignment: .bottom)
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

    private func labelled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 8) {
            content()
            Text(title)
                .font(Design.metaFont)
                .foregroundStyle(.white.opacity(0.35))
        }
    }

    private func pill(_ levels: [CGFloat]) -> some View {
        HStack(spacing: 8) {
            Waveform(levels: levels, state: .live)
        }
        .padding(.horizontal, Design.pillPadding)
        .frame(height: Design.pillHeight)
        .background(Color.black.opacity(0.78))
        .clipShape(Capsule(style: .continuous))
        .overlay { Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.8) }
    }

}
