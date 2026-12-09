import AVFoundation
import AppKit
import SwiftUI

/// First-run onboarding.
///
/// The one job here is to show, before the user ever presses the hotkey, that there is a ChatGPT
/// login to transcribe with: Hearo has no key of its own and borrows the one the Codex app keeps
/// in ~/.codex/auth.json. Saying so here turns "nothing happens and I don't know why" into a
/// green tick or a specific instruction.
struct WelcomeView: View {
    var onFinish: () -> Void

    @ObservedObject private var store = ConfigStore.shared
    /// Live rather than a snapshot: onboarding's whole job is to show the ticks turning green
    /// as you grant things, and this window outlives every `onAppear`.
    @ObservedObject private var permissions = Permissions.shared
    /// nil once a login is found; otherwise what to do about it.
    @State private var loginProblem: String? = ChatGPTClient.loginProblem()

    private var ready: Bool { loginProblem == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            masthead
            Divider().opacity(0.4)
            VStack(alignment: .leading, spacing: 22) {
                keyStep
                permissionStep
                usageStep
            }
            .padding(24)
            Spacer(minLength: 0)
            footer
        }
        .frame(width: 520, height: 600)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            permissions.refresh()
            loginProblem = ChatGPTClient.loginProblem()
        }
    }

    // MARK: - Sections

    private var masthead: some View {
        HStack(spacing: 14) {
            AppGlyph(size: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(AppInfo.name)
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                Text("按住热键说话，松手，文字落在光标处。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
    }

    private var keyStep: some View {
        step(number: 1, title: "接上 ChatGPT（通过 Codex app）", done: ready) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if let loginProblem {
                        Label(loginProblem, systemImage: "exclamationmark.circle.fill")
                            .font(Design.metaFont)
                            .foregroundStyle(Design.bad)
                    } else {
                        Label("找到了 Codex 的 ChatGPT 登录", systemImage: "checkmark.circle.fill")
                            .font(Design.metaFont)
                            .foregroundStyle(Design.good)
                    }
                    Spacer()
                    Button("重新检查") { loginProblem = ChatGPTClient.loginProblem() }
                        .controlSize(.small)
                }
                Link("下载 Codex app，用 ChatGPT 账号登录一次 →",
                     destination: URL(string: "https://openai.com/codex")!)
                    .font(Design.metaFont)
                Text("Hearo 不存任何 Key：它读 ~/.codex/auth.json 里 Codex 的登录，把录音发给 ChatGPT 的听写接口。登录过期了，打开一次 Codex app 就会刷新。")
                    .font(Design.metaFont)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var permissionStep: some View {
        step(number: 2, title: "两个权限", done: permissions.microphone && permissions.accessibility) {
            VStack(alignment: .leading, spacing: 10) {
                PermissionRow(
                    granted: permissions.microphone, title: "麦克风",
                    detail: permissions.microphone ? "已授权" : "必须给，否则录不了音",
                    onFix: requestMic
                )
                PermissionRow(
                    granted: permissions.accessibility, title: "辅助功能",
                    detail: permissions.accessibility
                        ? "已授权，转写会自动插入光标处"
                        : "不给也能用，文字会停在剪贴板等你 ⌘V",
                    onFix: TextInjector.openAccessibilitySettings
                )
            }
        }
    }

    private var usageStep: some View {
        step(number: 3, title: "怎么用", done: false) {
            VStack(alignment: .leading, spacing: 7) {
                if let hold = store.config.holdHotkeys.first {
                    usageLine(hold.display, "按住说话，松手插入")
                }
                if let toggle = store.config.toggleHotkeys.first {
                    usageLine(toggle.display, "免手持：按一下一直听，再按一下结束")
                }
                usageLine("⌘⇧H", "翻听写历史")
            }
        }
    }

    private func usageLine(_ key: String, _ meaning: String) -> some View {
        HStack(spacing: 9) {
            Text(key)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
            Text(meaning)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack {
            Text(ready ? "都好了，随时可以说话。" : "先在 Codex app 里登录 ChatGPT。")
                .font(Design.metaFont)
                .foregroundStyle(.secondary)
            Spacer()
            Button("完成", action: onFinish)
                .keyboardShortcut(.defaultAction)
                .disabled(!ready)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(Color.primary.opacity(0.035))
    }

    // MARK: - Step chrome

    private func step<Content: View>(
        number: Int, title: String, done: Bool, @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(done ? AnyShapeStyle(Design.good.opacity(0.18)) : AnyShapeStyle(Color.primary.opacity(0.07)))
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Design.good)
                } else {
                    Text("\(number)")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 22, height: 22)
            .animation(Design.snap, value: done)

            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                content()
            }
        }
    }

    // MARK: - Actions

    private func requestMic() {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { Permissions.shared.refresh() }
                if !granted {
                    NSWorkspace.shared.open(
                        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
                    )
                }
            }
        }
    }
}

// MARK: - Shared bits

struct PermissionRow: View {
    let granted: Bool
    let title: String
    let detail: String
    let onFix: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? Design.good : Design.warm)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .medium))
                Text(detail).font(Design.metaFont).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted {
                Button("打开设置", action: onFix).controlSize(.small)
            }
        }
    }
}

/// The app icon, drawn rather than loaded, so onboarding looks right even before the bundle
/// has an icns (and so it always matches the pill's gradient).
struct AppGlyph: View {
    var size: CGFloat
    private let bars: [CGFloat] = [0.30, 0.55, 0.86, 1.00, 0.72, 0.44, 0.62, 0.26]

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
            .fill(Color(red: 0.078, green: 0.075, blue: 0.086))
            .overlay {
                HStack(spacing: size * 0.035) {
                    ForEach(bars.indices, id: \.self) { index in
                        Capsule().frame(width: size * 0.055, height: size * 0.42 * bars[index])
                    }
                }
                .foregroundStyle(Design.liveGradient)
            }
            .frame(width: size, height: size)
    }
}
