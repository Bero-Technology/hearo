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

/// `--import <path>` installs a kit or a Shimeji set from the command line.
///
/// The settings window has no install button yet, and a format nobody can get a character into is
/// not testable. This is the door, ahead of the doorbell.
/// `--pet` runs only the desktop pet: no hotkey, no microphone, no socket. The behaviour layer is
/// the thing under test, and testing it through a full dictation session would test everything else
/// as well.
let petOnly = CommandLine.arguments.contains("--pet")

let importPath: String? = CommandLine.arguments.firstIndex(of: "--import")
    .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }

// Top-level code is not main-actor isolated, but it does run on the main thread — assert that
// once here so the rest of the app can stay @MainActor without hops.
MainActor.assumeIsolated {
    // A second copy would register a competing global hotkey and fight over the mic. The one-shot
    // command line modes do neither — they render a window or write a folder and exit — so they are
    // allowed alongside the running app. Listing them one by one is how --import ended up blocked
    // by a guard written for a problem it does not have.
    let oneShot = previewing || petOnly || importPath != nil
    let others = oneShot ? [] : NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.bundleID)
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
    if let importPath {
        do {
            let kit = try SidekickStore.shared.install(
                from: URL(fileURLWithPath: importPath), replacing: true
            )
            print("installed: \(kit.manifest.name)  (\(kit.manifest.layers.count) 层)")
            exit(0)
        } catch {
            print("install failed: \(error.localizedDescription)")
            exit(1)
        }
    }
    if petOnly {
        let engine = DictationEngine()
        PetController.shared.attach(engine)
        // `--pet show` loops the dictation performance; bare `--pet` is the free-roaming one.
        let showing = CommandLine.arguments.contains("show")
        PetController.shared.start(mode: showing ? .performing : .roaming)
        if showing { PetController.shared.demoLoop() }
        // Same escape hatches as the preview: a borderless click-through window at floating level
        // has no close button, and something with no way out of it must not be shipped twice.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { NSApp.terminate(nil) }
        _ = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        }
        L("pet-only mode: 120s, Esc to quit")
        app.run()
        exit(0)
    }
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
