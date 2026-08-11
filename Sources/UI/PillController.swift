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
        // Tall enough for the character to stand above the capsule in avatar mode. The panel is
        // invisible and ignores the mouse, so the extra room costs nothing — and because the pill
        // is pinned to the bottom edge, growing the panel upward never moves it on screen.
        height: Design.pillHeight * 4 + Design.panelInset * 2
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

    /// Which screen the HUD belongs on right now.
    ///
    /// The screen the pointer is on — that is the one you are working on, which is not always the
    /// one holding the frontmost window and is definitely not always `NSScreen.main`.
    ///
    /// Exposed because the desktop character has to land on the *same* one. It used to ask
    /// `NSScreen.main` itself, and only once, when its window was created: two different questions
    /// answered at two different times, which on a second display put the character on one screen
    /// and the bar it climbs out from behind on another.
    static func hudScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    /// Where the capsule's bottom edge sits on screen.
    ///
    /// Exposed because the desktop pet climbs out from behind this line, and the alternative is a
    /// second copy of the arithmetic in another file. The first version did exactly that and put the
    /// cat's feet on the capsule's *top* edge — so it grew upwards standing on the bar instead of
    /// climbing out from under it, which is a different animation entirely.
    static func capsuleBaseline(on screen: NSScreen) -> CGFloat {
        screen.visibleFrame.minY + Design.panelBottomMargin - Design.panelInset
    }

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
        // Asked again once the window server has had time to composite. occlusionState lags: it
        // reads "hidden" for a beat after ordering front even when the window is perfectly visible,
        // so on its own it cannot tell "covered up" from "asked a moment too early". If the first
        // reading says hidden and this one says visible, the first was simply early; if both say
        // hidden, the pill really is not on screen and that is a different bug.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak panel] in
            guard let panel, panel.isVisible else { return }
            L("pill recheck: occlusion=\(panel.occlusionState.contains(.visible) ? "visible" : "hidden")")
        }
        // The HUD failing to appear looked identical to the hotkey failing to fire, and neither
        // said anything. These are the four facts that separate "never asked to show" from
        // "asked, and the window server said no": whether we ran at all, where we put it, whether
        // AppKit thinks it is up, and whether anything can actually see it.
        // The front app is the fifth. Twice now the answer has hinged on which application was on
        // screen, and twice the log could not say.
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
        guard let screen = Self.hudScreen() else { return }
        // Centred on the physical screen, not on visibleFrame: a side Dock shrinks the visible
        // area and would push the HUD visibly off-centre. Vertically we do respect
        // visibleFrame, so a bottom Dock pushes the pill up instead of hiding under it.
        let origin = NSPoint(
            x: screen.frame.midX - panelSize.width / 2,
            y: Self.capsuleBaseline(on: screen)
        )
        panel.setFrame(NSRect(origin: origin, size: panelSize), display: false)
    }
}

private struct PillContainer: View {
    @ObservedObject var engine: DictationEngine
    /// Observed so flipping the mode takes effect on a pill that is already on screen.
    @ObservedObject private var store = ConfigStore.shared
    @ObservedObject private var installed = SidekickStore.shared

    var body: some View {
        // Anchored by its left edge, not centred.
        //
        // The capsule grew symmetrically, so the moment it had something to say it expanded into
        // whatever was beside it — which is now a character, and the two overlapped. Growing
        // rightwards also happens to be the truer motion: the text arrives left to right, and a
        // stable left edge is what lets anything be placed next to the pill at all.
        ZStack(alignment: .bottomLeading) {
            if engine.phase != .idle {
                // The character and the capsule are two independent layers on purpose: the capsule
                // keeps owning information (waveform, result), the character owns personality. It
                // also means moving or resizing one never touches the other.
                VStack(spacing: 5) {
                    // Falls back to the waveform when the chosen character is not installed: the
                    // capsule collapses in avatar mode, so a missing character would leave the HUD
                    // showing nothing at all.
                    if store.config.pillStyle == .avatar,
                       CharacterView.exists(store.config.sidekick) { character }
                    PillView(engine: engine)
                }
                .transition(.asymmetric(
                    insertion: .scale(scale: 0.86, anchor: .bottom).combined(with: .opacity),
                    removal: .scale(scale: 0.94, anchor: .bottom).combined(with: .opacity)
                ))
            }
        }
        // At rest the capsule still sits exactly where it did — centred on the screen. What changed
        // is which edge stays put as it grows.
        .padding(.leading, (640 + Design.panelInset * 2) / 2 - Design.pillCollapsedWidth / 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .animation(Design.grow, value: engine.phase == .idle)
    }

    /// The chosen kit, or the built-in character. Falling back rather than showing nothing matters:
    /// switching to 角色 has to produce a character on the spot, otherwise the mode reads as broken
    /// until you have gone and found something to install — which is backwards.
    private var character: some View {
        CharacterView(id: store.config.sidekick, levels: engine.levels,
                      height: Design.pillHeight * 2.2)
    }
}
