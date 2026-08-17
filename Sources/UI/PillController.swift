import ApplicationServices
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
    /// How the last `reposition` picked a screen, carried into the show log.
    private var screenReason = "?"
    /// Only meaningful under HEARO_FORCE_PILL_OFFSCREEN; see reposition().
    /// Under HEARO_FORCE_PILL_INVISIBLE the next N visibility checks answer "not on screen".
    ///
    /// Simulating the *symptom*, not the cause. The cause has never been reproducible on demand —
    /// it arrives hours in and then stays — and the first attempt at faking it (parking the window
    /// at -20000,-20000) taught me something useful instead: the window server still lists a window
    /// that far off-screen as on screen. "On screen" there means ordered in and not minimised, not
    /// "inside a display". Which makes the real `onscreen=false` a stronger signal than I had
    /// assumed: it means the window is not in this Space at all.
    /// Under HEARO_FORCE_PILL_INVISIBLE, *this* panel always answers "not on screen"; a rebuilt one
    /// answers honestly. Tied to the object rather than to a countdown so the test proves the thing
    /// it is meant to prove: that recovery came from replacing the panel, not from the next call
    /// happening to succeed.
    private var forcedInvisiblePanel: ObjectIdentifier?

    /// Whether the window server is actually displaying our panel.
    ///
    /// `occlusionState` was the thing being logged, and it lied: it reported `hidden` for the pill
    /// at moments when `CGWindowListCopyWindowInfo(.optionOnScreenOnly)` listed that exact window
    /// id as on screen, at the right position, visibly painting. Two rounds of this bug were spent
    /// chasing a window that was never missing — full-screen spaces, which display it was on —
    /// because the instrument said the window was gone when the truth was that the *paint* was too
    /// dark to see. An instrument that is wrong in the direction of your theory is worse than none.
    private func panelIsOnScreen(_ panel: NSPanel) -> Bool {
        if forcedInvisiblePanel == ObjectIdentifier(panel) { return false }
        return Self.onScreenPerWindowServer(panel)
    }

    private static func onScreenPerWindowServer(_ panel: NSPanel) -> Bool {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return false }
        let number = Int(panel.windowNumber)
        return list.contains { ($0[kCGWindowNumber as String] as? Int) == number }
    }

    private let panelSize = NSSize(
        width: 640 + Design.panelInset * 2,
        // Tall enough for the character to stand above the capsule in avatar mode. The panel is
        // invisible and ignores the mouse, so the extra room costs nothing — and because the pill
        // is pinned to the bottom edge, growing the panel upward never moves it on screen.
        height: Design.pillHeight * 4 + Design.panelInset * 2
    )

    /// Both space flags, deliberately — and this is the second time they have been needed.
    ///
    /// `.canJoinAllSpaces` alone is enough while the app is an accessory. It stops being enough the
    /// moment the Dock icon setting turns it into a regular app: the panel keeps existing at the
    /// right size in the right place, is simply never on screen, and dictation carries on working
    /// perfectly behind it. The only symptom is "the waveform doesn't show". This app switches
    /// activation policy at runtime, so it needs the flag that covers both.
    ///
    /// It was removed once, on the strength of an A/B inside a real full-screen space where the
    /// build without the flag also put the panel on screen. That test was run with the app as an
    /// accessory — the case where both builds work — so it never touched the variable the whole
    /// diagnosis was about. **A/B the fix, but control the condition it was written for**, or the
    /// experiment proves the thing you were not asking. The bug came back with the Dock icon on:
    /// sixteen consecutive `occlusion=hidden` readings, dictation inserting text the whole time.
    ///
    /// Re-asserted on every show, not just at build time: the panel is built before `applyDockIcon`
    /// runs, and behaviour that depends on which of two unrelated settings landed first is
    /// behaviour that works until the day it doesn't.
    private static let followsYouEverywhere: NSWindow.CollectionBehavior =
        [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]

    /// Which screen the HUD belongs on right now.
    ///
    /// The screen holding the window you are typing into, because that is where the words are
    /// about to appear. This used to ask where the *pointer* was, which is a reasonable answer for
    /// most HUDs and the wrong one for this one: dictation is the interaction where you do not
    /// touch the mouse. The pointer sits wherever you last left it — on the other monitor, an hour
    /// ago — while you talk into a window over here. On a two-screen desk the bar simply appeared
    /// somewhere you were not looking, which is indistinguishable from not appearing at all.
    ///
    /// Exposed because the desktop character has to land on the *same* one. It used to ask
    /// `NSScreen.main` itself, and only once, when its window was created: two different questions
    /// answered at two different times, which on a second display put the character on one screen
    /// and the bar it climbs out from behind on another.
    static func hudScreen() -> NSScreen? { decideScreen().screen }

    /// The screen and *how it was decided*, because those are two different things when it goes
    /// wrong. Landing on the wrong display and falling back because Accessibility said nothing
    /// look identical from the outside — one is a bad answer, the other is no answer.
    static func decideScreen() -> (screen: NSScreen?, why: String) {
        if let screen = focusedWindowScreen() { return (screen, "focus") }
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) {
            return (screen, "pointer")
        }
        return (NSScreen.main ?? NSScreen.screens.first, "main")
    }

    /// The screen holding the frontmost app's focused window, or nil if it cannot be established.
    ///
    /// Nil rather than a guess, so the caller can fall back to the pointer: there are real cases
    /// with no answer here — our own settings window is frontmost, the app is not scriptable over
    /// Accessibility, nothing is focused.
    private static func focusedWindowScreen() -> NSScreen? {
        guard let centre = focusedWindowCentre() else { return nil }
        return NSScreen.screens.first { NSMouseInRect(centre, $0.frame, false) }
    }

    /// The middle of the focused window, in screen coordinates. Split out so `--screen-test` can
    /// print it: "Accessibility told us nothing" and "Accessibility told us the wrong thing" are
    /// the two answers here, they need different fixes, and from the outside they look the same.
    static func focusedWindowCentre() -> CGPoint? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        // Some apps — Electron ones especially — keep their tree switched off until something asks
        // for it. Without this they answer every query with nothing, which reads exactly like an
        // app we have no permission for.
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        // Short, and set before anything is asked. This runs on the main thread on the path that
        // puts the pill on screen; an app that is busy or wedged must not be able to hold up the
        // HUD, and a late bar is worse than a bar on the wrong screen.
        AXUIElementSetMessagingTimeout(axApp, 0.1)

        guard let window = copyElement(axApp, kAXFocusedWindowAttribute)
                ?? copyElement(axApp, kAXMainWindowAttribute),
              let origin = copyPoint(window, kAXPositionAttribute),
              let size = copySize(window, kAXSizeAttribute),
              size.width > 0, size.height > 0,
              // Accessibility measures from the top-left of the primary display with y going down;
              // NSScreen measures from the bottom-left with y going up. Without the flip every
              // window on a display sitting *below* the primary one lands on the wrong screen —
              // and a laptop under an external monitor is the common desk.
              let primary = NSScreen.screens.first else { return nil }
        return CGPoint(x: origin.x + size.width / 2,
                       y: primary.frame.maxY - (origin.y + size.height / 2))
    }

    private static func copyElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value as CFTypeRef) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func copyPoint(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value as CFTypeRef) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(value as! AXValue, .cgPoint, &point) else { return nil }
        return point
    }

    private static func copySize(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value as CFTypeRef) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
        return size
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

    /// Kept so the panel can be thrown away and built again. See `repairIfInvisible`.
    private weak var engine: DictationEngine?

    func attach(_ engine: DictationEngine) {
        self.engine = engine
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
        if ProcessInfo.processInfo.environment["HEARO_FORCE_PILL_INVISIBLE"] == "1",
           forcedInvisiblePanel == nil {
            forcedInvisiblePanel = ObjectIdentifier(panel)
        }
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            L("pill recheck: occlusion=\(panel.occlusionState.contains(.visible) ? "visible" : "hidden") onscreen=\(self.panelIsOnScreen(panel))")
            self.repairIfInvisible()
        }
        // The HUD failing to appear looked identical to the hotkey failing to fire, and neither
        // said anything. These are the four facts that separate "never asked to show" from
        // "asked, and the window server said no": whether we ran at all, where we put it, whether
        // AppKit thinks it is up, and whether anything can actually see it.
        // The front app is the fifth. Twice now the answer has hinged on which application was on
        // screen, and twice the log could not say.
        // The activation policy is the sixth, and it is the one that cost the most: whether the
        // panel can enter another app's full-screen space depends on it, and for two rounds of
        // this bug nothing recorded which of the two the app was in at the time.
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        L("pill show: frame=\(panel.frame) visible=\(panel.isVisible) occlusion=\(panel.occlusionState.contains(.visible) ? "visible" : "hidden") onscreen=\(self.panelIsOnScreen(panel)) level=\(panel.level.rawValue) front=\(front) screen=\(screenReason) policy=\(NSApp.activationPolicy() == .regular ? "regular" : "accessory")")
    }

    /// Put the pill back on screen when the window server says it is not there.
    ///
    /// Two root causes for "the waveform is missing" have been found and fixed, and a third one is
    /// still out there. What the log says about it is the useful part: once it starts, **it never
    /// stops for the life of the process**. On 2026-08-17 the pill came up fine until 21:00 and then
    /// failed 97 times in a row over three hours — same frame, same screen, same frontmost app as
    /// the successes, and no event of ours in between. Per-invocation state cannot do that. An
    /// object that has gone bad can.
    ///
    /// That is the same shape as the microphone dying after a sleep, where rebuilding the tap on the
    /// same `AVAudioEngine` changed nothing and only a new engine helped. So this does what worked
    /// there: escalate, and say at which rung it recovered.
    ///
    ///   1. re-assert the flags and order it in again — cheap, fixes a window that merely lost its
    ///      place in the current space
    ///   2. throw the panel away and build a new one — the rung that the audio bug needed
    ///   3. give up for this session and say so, rather than loop
    ///
    /// This is deliberately a repair rather than a diagnosis. Two rounds of this bug were spent
    /// fixing causes that turned out not to be the cause; the user does not need the third theory,
    /// they need the bar to be on screen.
    private func repairIfInvisible(attempt: Int = 0) {
        guard let panel, panel.isVisible else { return }
        guard !panelIsOnScreen(panel) else {
            if attempt > 0 { L("pill repaired at step \(attempt)") }
            return
        }
        switch attempt {
        case 0:
            L("pill is not on screen — re-ordering it in")
            panel.collectionBehavior = Self.followsYouEverywhere
            panel.level = .screenSaver
            panel.orderOut(nil)
            panel.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.repairIfInvisible(attempt: 1)
            }
        case 1:
            L("still not on screen — rebuilding the panel")
            rebuildPanel()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.repairIfInvisible(attempt: 2)
            }
        default:
            L("pill still not on screen after a rebuild — out of ideas for this session")
        }
    }

    /// A brand new panel and hosting view, replacing whatever the old one had become.
    private func rebuildPanel() {
        guard let engine else { return }
        panel?.orderOut(nil)
        panel = nil
        build(for: engine)
        guard let panel else { return }
        reposition(panel)
        panel.collectionBehavior = Self.followsYouEverywhere
        panel.level = .screenSaver
        panel.orderFrontRegardless()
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
        let (chosen, why) = Self.decideScreen()
        guard let screen = chosen else { return }
        screenReason = why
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
