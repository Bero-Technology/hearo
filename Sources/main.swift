import AppKit
import SwiftUI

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
/// `--pick` opens the character picker on its own — the window is otherwise only reachable through
/// a menu, which makes it the one piece of UI that cannot be looked at while building it.
let picking = CommandLine.arguments.contains("--pick")
/// `--store` opens the official download list on its own, so it can be looked at while it is built.
let showingStore = CommandLine.arguments.contains("--store")
/// `--switch-test` cycles the character in-process, the way the picker does.
///
/// Editing config.json from a shell does not exercise this at all: the app holds its own copy in
/// memory and does not watch the file, so an external edit changes nothing and proves nothing. The
/// first attempt to verify character switching did exactly that and reported success from a code
/// path it had never run.
let switchTest = CommandLine.arguments.contains("--switch-test")
/// `--download <id>` fetches one official sample through the app's own path, so the whole chain —
/// catalogue, archive, unpack, install — is exercised rather than described.
let downloadID: String? = CommandLine.arguments.firstIndex(of: "--download")
    .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }
/// `--palette` prints the colour sampled from every installed character and exits. A sampler that
/// quietly returns grey looks exactly like one that is switched off, and neither is visible from
/// the outside without this.
let palette = CommandLine.arguments.contains("--palette")
/// `--screen-test` prints which display the HUD would land on *right now*, and why.
///
/// Run from a terminal, the frontmost app is whatever you actually have in front — so this asks
/// the real question against the real desktop. Trying to verify this by signalling the running app
/// does not work: the signal arrives while Hearo itself is frontmost, the focused-window path is
/// skipped by design, and the answer always comes back "pointer" from a code path the fix does not
/// touch. Two invalid runs went that way before this flag existed.
let screenTest = CommandLine.arguments.contains("--screen-test")
/// `--mic-test` opens the microphone, then throws the audio queue away and opens it again.
///
/// The second half is the point. Replacing the queue is the last step of the recovery ladder in
/// AudioCapture, and it only ever runs after a machine has slept — which is not a state a test can
/// arrange. Without this, the code that has to work on the worst morning of the year would first
/// run on the worst morning of the year.
let micTest = CommandLine.arguments.contains("--mic-test")

/// A synthetic speech envelope for the Live2D spike: syllables inside an arc, then silence.
@MainActor
final class SpikeVoice: ObservableObject {
    @Published var level: CGFloat = 0
    private var clock: Double = 0
    init() {
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.clock += 1.0 / 30
                let cycle = self.clock.truncatingRemainder(dividingBy: 5.2)
                self.level = cycle < 4
                    ? CGFloat(min(1, abs(sin(cycle * 7)) * abs(sin(cycle * 1.6)) * 1.4))
                    : 0
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }
}

private struct SpikeLive2D: View {
    let model: String
    @ObservedObject var voice: SpikeVoice
    var body: some View { Live2DView(model: model, level: voice.level) }
}

/// `--live2d <model>` renders one Cubism character on its own, so the runtime can be judged
/// without a microphone, a socket or a permission grant.
let live2dPath: String? = CommandLine.arguments.firstIndex(of: "--live2d")
    .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }

let importPath: String? = CommandLine.arguments.firstIndex(of: "--import")
    .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }

