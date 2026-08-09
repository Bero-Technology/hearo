import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let engine = DictationEngine()
    private var statusItem: NSStatusItem?
    private var historyWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var welcomeWindow: NSWindow?
    private var vocabularyWindow: NSWindow?
    private var subscriptions: Set<AnyCancellable> = []
    private var signalSources: [DispatchSourceSignal] = []

    // Hotkey press bookkeeping: a short press means "hands-free", a long press is push-to-talk.
    private var pressedAt: Date?
    private var pressConsumedByStop = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSSetUncaughtExceptionHandler { exception in
            L("UNCAUGHT: \(exception.name.rawValue) \(exception.reason ?? "")")
        }

        // First, before anything that could conceivably block: an un-handled SIGUSR1 has the
        // default disposition, which is to kill the process. Installing these last meant a
        // scripted toggle arriving during a slow startup terminated the app instead.
        installSignalHooks()

        engine.prepare()
        PillController.shared.attach(engine)
        buildStatusItem()

        HotkeyManager.shared.onPress = { [weak self] in self?.hotkeyPressed() }
        HotkeyManager.shared.onRelease = { [weak self] in self?.hotkeyReleased() }
        HotkeyManager.shared.register(ConfigStore.shared.config.hotkey)

        engine.$phase
            .removeDuplicates()
            .sink { [weak self] phase in self?.updateStatusIcon(for: phase) }
            .store(in: &subscriptions)

        NotificationCenter.default.publisher(for: .hearoOpenSettings)
            .sink { [weak self] _ in self?.openSettings() }
            .store(in: &subscriptions)

        NotificationCenter.default.publisher(for: .hearoOpenVocabulary)
            .sink { [weak self] _ in self?.openVocabulary() }
            .store(in: &subscriptions)

        // A transcript that could not be inserted is a dead end unless someone says why.
        NotificationCenter.default.publisher(for: .hearoAccessibilityBlocked)
            .sink { [weak self] _ in self?.openSettings() }
            .store(in: &subscriptions)

        LoginItem.set(enabled: ConfigStore.shared.config.launchAtLogin)
        Permissions.shared.startWatching()

        if ConfigStore.shared.config.autoInsert {
            TextInjector.promptForTrustIfNeeded()
        }

        // Wait for the keychain to actually answer before deciding this is a first run,
        // otherwise onboarding flashes up in front of people who are already set up.
        ConfigStore.shared.$credentialReady
            .filter { $0 }
            .first()
            .sink { _ in
                if !ConfigStore.shared.isConfigured { self.openWelcome() }
            }
            .store(in: &subscriptions)
        L("\(AppInfo.name) \(AppInfo.version) ready · hotkey \(ConfigStore.shared.config.hotkey.display)")
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotkeyManager.shared.unregister()
        // Quitting mid-dictation must not leave your music paused with nothing left running to
        // start it again.
        MediaPauser.shared.resumeIfPaused()
    }

    // MARK: - Hotkey

    private func hotkeyPressed() {
        if engine.isActive {
            if engine.mode == .toggle {
                // Second tap ends the hands-free session.
                engine.end()
                pressConsumedByStop = true
            }
            return
        }
        guard engine.phase != .finalizing else { return }
        pressedAt = Date()
        engine.begin(mode: .hold)
    }

    private func hotkeyReleased() {
        if pressConsumedByStop {
            pressConsumedByStop = false
            pressedAt = nil
            return
        }
        guard let pressedAt else { return }
        self.pressedAt = nil
        let heldMs = Date().timeIntervalSince(pressedAt) * 1000
        if heldMs < Double(ConfigStore.shared.config.holdThresholdMs) {
            // Too quick to be speech: treat it as "start and keep listening".
            engine.switchToToggleMode()
        } else {
            engine.end()
        }
    }

    // MARK: - Scripting hook

    /// `kill -USR1 $(pgrep -x Hearo)` toggles a hands-free session; `-USR2` discards one.
    /// Lets Raycast / Keyboard Maestro / a shell script drive dictation, and makes the whole
    /// pipeline testable without a keyboard.
    private func installSignalHooks() {
        let hooks: [(Int32, () -> Void)] = [
            (SIGUSR1, { [weak self] in self?.toggleFromScript() }),
            (SIGUSR2, { [weak self] in self?.discardDictation() }),
        ]
        for (number, handler) in hooks {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler(handler: handler)
            source.resume()
            signalSources.append(source)
        }
    }

    private func toggleFromScript() {
        if engine.isActive {
            engine.end()
        } else {
            engine.begin(mode: .toggle)
        }
    }

    // MARK: - Status item

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(
            systemSymbolName: "waveform",
            accessibilityDescription: AppInfo.name
        )?.withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        item.button?.image?.isTemplate = true
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    private func updateStatusIcon(for phase: DictationEngine.Phase) {
        guard let button = statusItem?.button else { return }
        switch phase {
        case .connecting, .listening, .finalizing:
            button.contentTintColor = NSColor(Design.hot)
        default:
            button.contentTintColor = nil
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let hotkey = ConfigStore.shared.config.hotkey.display

        if engine.isActive {
            add(to: menu, title: "停止并插入", action: #selector(stopDictation))
            add(to: menu, title: "丢弃这一段", action: #selector(discardDictation))
        } else {
            add(to: menu, title: "开始听写", action: #selector(startDictation))
        }
        // A hotkey another app already owns makes this whole app look broken and silent, so say
        // so here rather than only in a settings window nobody has a reason to open.
        let hint = HotkeyManager.shared.isRegistered
            ? NSMenuItem(title: "按住 \(hotkey) 说话", action: nil, keyEquivalent: "")
            : NSMenuItem(title: "⚠︎ \(hotkey) 被别的 App 占用了 —— 到设置里换一个", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)

        menu.addItem(.separator())
        add(to: menu, title: "听写历史…", action: #selector(openHistory), key: "h", modifiers: [.command, .shift])
        add(to: menu, title: "词汇表…", action: #selector(openVocabulary), key: "v", modifiers: [.command, .shift])
        add(to: menu, title: "设置…", action: #selector(openSettings), key: ",", modifiers: [.command])
        menu.addItem(.separator())
        add(to: menu, title: "关于 \(AppInfo.name)", action: #selector(showAbout))
        add(to: menu, title: "退出", action: #selector(quit), key: "q", modifiers: [.command])
    }

    private func add(
        to menu: NSMenu, title: String, action: Selector,
        key: String = "", modifiers: NSEvent.ModifierFlags = []
    ) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        menu.addItem(item)
    }

    // MARK: - Actions

    @objc private func startDictation() { engine.begin(mode: .toggle) }
    @objc private func stopDictation() { engine.end() }
    @objc private func discardDictation() { engine.end(discard: true) }

    @objc func openHistory() {
        if historyWindow == nil {
            historyWindow = makeWindow(title: "听写历史", content: HistoryView(), size: NSSize(width: 640, height: 520))
        }
        present(historyWindow)
    }

    @objc func openVocabulary() {
        if vocabularyWindow == nil {
            vocabularyWindow = makeWindow(
                title: "词汇表", content: VocabularyView(), size: NSSize(width: 640, height: 560)
            )
        }
        present(vocabularyWindow)
    }

    @objc func openSettings() {
        // Someone with no credential yet needs onboarding, not a preferences grid.
        guard ConfigStore.shared.isConfigured else {
            openWelcome()
            return
        }
        if settingsWindow == nil {
            settingsWindow = makeWindow(title: "设置", content: SettingsView(), size: NSSize(width: 520, height: 620))
        }
        present(settingsWindow)
    }

    @objc func openWelcome() {
        if welcomeWindow == nil {
            welcomeWindow = makeWindow(
                title: "欢迎",
                content: WelcomeView(onFinish: { [weak self] in self?.welcomeWindow?.close() }),
                size: NSSize(width: 520, height: 600)
            )
            welcomeWindow?.styleMask.remove(.resizable)
        }
        present(welcomeWindow)
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: AppInfo.name,
            .applicationVersion: AppInfo.version,
            .credits: NSAttributedString(
                string: "Soniox 实时转写 · 本地历史 · 无第三方依赖",
                attributes: [.font: NSFont.systemFont(ofSize: 11)]
            ),
        ])
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func makeWindow<Content: View>(title: String, content: Content, size: NSSize) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: content)
        window.center()
        return window
    }

    private func present(_ window: NSWindow?) {
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
