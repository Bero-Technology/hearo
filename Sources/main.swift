import AppKit

// Doubles as CI's smoke test: it forces every framework this binary links to load.
if CommandLine.arguments.contains("--version") {
    print("\(AppInfo.name) \(AppInfo.version)")
    exit(0)
}

// Shows the HUD driven by a synthetic voice, with no microphone, no socket and no permissions.
//
// Worth the twenty lines it costs: tuning how a character moves means looking at it many times in
// a row, and without this every look costs a rebuild, a reinstall, and — because an ad-hoc
// signature makes every build a new app to TCC — re-granting Accessibility and the microphone.
let previewing = CommandLine.arguments.contains("--preview")
/// `--preview 名字` renders that installed kit; bare `--preview` renders the built-in one.
let previewKit: String? = CommandLine.arguments.firstIndex(of: "--preview")
    .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }

// Top-level code is not main-actor isolated, but it does run on the main thread — assert that
// once here so the rest of the app can stay @MainActor without hops.
MainActor.assumeIsolated {
    // A second copy would register a competing global hotkey and fight over the mic. A preview is
    // neither, so it is allowed alongside the real one.
    let others = previewing ? [] : NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.bundleID)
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
    if previewing {
        let preview = SidekickPreview()
        preview.show(kitNamed: previewKit)
        app.run()
        exit(0)
    }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
