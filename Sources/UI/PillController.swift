import AppKit
import Combine
import SwiftUI

/// Hosts the pill in a borderless, non-activating panel.
///
/// The panel is a fixed size that is deliberately larger than the pill: the capsule grows and
/// shrinks *inside* it, so SwiftUI owns every animation and the window frame never moves.
/// That is what keeps the growth buttery instead of stair-stepping through NSWindow resizes.
/// It also ignores mouse events entirely, so a HUD sitting over your editor can never
/// swallow a click or steal focus.
@MainActor
final class PillController {
    static let shared = PillController()

    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private var phaseSubscription: AnyCancellable?

    private let panelSize = NSSize(
        width: 640 + Design.panelInset * 2,
        height: Design.pillHeight + Design.panelInset * 2
    )

    /// `.fullScreenAuxiliary` is for auxiliary windows of *your own* full-screen window; riding
    /// along into whatever space the user is in is what `.canJoinAllSpaces` says, and an A/B
    /// against the previous build inside a real full-screen space showed it is already enough —
    /// both builds put the panel on screen there. Adding the second flag was me fixing a cause I
    /// had not established.
    ///
    /// Re-asserted on every show all the same: the panel is built before `applyDockIcon` flips the
    /// app between .accessory and .regular, and behaviour that depends on which of two unrelated
    /// settings landed first is behaviour that works until the day it doesn't.
    private static let followsYouEverywhere: NSWindow.CollectionBehavior =
        [.canJoinAllSpaces, .ignoresCycle, .stationary]

    private init() {}

    func attach(_ engine: DictationEngine) {
        build(for: engine)
        phaseSubscription = engine.$phase
            .removeDuplicates()
            .sink { [weak self] phase in
                if phase == .idle { self?.scheduleHide() } else { self?.show() }
            }
    }

    private func build(for engine: DictationEngine) {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        // Above the level a full-screen app's own window occupies. `.statusBar` is enough to
        // float over ordinary windows but not reliably over another app in full screen — and
        // "the HUD vanishes exactly when the app fills the screen" is the worst time to lose it.
        panel.level = .screenSaver
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false // drawn in SwiftUI so it follows the capsule, not the window
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = Self.followsYouEverywhere
        // The HUD is a dark object regardless of the user's theme.
        panel.appearance = NSAppearance(named: .vibrantDark)

        let host = NSHostingView(rootView: PillContainer(engine: engine))
        host.frame = NSRect(origin: .zero, size: panelSize)
        panel.contentView = host
        self.panel = panel
    }

    private func show() {
        hideWork?.cancel()
        hideWork = nil
        guard let panel else { return }
        reposition(panel)
        // Unconditionally, *not* `if !panel.isVisible`. A panel ordered front on the desktop stays
        // `isVisible == true` after the user switches into another app's full-screen space, so the
        // guard skipped the one call that would have brought it along — the HUD was simply left
        // behind on the space it was created in.
        // Re-asserted on every show, not just at build time. Turning the Dock icon on flips the
        // app from .accessory to .regular, and the panel was created before that happened — a HUD
        // whose behaviour depends on the order two unrelated settings were applied in is a HUD
        // that works until the day it doesn't.
        panel.collectionBehavior = Self.followsYouEverywhere
        panel.level = .screenSaver
        panel.orderFrontRegardless()
        // Asked again once the window server has had time to composite. If the first reading says
        // hidden and this one says visible, the first was simply early; if both say hidden, the
        // pill really is not on screen and that is a different bug.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak panel] in
            guard let panel, panel.isVisible else { return }
            L("pill recheck: occlusion=\(panel.occlusionState.contains(.visible) ? "visible" : "hidden")")
        }
        // The HUD failing to appear looked identical to the hotkey failing to fire, and neither
        // said anything. These are the four facts that separate "never asked to show" from
        // "asked, and the window server said no": whether we ran at all, where we put it, whether
        // AppKit thinks it is up, and whether anything can actually see it.
        // occlusionState lags: it reads "hidden" for a beat after ordering front even when the
        // window is perfectly visible, so on its own it cannot tell "covered up" from "asked a
        // moment too early". The front app is what is missing — twice now the answer has hinged on
        // which application was on screen, and twice the log could not say.
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        L("pill show: frame=\(panel.frame) visible=\(panel.isVisible) occlusion=\(panel.occlusionState.contains(.visible) ? "visible" : "hidden") level=\(panel.level.rawValue) front=\(front)")
    }

    /// Keep the window around briefly so SwiftUI can play the removal transition.
    private func scheduleHide() {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.panel?.orderOut(nil) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    /// Bottom-centre of whichever screen the pointer is on — that is the screen you are
    /// working on, which is not always the one holding the frontmost window.
    private func reposition(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen else { return }
        // Centred on the physical screen, not on visibleFrame: a side Dock shrinks the visible
        // area and would push the HUD visibly off-centre. Vertically we do respect
        // visibleFrame, so a bottom Dock pushes the pill up instead of hiding under it.
        let origin = NSPoint(
            x: screen.frame.midX - panelSize.width / 2,
            y: screen.visibleFrame.minY + Design.panelBottomMargin - Design.panelInset
        )
        panel.setFrame(NSRect(origin: origin, size: panelSize), display: false)
    }
}

private struct PillContainer: View {
    @ObservedObject var engine: DictationEngine

    var body: some View {
        ZStack {
            if engine.phase != .idle {
                PillView(engine: engine)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.86, anchor: .bottom).combined(with: .opacity),
                        removal: .scale(scale: 0.94, anchor: .bottom).combined(with: .opacity)
                    ))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Design.grow, value: engine.phase == .idle)
    }
}
