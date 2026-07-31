import AppKit
import SwiftUI

/// The vocabulary is the part of this app you actually maintain, so it gets a real window
/// rather than a text box: where each word came from, how often it has been used, and a
/// one-click queue for everything Hearo thinks you should add.
struct VocabularyView: View {
    @ObservedObject private var store = VocabularyStore.shared
    @ObservedObject private var config = ConfigStore.shared
    @State private var query = ""
    @State private var draft = ""
    @State private var scanning: String?

    private var filtered: [Term] {
        let q = query.trimmed
        guard !q.isEmpty else { return store.terms }
        return store.terms.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            if !store.suggestions.isEmpty { suggestionBar }
            list
            Divider().opacity(0.5)
            footer
        }
        .frame(minWidth: 560, minHeight: 480)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("词汇表")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Text("\(store.terms.count) 个词 · 听写前作为 context 发给 Soniox，让它在解码时就往这些词上靠")
                    .font(Design.metaFont)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                TextField("搜索", text: $query)
                    .textFieldStyle(.plain)
                    .frame(width: 130)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: Capsule())
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - Suggestions

    private var suggestionBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("建议加入 \(store.suggestions.count)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Design.warm)
                Spacer()
                Button("全部加入") { store.acceptAll() }.controlSize(.small)
                Button("全部忽略") { store.dismissAll() }.controlSize(.small)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(store.suggestions.prefix(40)) { suggestion in
                        suggestionChip(suggestion)
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Design.warm.opacity(0.07))
    }

    private func suggestionChip(_ suggestion: TermSuggestion) -> some View {
        HStack(spacing: 5) {
            if let replaces = suggestion.replaces {
                // Learned from a fix you made: show what it will stop mishearing.
                Text(replaces)
                    .strikethrough()
                    .foregroundStyle(.tertiary)
                Image(systemName: "arrow.right")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
            Text(suggestion.text).fontWeight(.medium)
            if suggestion.replaces == nil, suggestion.count > 1 {
                Text("\(suggestion.count)")
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Button { store.accept(suggestion) } label: {
                Image(systemName: "plus.circle.fill").foregroundStyle(Design.good)
            }
            .buttonStyle(.plain)
            Button { store.dismiss(suggestion) } label: {
                Image(systemName: "xmark").foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
        .overlay { Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1) }
    }

    // MARK: - List

    private var list: some View {
        Group {
            if filtered.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "text.book.closed")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(store.terms.isEmpty ? "还没有词。用下面的按钮从你自己的文件里扫一批出来。" : "没有匹配的词")
                        .font(Design.bodyFont)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filtered) { term in
                            row(term)
                            Divider().opacity(0.3)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func row(_ term: Term) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { term.enabled },
                set: { store.setEnabled(term, $0) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)

            Text(term.text)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(term.enabled ? .primary : .tertiary)
                .textSelection(.enabled)

            Text(term.source.label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(badgeColor(term.source).opacity(0.16), in: Capsule())

            Spacer()

            if term.uses > 0 {
                Text("用过 \(term.uses) 次")
                    .font(Design.metaFont.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            Button { store.remove(term) } label: {
                Image(systemName: "trash").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
    }

    private func badgeColor(_ source: Term.Source) -> Color {
        switch source {
        case .manual: return Design.calm
        case .learned: return Design.good
        case .seeded: return Design.warm
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("加一个词", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addDraft)
                Button("加入", action: addDraft)
                    .disabled(draft.trimmed.isEmpty)
            }
            HStack(spacing: 8) {
                Button("扫描文件夹…", action: scanFolder)
                Button("扫描听写历史", action: scanHistory)
                if let scanning {
                    ProgressView().controlSize(.small)
                    Text(scanning).font(Design.metaFont).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .controlSize(.small)

            Toggle("读取当前窗口，把屏幕上出现的名字也告诉 Soniox", isOn: Binding(
                get: { config.config.useScreenContext },
                set: { config.config.useScreenContext = $0 }
            ))
            .font(.system(size: 12))
            Text(screenContextNote)
                .font(Design.metaFont)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle("从我手动改过的词里学习", isOn: Binding(
                get: { config.config.learnFromEdits },
                set: { config.config.learnFromEdits = $0 }
            ))
            .font(.system(size: 12))
            Text("插入之后盯着那个输入框几秒。你改了哪个词，正确写法就自动进词汇表 —— 于是 Soniox 下次不再听错。")
                .font(Design.metaFont)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
    }

    private var screenContextNote: String {
        ScreenContext.isAvailable
            ? "走辅助功能接口读文字，不截屏、不上传图片。只有抽出来的词会随这次听写发给 Soniox。"
            : "需要辅助功能权限才能读取窗口内容。"
    }

    // MARK: - Actions

    private func addDraft() {
        let text = draft.trimmed
        guard !text.isEmpty else { return }
        store.add(text, source: .manual)
        draft = ""
    }

    private func scanFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "扫描"
        panel.message = "选一个你自己的项目或笔记文件夹"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        scanning = "扫描 \(url.lastPathComponent)…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Seeder.scanFolder(url)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    store.propose(contentsOf: result.suggestions)
                    scanning = nil
                    L("scanned \(result.filesScanned) files, \(result.suggestions.count) candidates")
                }
            }
        }
    }

    private func scanHistory() {
        let entries = HistoryStore.shared.entries
        guard !entries.isEmpty else { return }
        scanning = "扫描 \(entries.count) 条历史…"
        let result = Seeder.scanTranscripts(entries)
        store.propose(contentsOf: result.suggestions)
        scanning = nil
    }
}
