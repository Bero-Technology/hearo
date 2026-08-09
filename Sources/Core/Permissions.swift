import AVFoundation
import AppKit
import Combine

/// A live view of the two permissions the app depends on.
///
/// Both the settings and the welcome window are kept alive between openings
/// (`isReleasedWhenClosed = false`), so a `@State` snapshot taken when the view was first built
/// never updates: you grant Accessibility, come back, and the row still says 未授权 — which reads
/// as "granting it did nothing", the single most confusing thing this app can tell you.
///
/// Polling is confined to the stretches where the app is frontmost. A menu-bar accessory is
/// almost never frontmost, and while it is, one TCC cache hit per second costs nothing.
@MainActor
final class Permissions: ObservableObject {
    static let shared = Permissions()

    @Published private(set) var accessibility = AXIsProcessTrusted()
    @Published private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized

    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    private init() {}

    /// Called once at launch. Kept out of `init` so the notification closures can capture a
    /// fully-initialised singleton.
    func startWatching() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { _ in MainActor.assumeIsolated { Permissions.shared.resume() } },
            center.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
            ) { _ in MainActor.assumeIsolated { Permissions.shared.pause() } },
        ]
        if NSApp.isActive { resume() }
    }

    /// Re-read now. Safe to call from anywhere that just did something which might have changed
    /// the answer.
    func refresh() {
        let trusted = AXIsProcessTrusted()
        if trusted != accessibility { accessibility = trusted }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        if mic != microphone { microphone = mic }
    }

    private func resume() {
        refresh()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { _ in
            MainActor.assumeIsolated { Permissions.shared.refresh() }
        }
        // .common so the poll keeps running while a menu is open or a window is being dragged.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func pause() {
        timer?.invalidate()
        timer = nil
    }
}
