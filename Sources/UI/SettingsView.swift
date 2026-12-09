import AVFoundation
import AppKit
import Carbon.HIToolbox
import SwiftUI

struct SettingsView: View {
    @ObservedObject private var store = ConfigStore.shared
    /// Live, not a snapshot: this window is reused between openings, so a `@State` copy would
    /// keep claiming 未授权 forever after you granted it.
    @ObservedObject private var permissions = Permissions.shared
    @State private var hotkeyStatus: String = ""

    @ObservedObject private var installed = SidekickStore.shared
    @ObservedObject private var palette = PaletteStore.shared

    private var waveformCaption: String {
        switch store.config.waveformTint {
        case .auto:
            return "从角色的画里取色。没有鲜艳颜色的角色（白猫、黑猫）会得到它自己的灰阶。"
        case .custom:
            return "两个颜色之间是渐变。"
        case .classic:
            return "App 原本的琥珀到珊瑚。"
        }
    }

    /// Writes back as hex, because that is what the config file holds — a Color is not something
    /// that survives a round trip through JSON.
    private func customBinding(_ index: Int) -> Binding<Color> {
        Binding(
            get: {
                PaletteStore.pair(from: store.config.waveformColors)
                    .map { index == 0 ? $0.0 : $0.1 } ?? (index == 0 ? Design.warm : Design.hot)
            },
            set: { picked in
                var colors = store.config.waveformColors
                if colors.count != 2 { colors = [PaletteStore.hex(Design.warm), PaletteStore.hex(Design.hot)] }
                colors[index] = PaletteStore.hex(picked)
                store.config.waveformColors = colors
                PaletteStore.shared.refresh()
            }
        )
    }

