import AppKit

// Top-level code is not main-actor isolated, but it does run on the main thread — assert that
// once here so the rest of the app can stay @MainActor without hops.
MainActor.assumeIsolated {
    // A second copy would register a competing global hotkey and fight over the mic.
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.bundleID)
        .filter { $0 != NSRunningApplication.current }
    if let existing = others.first {
        L("already running (pid \(existing.processIdentifier)) — exiting")
        existing.activate()
        exit(0)
    }

    // Menu-bar only: no dock icon, no main window, nothing to steal focus from the app you
    // are dictating into.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
