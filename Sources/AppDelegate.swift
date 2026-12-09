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

    // Hotkey press bookkeeping: a hold key is down and owes an end when it comes back up.
    private var holding = false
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
        // Attached unconditionally; whether it ever appears is the controller's own decision, taken
        // from the setting at the moment a dictation starts. Attaching only when the setting is on
        // would mean toggling it needed a relaunch.
        PetController.shared.attach(engine)
        buildMainMenu()
        buildStatusItem()

        HotkeyManager.shared.onPress = { [weak self] in self?.hotkeyPressed() }
        HotkeyManager.shared.onRelease = { [weak self] in self?.hotkeyReleased() }
        HotkeyManager.shared.onToggle = { [weak self] in self?.hotkeyToggled() }
        HotkeyManager.shared.register(
            hold: ConfigStore.shared.config.holdHotkeys, toggle: ConfigStore.shared.config.toggleHotkeys
        )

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

        applyDockIcon(ConfigStore.shared.config.showDockIcon)
        LoginItem.set(enabled: ConfigStore.shared.config.launchAtLogin)
        Permissions.shared.startWatching()

        // Deliberately *not* prompting for Accessibility here. macOS's own dialog ("Open System
        // Settings" / "Deny") on every launch is a modal the user did not ask for, about a
        // permission the app works without — dictation still reaches the clipboard. The prompt
        // now happens only where it is the answer to something the user just did: the first
        // insert that could not land, or the 去授权 button in settings.

        // Wait for the keychain to actually answer before deciding this is a first run,
        // otherwise onboarding flashes up in front of people who are already set up.
        ConfigStore.shared.$credentialReady
            .filter { $0 }
            .first()
            .sink { _ in
                if !ConfigStore.shared.isConfigured { self.openWelcome() }
            }
            .store(in: &subscriptions)
        L("\(AppInfo.name) \(AppInfo.version) ready · hotkeys \(ConfigStore.shared.config.allHotkeys.map(\.display))")
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotkeyManager.shared.unregister()
        // Config writes are debounced; quitting inside that window must not lose the change the
        // user just watched themselves make.
        ConfigStore.shared.flushPendingSave()
        // Quitting mid-dictation must not leave your music paused with nothing left running to
        // start it again.
        MediaPauser.shared.resumeIfPaused()
        VolumeDucker.shared.restore()
    }

    /// `open -a Hearo`, or a click on the Dock icon, opens settings.
    ///
    /// This is the escape hatch for an app with no window and, on a full menu bar, no status item
    /// either: there is always one command that gets you back to the settings window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openSettings()
        return true
    }

    /// A Dock icon means a normal app menu too, so `⌘,` and the windows work the way people expect.
    ///
    /// This briefly only applied while one of our windows was open, on the theory that `.regular`
    /// hands our HUD to Stage Manager and that was why the waveform kept disappearing. The theory
    /// was wrong: after shipping it the log recorded 97 failures under `.accessory` against 27
    /// successes — the policy makes no difference at all. Reverted, because a change made for a
    /// cause that turned out not to exist should not be left behind quietly altering a setting the
    /// user switched on deliberately. What replaced it is in PillController.repairIfInvisible().
    func applyDockIcon(_ show: Bool) {
        NSApp.setActivationPolicy(show ? .regular : .accessory)
        L("activation policy: \(show ? "regular" : "accessory")")
        if show {
            // Switching policy while running leaves the app behind the frontmost one; without
            // this the Dock icon appears with no way to tell it worked.
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - Hotkey

    private func hotkeyPressed() {
        if engine.isActive {
            if engine.mode == .toggle {
                // A hold key during hands-free ends it, like the hands-free key would.
                engine.end()
                pressConsumedByStop = true
            }
            return
        }
        // No second guard here. begin() already refuses anything that is not idle/done/failed,
        // and it says so; this line refused .finalizing a beat earlier and in total silence, so a
        // press landing within the 2.5s finalize window produced no pill, no sound and no log —
        // indistinguishable from the hotkey never firing at all. One decision, one place, out loud.
        holding = true
        engine.begin(mode: .hold)
    }

    /// Letting go of a hold key ends the session, however short. A short press used to switch into
    /// hands free instead, which made the key do two things depending on timing nobody can see;
    /// hands free has its own shortcut now.
    private func hotkeyReleased() {
        if pressConsumedByStop {
            pressConsumedByStop = false
            return
        }
        guard holding else { return }
        holding = false
        engine.end()
    }

    /// The hands-free key.
    ///
    /// Three cases, one key: nothing running starts a hands-free session; a hold in progress keeps
    /// its words and stops needing the key held down; a hands-free session already running stops.
    private func hotkeyToggled() {
        holding = false
        pressConsumedByStop = false
        guard engine.isActive else {
            engine.begin(mode: .toggle)
            return
        }
        if engine.mode == .hold {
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
            (SIGUSR2, { [weak self] in self?.discardFromScript() }),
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
        // The handler stays installed either way: an un-handled SIGUSR1 kills the process, which
        // is a far worse outcome than ignoring one. Gating happens here instead.
        guard ConfigStore.shared.config.allowSignalControl else {
            L("ignored a signal: 脚本控制 is off in settings")
            return
        }
        if engine.isActive {
            engine.end()
        } else {
            engine.begin(mode: .toggle)
        }
    }

    // MARK: - Main menu

    /// An accessory app has no menu bar, so it is tempting to skip the main menu entirely — but
    /// AppKit routes ⌘V and friends through `NSApp.mainMenu`'s key equivalents, not through the
    /// text field. Without one, *nothing* can be pasted into any window this app opens, which
    /// happens to include the onboarding step whose entire job is "paste your API key here".
    /// The menu is never drawn (no menu bar for `.accessory`); it exists for the key equivalents.
    private func buildMainMenu() {
        let menu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        addStandard(to: appMenu, title: "关于 \(AppInfo.name)", action: #selector(showAbout))
        appMenu.addItem(.separator())
        addStandard(to: appMenu, title: "设置…", action: #selector(openSettings), key: ",")
        addStandard(to: appMenu, title: "词汇表…", action: #selector(openVocabulary), key: "V")
        addStandard(to: appMenu, title: "听写历史…", action: #selector(openHistory), key: "H")
        appMenu.addItem(.separator())
        addStandard(to: appMenu, title: "关闭窗口", action: #selector(NSWindow.performClose(_:)), key: "w")
        addStandard(to: appMenu, title: "隐藏 \(AppInfo.name)", action: #selector(NSApplication.hide(_:)), key: "h")
        appMenu.addItem(.separator())
        addStandard(to: appMenu, title: "退出", action: #selector(quit), key: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        // undo:/redo: live on the responder chain rather than on a concrete class.
        addStandard(to: editMenu, title: "撤销", action: Selector(("undo:")), key: "z")
        addStandard(to: editMenu, title: "重做", action: Selector(("redo:")), key: "Z")
        editMenu.addItem(.separator())
        addStandard(to: editMenu, title: "剪切", action: #selector(NSText.cut(_:)), key: "x")
        addStandard(to: editMenu, title: "拷贝", action: #selector(NSText.copy(_:)), key: "c")
        addStandard(to: editMenu, title: "粘贴", action: #selector(NSText.paste(_:)), key: "v")
        addStandard(to: editMenu, title: "全选", action: #selector(NSText.selectAll(_:)), key: "a")
        editItem.submenu = editMenu
        menu.addItem(editItem)

        NSApp.mainMenu = menu
    }

    /// Target left nil on purpose: these have to travel the responder chain to reach whichever
    /// text field is first responder.
    private func addStandard(to menu: NSMenu, title: String, action: Selector, key: String = "") {
        menu.addItem(NSMenuItem(title: title, action: action, keyEquivalent: key))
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

        // Placement is not immediate, and it is not reported. Ask once the menu bar has settled.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.rescueIfMenuBarIsFull()
        }
    }

    enum StatusItemPlacement { case placed, dropped, unknown }

    /// The decision, separated from asking the window server for the facts.
    ///
    /// Split out because the case worth testing is the one that cannot be produced on a working
    /// machine: filling the menu bar until macOS starts dropping icons is not something a test can
    /// arrange. Handed a list, this is ordinary logic with ordinary tests.
    nonisolated static func placement(
        in windows: [[String: Any]], mine: Int32, statusLayer: Int
    ) -> StatusItemPlacement {
        let onBar = windows.filter {
            $0[kCGWindowLayer as String] as? Int == statusLayer
                && (($0[kCGWindowBounds as String] as? [String: CGFloat])?["Width"] ?? 0) > 0
        }
        guard !onBar.isEmpty else { return .unknown }
        return onBar.contains { $0[kCGWindowOwnerPID as String] as? Int32 == mine } ? .placed : .dropped
    }

    /// Whether the menu-bar icon actually made it onto the menu bar.
    ///
    /// A status item the system had no room for is indistinguishable from a healthy one through
    /// AppKit: the object exists, `button` exists, nothing throws, nothing is logged. The
    /// difference is only visible from the window server — a placed item owns a window on the
    /// status layer.
    ///
    /// Not `button.window.frame.origin.x > 0`, which is the check suggested most often and is
    /// wrong: on a desk whose menu bar lives on a display to the left of the primary one, a
    /// perfectly healthy item sits at x = -783. Measured, on this machine, before writing this.
    ///
    /// Three answers, not two. Inside a full-screen app the menu bar is hidden and *nobody's*
    /// status item is on screen — which says nothing about ours. Treating that as "dropped" would
    /// hand a Dock icon to every user who happens to launch from a full-screen space, which is a
    /// worse bug than the one being fixed: it fires on people who have nothing wrong with them.
    private func statusItemPlacement() -> StatusItemPlacement {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly], kCGNullWindowID
        ) as? [[String: Any]] else { return .unknown }
        return Self.placement(
            in: list,
            mine: ProcessInfo.processInfo.processIdentifier,
            statusLayer: Int(CGWindowLevelForKey(.statusWindow))
        )
    }

    /// A menu-bar-only app whose menu-bar icon was dropped has no way in at all: no Dock icon, no
    /// window, no menu. The hotkey still dictates, so the app is not broken — it is unreachable,
    /// which is worse, because nothing about it looks wrong.
    ///
    /// So: give it a Dock icon. Without activating — this runs at launch, and an app that steals
    /// focus while you are typing is its own bug. The setting on disk is left alone; this is a
    /// rescue for one session, not a decision made on the user's behalf.
    private func rescueIfMenuBarIsFull(attempt: Int = 0) {
        switch statusItemPlacement() {
        case .placed:
            return
        case .unknown:
            // The menu bar is hidden right now. Ask again rather than guess — and stop asking, so
            // a machine that lives in full screen is not polled for ever.
            guard attempt < 4 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                self?.rescueIfMenuBarIsFull(attempt: attempt + 1)
            }
        case .dropped:
            // Deliberately *not* a permanent Dock icon.
            //
            // That was the first version, and it traded one silent failure for another: a Dock icon
            // means `.regular`, `.regular` means Stage Manager manages our windows, and then the
            // dictation HUD stops appearing while you work in another app. On this machine the menu
            // bar is full, so the rescue fired on every launch and the waveform went missing for
            // weeks. Rescuing an entry point by breaking the main feature is not a rescue.
            //
            // There is already an entry point that needs no Dock icon and no menu bar: opening the
            // app again — from Spotlight, from Finder — which `applicationShouldHandleReopen` turns
            // into the settings window. So: say what happened, say how to get back in, change
            // nothing else.
            L("status item never got a slot — menu bar is full; 用 Spotlight 打开 Hearo 可以回到设置")
        }
    }

    // 这里曾经弹一个 NSAlert 说明菜单栏满了。它把 App 锁死了：runModal 会阻塞主线程，而一个
    // accessory App 弹出来的框既不在前台也没有程序坞图标可点，于是没有人能关掉它——热键、信号、
    // 日志全部停摆，进程还活着，看上去像「App 打开着但什么都不做」。
    //
    // 一个用来告诉你「入口没了」的对话框，本身把最后那个入口也堵死了。
    //
    // 现在只写日志。用 Spotlight 再打开一次 Hearo 就会弹出设置窗口，那条路不需要菜单栏图标，
    // 也不需要有人先看见一个框。
    private func updateStatusIcon(for phase: DictationEngine.Phase) {
        guard let button = statusItem?.button else { return }
        switch phase {
        case .connecting, .listening, .finalizing, .polishing:
            button.contentTintColor = NSColor(Design.hot)
        default:
            button.contentTintColor = nil
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let config = ConfigStore.shared.config
        let holdKeys = config.holdHotkeys.map(\.display).joined(separator: " 或 ")
        let toggleKeys = config.toggleHotkeys.map(\.display).joined(separator: " 或 ")

        if engine.isActive {
            add(to: menu, title: "停止并插入", action: #selector(stopDictation))
            add(to: menu, title: "丢弃这一段", action: #selector(discardDictation))
        } else {
            add(to: menu, title: "开始听写", action: #selector(startDictation))
        }
        // Two different things to say, and the bad news comes first: a hotkey another app already
        // owns makes this whole app look broken and silent, so it is said here rather than only in
        // a settings window nobody has a reason to open.
        let title: String
        if !HotkeyManager.shared.isRegistered {
            title = "⚠︎ 快捷键都用不了 —— 到设置里换一个"
        } else {
            title = [
                holdKeys.isEmpty ? nil : "按住 \(holdKeys) 说话",
                toggleKeys.isEmpty ? nil : "\(toggleKeys) 免手持",
            ].compactMap { $0 }.joined(separator: " · ")
        }
        let hint = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)

        // Also in the menu, for the same reason as the pet below: the Settings switch sits in a long
        // window and the first person to need it opened this menu looking for it.
        let chatgpt = NSMenuItem(title: "用 ChatGPT 转写", action: #selector(toggleChatGPT), keyEquivalent: "")
        chatgpt.state = ConfigStore.shared.config.transcriber == .chatgpt ? .on : .off
        chatgpt.target = self
        menu.addItem(chatgpt)

        menu.addItem(.separator())
        // In the menu bar, not only in Settings. It was in Settings alone — below the API key, the
        // token endpoint and the language list — and someone who had asked for the character three
        // times running still never found it. A feature nobody can reach is a feature nobody has.
        let pet = NSMenuItem(title: "桌面角色", action: #selector(togglePet), keyEquivalent: "")
        pet.state = ConfigStore.shared.config.showPet ? .on : .off
        menu.addItem(pet)
        add(to: menu, title: "挑一个角色…", action: #selector(openCharacterPicker))

        menu.addItem(.separator())
        add(to: menu, title: "听写历史…", action: #selector(openHistory), key: "h", modifiers: [.command, .shift])
        add(to: menu, title: "词汇表…", action: #selector(openVocabulary), key: "v", modifiers: [.command, .shift])
        add(to: menu, title: "设置…", action: #selector(openSettings), key: ",", modifiers: [.command])
        menu.addItem(.separator())
        add(to: menu, title: "关于 \(AppInfo.name)", action: #selector(showAbout))
        add(to: menu, title: "退出", action: #selector(quit), key: "q", modifiers: [.command])
    }

    @objc private func togglePet() {
        let on = !ConfigStore.shared.config.showPet
        ConfigStore.shared.config.showPet = on
        if !on { PetController.shared.stop() }
        L("desktop pet setting: \(on ? "on" : "off")")
        buildStatusItem()
    }

    @objc private func toggleChatGPT() {
        let next: TranscriberChoice = ConfigStore.shared.config.transcriber == .chatgpt ? .soniox : .chatgpt
        ConfigStore.shared.config.transcriber = next
        L("transcriber: \(next.rawValue)")
        buildStatusItem()
    }

    @objc private func openCharacterPicker() {
        CharacterPicker.shared.show()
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

    /// `kill -USR2` — discarding is only ever destructive to a session in flight, so it needs no
    /// gate of its own; it does nothing unless one is running.
    private func discardFromScript() { engine.end(discard: true) }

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