    /// The picture the picker already rendered. Nothing is drawn when the chosen character is not
    /// installed — which is also the state the toggle above is about, so an empty square here is
    /// telling the truth rather than failing.
    @ViewBuilder private var currentCharacterThumbnail: some View {
        let id = store.config.sidekick
        ZStack {
            RoundedRectangle(cornerRadius: 5)
                .fill(Color(red: 0.13, green: 0.13, blue: 0.15))
            if let model = Builtin.live2dModel(of: id),
               let image = Live2DThumbnails.shared.image(for: model) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).padding(2)
            } else if CharacterView.exists(id) {
                CharacterView(id: id, levels: [], height: 40, width: 34, cropped: false)
            } else {
                Image(systemName: "person.crop.square")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 38, height: 46)
    }

    /// A name rather than an id: `live2d:Hiyori` is what the file says, not what a person calls it.
    private var currentCharacterName: String {
        let id = store.config.sidekick
        guard let entry = CharacterCatalog.all().first(where: { $0.id == id }) else {
            // No character installed, or the chosen one has been deleted. Saying so beats naming
            // something that is not there.
            return id.isEmpty ? "还没有角色" : "「\(id)」找不到了"
        }
        return "\(entry.name)（\(entry.kind)）"
    }
    @State private var keyCheck: WelcomeView.KeyCheck = .idle
    @State private var copiedResetCommand = false
    @State private var addingHotkey: HotkeyManager.Role?

    private let allLanguages: [(code: String, name: String)] = [
        ("zh", "中文"), ("en", "English"), ("ja", "日本語"), ("ko", "한국어"),
        ("es", "Español"), ("fr", "Français"), ("de", "Deutsch"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                title

                section("快捷键") {
                    // Two groups, because they are two different keys doing two different things —
                    // the Typeless layout. One row per shortcut; click a row to re-record it.
                    hotkeyGroup(.hold)
                    hotkeyGroup(.toggle)
                        .padding(.top, 10)
                }

                section("转写服务") {
                    Picker("", selection: Binding(
                        get: { store.config.transcriber },
                        set: { store.config.transcriber = $0 }
                    )) {
                        Text("Soniox").tag(TranscriberChoice.soniox)
                        Text("ChatGPT").tag(TranscriberChoice.chatgpt)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 220)
                    caption(store.config.transcriber == .chatgpt
                        ? "用 Codex app 登录的 ChatGPT 账号转写，不花 Soniox 的钱。松手后整段识别，说话时不出字。非官方接口，随时可能失效。"
                        : "边说边出字，按 Soniox 用量计费。")
                }

                section("Soniox") {
                    HStack(spacing: 8) {
                        SecureField("API Key", text: $store.apiKey)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 300)
                        Button(action: verifyKey) {
                            if keyCheck == .checking {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("验证")
                            }
                        }
                        .disabled(store.apiKey.trimmed.isEmpty || keyCheck == .checking)
                    }
                    keyStatus
                    Picker("模型", selection: Binding(
                        get: { store.config.model },
                        set: { store.config.model = $0 }
                    )) {
                        Text("stt-rt-v5").tag("stt-rt-v5")
                        Text("stt-rt-v4").tag("stt-rt-v4")
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 220)
                    caption("存在\(SecretStore.backendDescription)。")
                }

                section("自建 Token 端点（可选）") {
                    TextField("https://…/api/soniox-token", text: Binding(
                        get: { store.config.tokenEndpoint },
                        set: { store.config.tokenEndpoint = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 380)
                    // Told here rather than discovered as an opaque network failure on the first
                    // dictation after you close this window.
                    if let complaint = tokenEndpointComplaint {
                        Text(complaint)
                            .font(Design.metaFont)
                            .foregroundStyle(Design.bad)
                    }
                    caption("填了就优先用它：每次听写前换一把短期 Key，本机不存长期密钥。")
                }

                section("语言") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(allLanguages, id: \.code) { language in
                            languageChip(language)
                        }
                    }
                    .frame(maxWidth: 420, alignment: .leading)
                    caption("选中的可以在一句话里混说。")
                }

                section("词汇表") {
                    HStack(spacing: 8) {
                        Button("打开词汇表…") {
                            NotificationCenter.default.post(name: .hearoOpenVocabulary, object: nil)
                        }
                        Text("\(VocabularyStore.shared.terms.count) 个词")
                            .font(Design.metaFont)
                            .foregroundStyle(.secondary)
                    }
                    caption("人名、产品名、变量名、行话。听写前发给 Soniox，让它解码时就往这些词上靠。")
                }

                section("常错修正") {
                    ForEach($store.config.corrections) { $correction in
                        HStack(spacing: 6) {
                            TextField("听成了", text: $correction.from)
                                .textFieldStyle(.roundedBorder)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.tertiary)
                            TextField("应该是", text: $correction.to)
                                .textFieldStyle(.roundedBorder)
                            Button {
                                store.config.corrections.removeAll { $0.id == correction.id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: 380)
                    }
                    Button("加一条") {
                        store.config.corrections.append(Correction())
                    }
                    .controlSize(.small)
                    caption("兜住词汇表漏掉的。右边那个词会自动进词汇表，所以它会慢慢不再听错。")
                }

                section("背景说明（可选）") {
                    TextEditor(text: Binding(
                        get: { store.config.contextNotes },
                        set: { store.config.contextNotes = $0 }
                    ))
                    .font(.system(size: 12))
                    .frame(maxWidth: 380, minHeight: 60, maxHeight: 100)
                    .padding(4)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    caption("一两句话说明你平时在聊什么。比词汇表弱，用来消歧。")
                }

                section("说话方式的纠正（可选）") {
                    Toggle("整理口水词和说到一半的改口", isOn: Binding(
                        get: { store.config.polish },
                        set: { store.config.polish = $0; if $0 { store.loadAnthropicKey() } }
                    ))
                    if store.config.polish {
                        SecureField("Anthropic API Key", text: $store.anthropicKey)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 300)
                        Picker("模型", selection: Binding(
                            get: { store.config.polishModel },
                            set: { store.config.polishModel = $0 }
                        )) {
                            Text("Opus 5").tag("claude-opus-5")
                            Text("Sonnet 5").tag("claude-sonnet-5")
                            Text("Haiku 4.5").tag("claude-haiku-4-5-20251001")
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 280)
                        caption("越往右越快越便宜。默认最右：整理只有 3.5 秒，超了就原样插入。")
                    }
                    caption("「我需要两个，啊不对，其实一个就够了」→「我需要一个」。松手后多一次网络往返，而且这段文字会发给 Anthropic —— 所以默认关。出任何问题都会原样插入未整理的转写。")
                }

                section("听写历史") {
                    Toggle("记录听写历史", isOn: Binding(
                        get: { store.config.keepHistory },
                        set: { store.config.keepHistory = $0; if !$0 { HistoryStore.shared.purge() } }
                    ))
                    if store.config.keepHistory {
                        Picker("保留", selection: Binding(
                            get: { store.config.historyLimit },
                            set: { store.config.historyLimit = $0 }
                        )) {
                            Text("100 条").tag(100)
                            Text("500 条").tag(500)
                            Text("2000 条").tag(2000)
                            Text("全部").tag(0)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 320)
                    }
                    caption("`~/Library/Application Support/Hearo/history.jsonl`，明文、一行一条。关掉会连同已有记录一起删除。")
                }

                section("听写时的浮窗") {
                    Picker("", selection: Binding(
                        get: { store.config.pillDetail },
                        set: { store.config.pillDetail = $0 }
                    )) {
                        ForEach(PillDetail.allCases, id: \.self) { detail in
                            Text(detail.label).tag(detail)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 260)
                    caption("插入结果那条提示三档都会显示。")
                }

                section("听写时显示什么") {
                    Picker("", selection: Binding(
                        get: { store.config.pillStyle },
                        set: { store.config.pillStyle = $0 }
                    )) {
                        ForEach(PillStyle.allCases, id: \.self) { style in
                            Text(style.label).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 200)

                    caption(store.config.pillStyle == .avatar
                        ? "角色代替波形，跟着你的声音动。"
                        : "默认只有波形，不用装任何东西。")
                }

                section("角色") {
                    // The toggle first, then who it is, then the way to change them — the order
                    // someone actually thinks in. It used to be the other way round, with the switch
                    // that decides whether any of this appears sitting underneath the thing it
                    // decides about.
                    Toggle("听写时召唤桌面角色", isOn: Binding(
                        get: { store.config.showPet },
                        set: {
                            store.config.showPet = $0
                            if !$0 { PetController.shared.stop() }
                        }
                    ))

                    HStack(spacing: 10) {
                        // The character, not the word for it. Everywhere else in this app learned
                        // the same lesson — a name is not a description, and "Wanko" tells you
                        // nothing about the dog in the bowl.
                        currentCharacterThumbnail
                        Text(currentCharacterName)
                            .font(.system(size: 13, weight: .medium))
                        Button("挑一个…") { CharacterPicker.shared.show() }
                    }

                    caption(Live2DView.isAvailable
                        ? "按下热键时它从浮窗后面爬出来，跟着你的声音动，说完自己走掉。浮窗的角色模式和桌宠共用这个选择。"
                        : "跑一次 ./Tools/fetch-live2d.sh 可以装上 Live2D 角色。")

                    // Under the character, because that is what it is about: the bar wears the
                    // character's colours unless you say otherwise.
                    Divider().padding(.vertical, 4)
                    Text("波形颜色").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)

                    Picker("", selection: Binding(
                        get: { store.config.waveformTint },
                        set: { tint in
                            store.config.waveformTint = tint
                            // Seeded from whatever is on screen right now, so switching to 自己调
                            // starts from what you were looking at instead of from black.
                            if tint == .custom, store.config.waveformColors.count != 2 {
                                let now = PaletteStore.shared.accent
                                store.config.waveformColors = [
                                    PaletteStore.hex(now?.0 ?? Design.warm),
                                    PaletteStore.hex(now?.1 ?? Design.hot),
                                ]
                            }
                            PaletteStore.shared.refresh()
                        }
                    )) {
                        ForEach(WaveformTint.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 260)

                    HStack(spacing: 10) {
                        if store.config.waveformTint == .custom {
                            ColorPicker("", selection: customBinding(0)).labelsHidden()
                            ColorPicker("", selection: customBinding(1)).labelsHidden()
                        }
                        // The bar itself, at the size it appears in the HUD. A pair of swatches
                        // shows two colours; the thing being chosen is the ramp between them.
                        RoundedRectangle(cornerRadius: 3)
                            .fill(palette.gradient)
                            .frame(width: 160, height: 10)
                    }

                    caption(waveformCaption)
                }

                section("行为") {
                    Toggle("转写完直接插入光标处", isOn: Binding(
                        get: { store.config.autoInsert },
                        set: { store.config.autoInsert = $0 }
                    ))
                    Toggle("静音自动断句（endpoint detection）", isOn: Binding(
                        get: { store.config.endpointDetection },
                        set: { store.config.endpointDetection = $0 }
                    ))
                    Toggle("说话时把系统音量调到 0", isOn: Binding(
                        get: { store.config.silenceOutputWhileDictating },
                        set: { store.config.silenceOutputWhileDictating = $0 }
                    ))
                    caption("不是暂停，是把当前输出设备的音量拧到 0，说完拧回原来的数。默认开：它不需要判断「有没有东西在响」，也不需要任何权限，写下去的和写回来的是同一个数。说话中途你自己动了音量，就不再动它。HDMI、AirPlay 这类音量在硬件里的设备改用静音。")
                    Toggle("说话时先把正在放的东西暂停", isOn: Binding(
                        get: { store.config.pauseMediaWhileDictating },
                        set: { store.config.pauseMediaWhileDictating = $0 }
                    ))
                    caption("按一下播放/暂停键，说完再按回来。默认关：「有没有东西在响」这件事问不准——Discord、Slack 这类 App 整天占着音频输出，看上去就是在放。而这个键是全局的，落在系统认定的「正在播放」上，可能正是你网页里那个暂停着的视频，于是它开始播。需要辅助功能权限。")
                    Toggle("开机自动启动", isOn: Binding(
                        get: { store.config.launchAtLogin },
                        set: { store.config.launchAtLogin = $0; LoginItem.set(enabled: $0) }
                    ))
                    Toggle("允许脚本用信号控制（kill -USR1）", isOn: Binding(
                        get: { store.config.allowSignalControl },
                        set: { store.config.allowSignalControl = $0 }
                    ))
                    caption("Raycast / Keyboard Maestro 那类工具用得上。默认关，因为开着等于把 Hearo 的麦克风授权借给机器上任何以你身份运行的进程 —— 包括你从没给过麦克风权限的那些。")
                    Toggle("在 Dock 里显示图标", isOn: Binding(
                        get: { store.config.showDockIcon },
                        set: { store.config.showDockIcon = $0; dockIcon(show: $0) }
                    ))
                    caption("菜单栏满了时 macOS 会静默丢掉第三方图标，那时 Dock 图标是唯一入口。终端里 open -a Hearo 也能叫出这个窗口。")
                }

                section("权限") {
                    PermissionRow(
                        granted: permissions.microphone,
                        title: "麦克风",
                        detail: permissions.microphone ? "已授权" : "未授权，无法录音",
                        onFix: openMicrophoneSettings
                    )
                    PermissionRow(
                        granted: permissions.accessibility,
                        title: "辅助功能",
                        detail: permissions.accessibility
                            ? "已授权，可以自动插入"
                            : "未授权，转写只会复制到剪贴板",
                        onFix: TextInjector.openAccessibilitySettings
                    )
                    if !permissions.accessibility, CodeSignature.grantsDieOnRebuild {
                        staleGrantNotice
                    }
                }
            }
            .padding(26)
        }
        .frame(width: 520, height: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            permissions.refresh()
            hotkeyStatus = HotkeyManager.shared.isRegistered ? "" : "这个组合键被占用了，换一个"
        }
        // Re-registering once the grant lands is what turns an fn hotkey live. It hangs off the
        // permission publisher rather than a timer of its own: one thing polls, everything else
        // reacts to it, and the settings window can no longer disagree with the hotkey manager.
        .onReceive(permissions.$accessibility.removeDuplicates()) { trusted in
            guard trusted, HotkeyManager.shared.needsPermission else { return }
            HotkeyManager.shared.register(hold: store.config.holdHotkeys, toggle: store.config.toggleHotkeys)
            hotkeyStatus = HotkeyManager.shared.isRegistered ? "" : "这个组合键被占用了，换一个"
        }
    }

    /// The failure that looks like a lie: System Settings shows Hearo ticked, the app insists it
    /// has no permission, and both are telling the truth about different builds.
    private var staleGrantNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("系统设置里已经勾上了，但还是不行？")
                .font(.system(size: 12, weight: .semibold))
            Text("""
            那就是这个了 —— 如果那一栏还没勾上，先用上面的「打开设置」勾上就行，下面这段不用管。

            这个构建是 ad-hoc 签名的，它的授权绑定在代码哈希上。每跑一次 ./build.sh 哈希都会变，\
            旧授权就作废了 —— 而路径和 bundle ID 没变，所以系统设置里那个勾还在，看着像是给过了。\
            把那条记录整个删掉再加回来才有用，光是关掉再打开经常不管用。
            """)
            .font(Design.metaFont)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Text(CodeSignature.resetAccessibilityCommand)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                Button(copiedResetCommand ? "已复制" : "复制") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(CodeSignature.resetAccessibilityCommand, forType: .string)
                    copiedResetCommand = true
                }
                .controlSize(.small)
            }
            Text("跑完这条命令，再按一次热键 —— Hearo 会重新弹授权框。想一劳永逸，用 CODESIGN_IDENTITY 签名（见 README）。")
                .font(Design.metaFont)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: 420, alignment: .leading)
        .background(Design.warm.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(Design.warm.opacity(0.35), lineWidth: 1)
        }
    }

    // MARK: - Pieces

    private var title: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(AppInfo.name)
                .font(.system(size: 19, weight: .semibold, design: .rounded))
            Text("按一下就能说话的听写工具 · v\(AppInfo.version)")
                .font(Design.metaFont)
                .foregroundStyle(.secondary)
        }
    }

    private func section<Content: View>(_ heading: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(heading)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .kerning(0.6)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(Design.metaFont)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func hotkeys(_ role: HotkeyManager.Role) -> [HotkeySpec] {
        role == .hold ? store.config.holdHotkeys : store.config.toggleHotkeys
    }

    /// A shortcut lives in one group only: the same key cannot both hold and toggle. Putting it in
    /// one takes it out of the other.
    private func setHotkeys(_ list: [HotkeySpec], for role: HotkeyManager.Role) {
        var seen: Set<HotkeySpec> = []
        let unique = list.filter { seen.insert($0).inserted }
        if role == .hold {
            store.config.holdHotkeys = unique
            store.config.toggleHotkeys.removeAll { unique.contains($0) }
        } else {
            store.config.toggleHotkeys = unique
            store.config.holdHotkeys.removeAll { unique.contains($0) }
        }
        register()
    }

    @ViewBuilder
    private func hotkeyGroup(_ role: HotkeyManager.Role) -> some View {
        let list = hotkeys(role)
        VStack(alignment: .leading, spacing: 8) {
            Text(role == .hold ? "按住说话" : "免手持")
                .font(.system(size: 12, weight: .semibold))
            caption(role == .hold
                ? "按住说话，松手就插入。"
                : "按一下开始，一直听；再按一下结束并插入。")
            ForEach(Array(list.enumerated()), id: \.element) { index, spec in
                hotkeyRow(role: role, index: index, spec: spec)
            }
            if addingHotkey == role {
                HotkeyRecorder(
                    spec: Binding(get: { .fallback }, set: { spec in
                        addingHotkey = nil
                        setHotkeys(hotkeys(role) + [spec], for: role)
                    }),
                    accepts: { HotkeyManager.accepts($0, as: role) },
                    rejectHint: role == .hold ? "fn 组合按不住" : "要带 ⌘⌥⌃⇧",
                    startsRecording: true,
                    onCancel: { addingHotkey = nil }
                )
                .frame(width: 128, height: 24)
            } else {
                Button {
                    addingHotkey = role
                } label: {
                    Label(list.isEmpty ? "设一个" : "再加一个", systemImage: "plus")
                        .font(Design.metaFont)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            // One click, because macOS itself swallows some keys before a recorder view ever sees
            // them — fn on its own always, fn+Space on some keyboard layouts.
            HStack(spacing: 6) {
                ForEach(presets(role), id: \.label) { preset in
                    presetChip(preset, role: role)
                }
            }
            if role == .hold, let bare = list.first(where: \.isBareKey) {
                caption("单个键（\(bare.display)）要按住一小会儿才开始，快速点一下照常打字。")
            }
            if role == .hold, list.contains(.fnAlone) {
                caption("如果 fn 在系统里还管着切换输入法或表情，按住 fn 会和它打架，换个键就好。")
            }
        }
    }

    private func hotkeyRow(role: HotkeyManager.Role, index: Int, spec: HotkeySpec) -> some View {
        HStack(spacing: 12) {
            HotkeyRecorder(
                spec: Binding(get: { spec }, set: { new in
                    var list = hotkeys(role)
                    guard list.indices.contains(index) else { return }
                    list[index] = new
                    setHotkeys(list, for: role)
                }),
                accepts: { HotkeyManager.accepts($0, as: role) },
                rejectHint: role == .hold ? "fn 组合按不住" : "要带 ⌘⌥⌃⇧"
            )
            .frame(width: 128, height: 24)
            // A missing prerequisite is not an error. A red triangle here reads as "something
            // broke", which is exactly the wrong message for "this needs one permission you have
            // not given yet".
            if let problem = HotkeyManager.shared.problems[spec] {
                Text(problem.message)
                    .font(Design.metaFont)
                    .foregroundStyle(.secondary)
                if problem == .needsPermission {
                    Button("授权", action: requestTrust)
                        .controlSize(.small)
                }
            }
            // The last shortcut of all stays, so there is always a way in.
            if store.config.allHotkeys.count > 1 {
                Button {
                    var list = hotkeys(role)
                    list.remove(at: index)
                    setHotkeys(list, for: role)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("去掉这个快捷键")
            }
        }
    }

    private func presets(_ role: HotkeyManager.Role) -> [(label: String, spec: HotkeySpec)] {
        switch role {
        case .hold:
            return [
                ("fn", .fnAlone),
                ("`", HotkeySpec(keyCode: UInt32(kVK_ANSI_Grave), modifiers: 0)),
                ("⌘ `", .fallback),
            ]
        case .toggle:
            return [
                ("fn + 空格", .fnSpace),
                ("⌥ 空格", HotkeySpec(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))),
                ("⌘ `", .fallback),
            ]
        }
    }

    private func presetChip(_ preset: (label: String, spec: HotkeySpec), role: HotkeyManager.Role) -> some View {
        let selected = hotkeys(role).contains(preset.spec)
        return Button {
            guard !selected else { return }
            setHotkeys(hotkeys(role) + [preset.spec], for: role)
        } label: {
            Text(preset.label)
                .font(Design.metaFont)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    selected ? AnyShapeStyle(Design.hot.opacity(0.20)) : AnyShapeStyle(Color.primary.opacity(0.06)),
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(selected ? Design.hot.opacity(0.55) : Color.clear, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
    }

    private func languageChip(_ language: (code: String, name: String)) -> some View {
        let selected = store.config.languageHints.contains(language.code)
        return Button {
            var hints = store.config.languageHints
            if selected {
                // Soniox needs at least one hint.
                guard hints.count > 1 else { return }
                hints.removeAll { $0 == language.code }
            } else {
                hints.append(language.code)
            }
            store.config.languageHints = hints
        } label: {
            Text(language.name)
                .font(Design.metaFont)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    selected ? AnyShapeStyle(Design.hot.opacity(0.20)) : AnyShapeStyle(Color.primary.opacity(0.06)),
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(
                        selected ? Design.hot.opacity(0.55) : Color.clear,
                        lineWidth: 1
                    )
                }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var keyStatus: some View {
        switch keyCheck {
        case .idle, .checking:
            EmptyView()
        case .ok:
            Label("这把 Key 可用", systemImage: "checkmark.circle.fill")
                .font(Design.metaFont).foregroundStyle(Design.good)
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.circle.fill")
                .font(Design.metaFont).foregroundStyle(Design.bad)
        }
    }

    private func verifyKey() {
        let candidate = store.apiKey.trimmed
        keyCheck = .checking
        Task { @MainActor in
            switch await SonioxAuth.validate(key: candidate) {
            case .success: keyCheck = .ok
            case .failure(let failure): keyCheck = .failed(failure.errorDescription ?? "验证失败")
            }
        }
    }

    private var tokenEndpointComplaint: String? {
        let raw = store.config.tokenEndpoint.trimmed
        guard !raw.isEmpty else { return nil }
        guard let url = URL(string: raw), url.host != nil, let scheme = url.scheme?.lowercased() else {
            return "URL 不合法"
        }
        guard scheme == "https" || url.isLoopback else { return "必须是 https" }
        return nil
    }

    private func dockIcon(show: Bool) {
        (NSApp.delegate as? AppDelegate)?.applyDockIcon(show)
    }

    private func openMicrophoneSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
        NSWorkspace.shared.open(url)
    }

    private func register() {
        HotkeyManager.shared.register(hold: store.config.holdHotkeys, toggle: store.config.toggleHotkeys)
        // Permission state has its own watcher now; what this has to refresh is whether the
        // combination it just tried to claim was actually free.
        hotkeyStatus = HotkeyManager.shared.isRegistered ? "" : "这个组合键被占用了，换一个"
    }

    /// Asking is the point of the button, so this is the one place the system dialog is warranted.
    /// Falls back to opening the pane directly once macOS has stopped offering the dialog.
    private func requestTrust() {
        TextInjector.promptForTrustIfNeeded()
        TextInjector.openAccessibilitySettings()
    }

}

/// Login item via a LaunchAgent plist. SMAppService needs a properly signed, /Applications-resident
/// bundle; a locally built app doesn't qualify, and this does.
enum LoginItem {
    private static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(AppInfo.bundleID).plist")
    }

    static func set(enabled: Bool) {
        let fm = FileManager.default
        guard enabled else {
            guard fm.fileExists(atPath: plistURL.path) else { return }
            try? fm.removeItem(at: plistURL)
            L("login item removed")
            return
        }
        let executable = Bundle.main.executableURL?.path ?? ProcessInfo.processInfo.arguments[0]
        let plist: [String: Any] = [
            "Label": AppInfo.bundleID,
            "ProgramArguments": [executable],
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive",
        ]
        try? fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else { return }
        // Rewriting an identical plist is not free. macOS watches ~/Library/LaunchAgents and reads a
        // replaced file as a *newly registered* background item, so "后台项目已添加" kept appearing
        // on a machine where nothing had changed — once per launch, forever. Compare the parsed
        // contents rather than the bytes: same plist, different serialisation is still no change.
        if let existing = try? Data(contentsOf: plistURL),
           let current = try? PropertyListSerialization.propertyList(from: existing, format: nil) as? [String: Any],
           NSDictionary(dictionary: current).isEqual(to: plist) {
            return
        }
        try? data.write(to: plistURL, options: .atomic)
        L("login item written to \(plistURL.path)")
    }
}
