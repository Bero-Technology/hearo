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
    private var handle: PillHandle?
    private var hoverMonitor: Any?
    private var popover: NSPopover?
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

        // At the capsule's left end, the side facing the character. Sized to a real pointer target
        // rather than to the space available.
        let size: CGFloat = 26
        let handle = PillHandle(frame: NSRect(
            x: panelSize.width / 2 - Design.pillCollapsedWidth / 2 - size + 4,
            y: Design.panelInset + (Design.pillHeight - size) / 2,
            width: size, height: size
        ))
        handle.onOpen = { [weak self] in self?.openCharacterList() }
        handle.onHoverChange = { [weak self] hovering in
            // Hovering keeps the HUD up. It lives for about a second after a dictation, which is not
            // long enough to notice a control, decide to use it, and get there.
            if hovering { self?.hideWork?.cancel() } else { self?.scheduleHide() }
        }
        host.addSubview(handle)
        self.handle = handle
        watchPointer()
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
        // The HUD failing to appear looked identical to the hotkey failing to fire, and neither
        // said anything. These are the four facts that separate "never asked to show" from
        // "asked, and the window server said no": whether we ran at all, where we put it, whether
        // AppKit thinks it is up, and whether anything can actually see it.
        L("pill show: frame=\(panel.frame) visible=\(panel.isVisible) occlusion=\(panel.occlusionState.contains(.visible) ? "visible" : "hidden") level=\(panel.level.rawValue)")
    }

    /// Let the pointer reach the handle, and nothing else.
    ///
    /// The panel is click-through by default and must stay that way: it floats over whatever you are
    /// typing into, and a HUD that swallows clicks is worse than no HUD. So mouse events are enabled
    /// only while the pointer is inside the handle's own 26pt square — the same trick the desktop
    /// character uses, for the same reason.
    private func watchPointer() {
        guard hoverMonitor == nil else { return }
        hoverMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHandleReach() }
        }
    }

    private func updateHandleReach() {
        guard let panel, let handle, panel.isVisible else { return }
        let spot = NSPoint(x: panel.frame.minX + handle.frame.midX,
                           y: panel.frame.minY + handle.frame.midY)
        let inside = abs(NSEvent.mouseLocation.x - spot.x) <= handle.frame.width / 2 + 6
            && abs(NSEvent.mouseLocation.y - spot.y) <= handle.frame.height / 2 + 6
        // Never taken away while the list is open, or the popover loses its anchor mid-click.
        panel.ignoresMouseEvents = !(inside || popover?.isShown == true)
        handle.pointerMoved(inside: inside)
    }

    private func openCharacterList() {
        guard let handle else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(
            rootView: QuickCharacterList(onImport: { [weak self] in
                self?.popover?.performClose(nil)
                CharacterPicker.shared.show()
            })
        )
        popover.show(relativeTo: handle.bounds, of: handle, preferredEdge: .maxY)
        self.popover = popover
    }

    /// Keep the window around briefly so SwiftUI can play the removal transition.
    private func scheduleHide() {
        // Not while somebody is using it. Pulling the window out from under an open list is the one
        // way this control can be actively hostile.
        guard handle?.isHovered != true, popover?.isShown != true else { return }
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
                    if store.config.pillStyle == .avatar { character }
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
