import AVFoundation
import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject private var store = ConfigStore.shared
    @State private var hotkeyStatus: String = ""
    @State private var trusted = TextInjector.isTrusted
    @State private var micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized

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
                    SecureField("API Key", text: Binding(
                        get: { store.config.sonioxApiKey },
                        set: { store.config.sonioxApiKey = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 380)
                    Picker("模型", selection: Binding(
                        get: { store.config.model },
                        set: { store.config.model = $0 }
                    )) {
                        Text("stt-rt-v5").tag("stt-rt-v5")
                        Text("stt-rt-v4").tag("stt-rt-v4")
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 220)
                    caption(store.config.sonioxApiKey.isEmpty
                        ? "没有 Key 就无法转写。可以直接用 audio_note 里的那把。"
                        : "Key 存在 ~/Library/Application Support/\(AppInfo.name)/config.json（仅本人可读）。")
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

                section("行为") {
                    Toggle("转写完直接插入光标处", isOn: Binding(
                        get: { store.config.autoInsert },
                        set: { store.config.autoInsert = $0 }
                    ))
                    Toggle("静音自动断句（endpoint detection）", isOn: Binding(
                        get: { store.config.endpointDetection },
                        set: { store.config.endpointDetection = $0 }
                    ))
                    Toggle("开机自动启动", isOn: Binding(
                        get: { store.config.launchAtLogin },
                        set: { store.config.launchAtLogin = $0; LoginItem.set(enabled: $0) }
                    ))
                }

                section("权限") {
                    permissionRow(
                        granted: micGranted,
                        title: "麦克风",
                        detail: micGranted ? "已授权" : "未授权，无法录音",
                        onFix: openMicrophoneSettings
                    )
                    permissionRow(
                        granted: trusted,
                        title: "辅助功能",
                        detail: trusted ? "已授权，可以自动插入" : "未授权，转写只会复制到剪贴板",
                        onFix: TextInjector.openAccessibilitySettings
                    )
                    caption("重新编译过 app 之后，系统可能要求重新授权一次辅助功能。")
                }
            }
            .padding(26)
        }
        .frame(width: 520, height: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            refreshStatus()
            hotkeyStatus = HotkeyManager.shared.isRegistered ? "" : "这个组合键被占用了，换一个"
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

    private func permissionRow(
        granted: Bool, title: String, detail: String, onFix: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 9) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? Design.good : Design.warm)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .medium))
                Text(detail).font(Design.metaFont).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted {
                Button("打开设置", action: onFix)
                    .controlSize(.small)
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

    private func refreshStatus() {
        trusted = TextInjector.isTrusted
        micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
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
