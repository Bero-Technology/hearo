import AVFoundation
import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject private var store = ConfigStore.shared
    /// Live, not a snapshot: this window is reused between openings, so a `@State` copy would
    /// keep claiming 未授权 forever after you granted it.
    @ObservedObject private var permissions = Permissions.shared
    @State private var hotkeyStatus: String = ""
    @State private var keyCheck: WelcomeView.KeyCheck = .idle
    @State private var copiedResetCommand = false

    private let allLanguages: [(code: String, name: String)] = [
        ("zh", "中文"), ("en", "English"), ("ja", "日本語"), ("ko", "한국어"),
        ("es", "Español"), ("fr", "Français"), ("de", "Deutsch"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                title

                section("快捷键") {
                    HStack(spacing: 12) {
                        HotkeyRecorder(spec: Binding(
                            get: { store.config.hotkey },
                            set: { store.config.hotkey = $0; register() }
                        ))
                        .frame(width: 128, height: 24)
                        if !hotkeyStatus.isEmpty {
                            Label(hotkeyStatus, systemImage: "exclamationmark.triangle.fill")
                                .font(Design.metaFont)
                                .foregroundStyle(Design.bad)
                        }
                    }
                    caption("按住说话，松手插入。快速点一下进入免手持模式，再点一下结束。")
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
                    caption("Key 存在\(SecretStore.backendDescription)。ad-hoc 签名的构建用文件，因为钥匙串的授权框会卡住读取；用 CODESIGN_IDENTITY 签过之后会自动切到钥匙串。")
                }

                section("自建 Token 端点（可选）") {
                    TextField("https://…/api/soniox-token", text: Binding(
                        get: { store.config.tokenEndpoint },
                        set: { store.config.tokenEndpoint = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 380)
                    caption("填了就优先用它：每次听写前 POST 一次，拿一把短期 Key，本机不存长期密钥。返回 `{\"apiKey\": \"…\"}` 即可 —— audio_note 的 /api/soniox-token 就是这个形状。")
                }

                section("语言") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(allLanguages, id: \.code) { language in
                            languageChip(language)
                        }
                    }
                    .frame(maxWidth: 420, alignment: .leading)
                    caption("选中的语言可以在一句话里混说，Soniox 会自动切换。")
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
                    caption("人名、产品名、变量名、行话。听写前作为 context 发给 Soniox，让它在解码时就往这些词上靠 —— 从源头修，不是事后改。可以从你自己的文件或听写历史里批量扫出来。")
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
                    caption("兜住漏网的那些。插入前直接替换，英文按整词匹配、中文按子串匹配，不区分大小写。右边那个词会自动进词汇表，所以 Soniox 会慢慢不再听错。")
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
                    caption("一两句话说明你平时在聊什么，比如「在做 Mac 听写工具，常提 Soniox、Convex、Cloudflare Workers」。比词汇表弱，但能帮上下文消歧。")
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
                    Toggle("说话时先把正在放的东西暂停", isOn: Binding(
                        get: { store.config.pauseMediaWhileDictating },
                        set: { store.config.pauseMediaWhileDictating = $0 }
                    ))
                    caption("只在确实有东西在响的时候按一下播放/暂停键，说完再按回来。Music、Spotify、浏览器里的视频、播客都吃这个键。需要辅助功能权限。")
                    Toggle("开机自动启动", isOn: Binding(
                        get: { store.config.launchAtLogin },
                        set: { store.config.launchAtLogin = $0; LoginItem.set(enabled: $0) }
                    ))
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

    private func openMicrophoneSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
        NSWorkspace.shared.open(url)
    }

    private func register() {
        HotkeyManager.shared.register(store.config.hotkey)
        hotkeyStatus = HotkeyManager.shared.isRegistered ? "" : "这个组合键被占用了，换一个"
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
        try? data.write(to: plistURL, options: .atomic)
        L("login item written to \(plistURL.path)")
    }
}