// Top-level code is not main-actor isolated, but it does run on the main thread — assert that
// once here so the rest of the app can stay @MainActor without hops.
MainActor.assumeIsolated {
    // A second copy would register a competing global hotkey and fight over the mic. The one-shot
    // command line modes do neither — they render a window or write a folder and exit — so they are
    // allowed alongside the running app. Listing them one by one is how --import ended up blocked
    // by a guard written for a problem it does not have.
    let oneShot = previewing || petOnly || picking || showingStore || palette || switchTest || screenTest || micTest || downloadID != nil || live2dPath != nil || importPath != nil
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
            // The same door the picker's 导入角色… button uses. A CLI path that goes somewhere else
            // tests something other than the thing people will actually run.
            let id = try CharacterImport.install(from: URL(fileURLWithPath: importPath))
            print("installed: \(id)")
            exit(0)
        } catch {
            print("install failed: \(error.localizedDescription)")
            exit(1)
        }
    }
    if let live2dPath {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 560),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        // A constant `level` is pushed once and never again, because SwiftUI only calls
        // updateNSView when something changed — and that one push lands before the page has defined
        // its receiver, so it is swallowed. Driving it proves the whole chain instead of the first
        // frame of it.
        let voice = SpikeVoice()
        let host = NSHostingView(rootView: SpikeLive2D(model: live2dPath, voice: voice))
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 560)
        panel.contentView = host
        if let screen = NSScreen.main {
            panel.setFrameOrigin(NSPoint(x: screen.frame.midX - 210,
                                         y: screen.visibleFrame.minY + 40))
        }
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { NSApp.terminate(nil) }
        _ = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        }
        L("live2d spike: 90s, Esc to quit")
        app.run()
        exit(0)
    }
    if micTest {
        let capture = AudioCapture()
        var bytes = 0
        capture.onPCM = { bytes += $0.count }
        func listen(_ label: String) -> Bool {
            bytes = 0
            do { try capture.start() } catch {
                print("  \(label)：start 失败 — \(error.localizedDescription)")
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(1.2))
            capture.stop()
            // Bytes are not sound. A process without the microphone grant is handed silence, not
            // an error, so counting bytes passes on a dead microphone — which is exactly what this
            // test did the first time it was written.
            let peak = capture.sessionPeak
            // And sound is not all of the sound. 16 kHz s16le is 32,000 bytes a second; the
            // AirPods Max sessions on 2026-10-24 delivered a quarter of that with a healthy peak,
            // and Soniox made what it could of the fragments. The first ~85ms of a start is
            // latency, not loss, hence 75%.
            let realtime = Double(bytes) >= 1.2 * 32_000 * 0.75
            let ok = bytes > 0 && peak >= 0.001 && realtime
            print(String(format: "  %@：%d 字节（实时应约 38400），峰值 %.4f  →  %@", label, bytes, peak,
                         bytes == 0 ? "一个字节都没收到"
                                    : (peak < 0.001 ? "全是静音（多半是没有麦克风权限）"
                                                    : (realtime ? "有声音" : "有声音，但音频丢了一大截"))))
            return ok
        }
        print("麦克风权限：\(capture.hasPermission ? "有" : "没有")")
        capture.prewarm()
        let first = listen("正常开一次")
        // The recovery path, run on purpose rather than waited for.
        capture.replaceQueue()
        let second = listen("换掉 queue 之后再开")
        print(first && second ? "两次都拿到音频" : "有一次没拿到 —— 恢复这条路是坏的")
        exit(first && second ? 0 : 1)
    }
    if screenTest {
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        let (screen, why) = PillController.decideScreen()
        print("前台 App：\(front)")
        print("辅助功能权限：\(AXIsProcessTrusted() ? "有" : "没有")")
        if let centre = PillController.focusedWindowCentre() {
            print("焦点窗口中心：\(centre)")
        } else {
            print("焦点窗口：问不到（AX 没给出窗口或位置）")
        }
        print("鼠标：\(NSEvent.mouseLocation)")
        for s in NSScreen.screens {
            let mark = s == screen ? "→" : " "
            print("\(mark) 屏幕 frame=\(s.frame) visibleFrame=\(s.visibleFrame)")
        }
        print("选中依据：\(why)")
        if let screen {
            print("胶囊基线 y=\(PillController.capsuleBaseline(on: screen))")
            print("浮窗 x=\(screen.frame.midX - (640 + Design.panelInset * 2) / 2)")
        }
        exit(0)
    }
    if palette {
        // Sets up whatever is missing, then prints the whole table. Running it twice is harmless
        // and fast — the second run has nothing to do.
        let summary = CharacterPalette.prepareAll()
        print("新设置 \(summary.done) 个，已有 \(summary.skipped) 个，\(summary.pending) 个在等缩略图")
        for entry in CharacterCatalog.all() {
            let name = "\(entry.name)（\(entry.kind)）"
            if let g = CharacterPalette.gradient(for: entry.id) {
                func hex(_ c: Color) -> String {
                    let ns = NSColor(c).usingColorSpace(.sRGB) ?? .white
                    return String(format: "#%02X%02X%02X", Int(ns.redComponent * 255),
                                  Int(ns.greenComponent * 255), Int(ns.blueComponent * 255))
                }
                print("  \(name.padding(toLength: 26, withPad: " ", startingAt: 0)) \(hex(g.0)) → \(hex(g.1))")
            } else {
                print("  \(name.padding(toLength: 26, withPad: " ", startingAt: 0)) 没有可用的颜色，沿用 App 自己的")
            }
        }
        exit(0)
    }
    if showingStore {
        app.setActivationPolicy(.regular)
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "Live2D"
        panel.contentViewController = NSHostingController(rootView: Live2DStoreView(onClose: { NSApp.terminate(nil) }))
        panel.center(); panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        app.run()
        exit(0)
    }
    if picking {
        app.setActivationPolicy(.regular)
        CharacterPicker.shared.show()
        app.run()
        exit(0)
    }
    if let downloadID {
        Task { @MainActor in
            do {
                let list = try await Live2DCatalog.fetch()
                print("清单里 \(list.count) 个")
                guard let entry = list.first(where: { $0.id == downloadID }) else {
                    print("没有叫 \(downloadID) 的"); exit(1)
                }
                let id = try await CharacterImport.download(entry)
                print("装好了：\(id)")
                print("现在的模型：\(Live2DView.installedModels().joined(separator: ", "))")
                exit(0)
            } catch {
                print("失败：\(error.localizedDescription)"); exit(1)
            }
        }
        app.run()
        exit(0)
    }
    if switchTest {
        // Touched so its subscription exists: it is created lazily by the first Waveform, and this
        // mode has no waveform. Without this the test proves nothing about the palette.
        _ = PaletteStore.shared
        let engine = DictationEngine()
        PetController.shared.attach(engine)
        PetController.shared.start(mode: .performing)
        PetController.shared.demoLoop()
        let models = Live2DView.installedModels().prefix(3).map { Builtin.live2dPrefix + $0 }
        var index = 0
        let timer = Timer(timeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard !models.isEmpty else { return }
                let next = models[index % models.count]
                index += 1
                L("switch-test: -> \(next)")
                ConfigStore.shared.config.sidekick = next
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        DispatchQueue.main.asyncAfter(deadline: .now() + 22) { NSApp.terminate(nil) }
        app.run()
        exit(0)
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
